package main

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:time/timezone"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"

POLL_SECS :: 2.0
CLOSE_GRACE :: 10 * time.Second

Tab :: enum {
	Runs,
	Unlocks,
	Ew,
	Settings,
}

TAB_LABELS := [Tab]string {
	.Runs     = "Runs",
	.Unlocks  = "Unlocks",
	.Ew       = "EW",
	.Settings = "Settings",
}

tab_kind :: proc(t: Tab) -> (Kind, bool) {
	#partial switch t {
	case .Runs: return .Run, true
	case .Unlocks: return .Unlocks, true
	case .Ew: return .Ew, true
	}
	return .Run, false
}

Action_Type :: enum {
	None,
	Save,
	Load,
	Delete,
	Autosave,
	Play,
	Rename,
	Pin,
}

Action :: struct {
	type:    Action_Type,
	kind:    Kind,
	name:    string,
	entry:   Entry,
	on_exit: bool,
	ew:      bool,
	reset:   bool, // load: reset set pieces
	stored:  bool, // delete: a stored save (asks first)
	pin:     bool, // pin: new state
}

Confirm :: struct {
	title, ok:   string,
	warn:        string, // lines, each shown with a warning icon
	warn_tip:    string,
	action:      Action,
	check_label: string, // optional checkbox, sets action.reset
	check_tip:   string,
	check:       bool,
	input:       bool, // asks for a name (rename), kept in app.rename
	danger:      bool,
	notice:      bool, // one-time notice: "Don't show again" + OK
}

// A background operation. Inputs and outputs live in its arena.
Job :: struct {
	arena:          virtual.Arena,
	thread:         ^thread.Thread,
	label:          string,
	action:         Action,
	live:           Live,
	root:           string,
	proxy:          string,
	running:        Running,
	loaded:         Loaded,
	// outputs
	result:         string,
	err:            Err,
	new_loaded:     Maybe(Loaded),
}

Lists :: struct {
	named:    [Kind][dynamic]Entry,
	recent:   [Kind][dynamic]Entry,
	autosave: [dynamic]Run_Group,
}

Field :: struct {
	buf:   [1024]u8,
	len:   int,
	caret: int, // Clay text fields only
}

field_set :: proc(f: ^Field, s: string) {f.len = copy(f.buf[:], s); f.caret = f.len}
field_str :: proc(f: ^Field) -> string {return strings.trim_space(string(f.buf[:f.len]))}

App :: struct {
	settings:              Settings,
	state:                 State,
	resolved_root:         string,
	resolved_ew:           string,
	tab:                   Tab,
	recent_kind:           Kind,
	selected:              string,
	name:                  Field,
	filter:                Field,
	rename:                Field,
	open_sections:         map[string]bool, // user-toggled sections; see section_open
	log_open:              bool,
	click_path:            string, // double-click tracking
	click_time:            f64,
	scroll_to_sel:         bool,
	live_run:              string, // run id of save00, "" if none
	gd:                    ^Game_Data, // nil when the Noita install isn't found
	install_dir:           string,
	details:               map[string]^Detail,
	tip:                   string,
	fresh_dialog:          bool,
	more_open:             bool, // the "More" popup
	running:               Running,
	last_poll:             f64,
	autosave_seen:         time.Time, // mtime of Noita's .autosave_player we last acted on
	autosave_pending:      time.Time, // seen changed once; acted on when it holds still
	want_autosave:         bool,
	pending_exit_autosave: bool,
	skip_exit_until:       f64, // a load closed the game; Recent has its state
	job:                   ^Job,
	log:                   [dynamic]string,
	log_seen:              int,
	confirm:               Maybe(Confirm),
	assets_dirty:          bool, // reload fonts and sprites on the UI thread
	lists_arena:           virtual.Arena,
	lists:                 Lists,
	f_data, f_root, f_ew, f_proxy, f_install: Field,
	f_scale:               f32,
	f_autosave:            bool,
	f_font:                Font_Id,
}

heap: runtime.Allocator

// Logs from job threads, drained by the UI thread.
worker_mutex: sync.Mutex
worker_logs: [dynamic]string

job_log :: proc(s: string) {
	sync.guard(&worker_mutex)
	append(&worker_logs, strings.clone(s, heap))
}

app_log :: proc(app: ^App, s: string) {
	t := time.time_add(time.now(), local_offset)
	h, m, sec := time.clock(t)
	append(&app.log, fmt.aprintf("%02d:%02d:%02d  %s", h, m, sec, s, allocator = heap))
	if len(app.log) > 500 {remove_range(&app.log, 0, 100)}
}

live :: proc(app: ^App) -> (Live, bool) {
	if app.resolved_root == "" {return {}, false}
	return Live{join(app.resolved_root, "save00"), app.resolved_ew}, true
}

resolve_paths :: proc(app: ^App) {
	context.allocator = heap
	app.resolved_root = save_root(app.settings)
	app.resolved_ew = ew_state(app.settings)
}

refresh_lists :: proc(app: ^App) {
	virtual.arena_free_all(&app.lists_arena)
	context.allocator = virtual.arena_allocator(&app.lists_arena)
	root := data_dir(app.settings)
	for k in Kind {
		app.lists.named[k] = list_entries(named_dir(root, k))
		app.lists.recent[k] = list_entries(recent_dir(root, k))
	}
	app.lists.autosave = list_autosaves(root)
	app.live_run = ""
	if lv, ok := live(app); ok && has_run(lv) {app.live_run = run_id(lv.save00)}
}

form_load :: proc(app: ^App) {
	s := app.settings
	field_set(&app.f_data, s.data_dir)
	field_set(&app.f_root, s.noita_save_root)
	field_set(&app.f_ew, s.ew_save_state)
	field_set(&app.f_proxy, s.proxy_exe)
	field_set(&app.f_install, s.noita_install)
	app.f_autosave = s.autosave
	app.f_scale = s.ui_scale
	app.f_font = font_resolve(s.font, app.install_dir != "")
}

form_apply :: proc(app: ^App) {
	context.allocator = heap
	s := &app.settings
	s.data_dir = strings.clone(field_str(&app.f_data), heap)
	s.noita_save_root = strings.clone(field_str(&app.f_root), heap)
	s.ew_save_state = strings.clone(field_str(&app.f_ew), heap)
	s.proxy_exe = strings.clone(field_str(&app.f_proxy), heap)
	s.noita_install = strings.clone(field_str(&app.f_install), heap)
	s.autosave = app.f_autosave
	s.ui_scale = f32(app.f_scale)
	delete(s.font, heap)
	s.font = strings.clone(FONT_DEFS[app.f_font].key, heap)
	persist_settings(app)
	app.state = load_state(data_dir(s^), heap)
	resolve_paths(app)
	load_game_data(app)
	refresh_lists(app)
	app_log(app, "Settings saved")
}

load_game_data :: proc(app: ^App) {
	clear_details(app)
	if app.gd != nil {game_data_destroy(app.gd); app.gd = nil}
	delete(app.install_dir, heap)
	app.install_dir = ""
	if dir, ok := find_noita_install(app.settings.noita_install, heap); ok {
		app.install_dir = dir
		app.gd, _ = game_data_load(dir)
	}
	app.assets_dirty = true
}

persist_settings :: proc(app: ^App) {
	if err, bad := save_settings(app.settings).?; bad {app_log(app, fmt.tprintf("Error: saving settings: %s", err))}
}

rename_entry :: proc(app: ^App, a: Action) {
	n := strings.trim_space(a.name)
	dest := join(dir_of(a.entry.path), n)
	if !valid_name(n) {
		app_log(app, fmt.tprintf("Error: invalid name %q", n))
	} else if n != a.entry.name && os.exists(dest) {
		app_log(app, fmt.tprintf("Error: a save named %q already exists", n))
	} else if n != a.entry.name {
		if e := os.rename(a.entry.path, dest); e != nil {
			app_log(app, fmt.tprintf("Error: %s", os_err("rename", a.entry.path, e)))
			return
		}
		if app.selected == a.entry.path {
			delete(app.selected, heap)
			app.selected = strings.clone(dest, heap)
		}
		app_log(app, fmt.tprintf("Renamed %q to %q", a.entry.name, n))
	}
	refresh_lists(app)
}

// ---- jobs ----

start_job :: proc(app: ^App, label: string, a: Action, lv: Live) {
	context.allocator = heap // the ^Thread must outlive the frame's temp allocator
	j := new(Job, heap)
	_ = virtual.arena_init_growing(&j.arena)
	ja := virtual.arena_allocator(&j.arena)
	j.label = label
	j.action = a
	j.action.name = strings.clone(a.name, ja)
	j.action.entry.name = strings.clone(a.entry.name, ja)
	j.action.entry.path = strings.clone(a.entry.path, ja)
	j.action.entry.meta.hash = strings.clone(a.entry.meta.hash, ja)
	j.live = Live{strings.clone(lv.save00, ja), strings.clone(lv.ew_state, ja)}
	j.root = strings.clone(data_dir(app.settings), ja)
	j.proxy = strings.clone(app.settings.proxy_exe, ja)
	j.running = app.running
	l := app.state.loaded[kind_dir(a.kind)]
	j.loaded = Loaded{strings.clone(l.name, ja), strings.clone(l.hash, ja)}
	j.thread = thread.create_and_start_with_poly_data(j, run_job)
	app.job = j
}

run_job :: proc(j: ^Job) {
	context.allocator = virtual.arena_allocator(&j.arena)
	a := j.action
	switch a.type {
	case .None, .Play, .Rename, .Pin:
	case .Save:
		check := j.running.noita || (a.kind == .Ew && j.running.proxy)
		meta: Meta
		meta, j.err = save_named(j.root, j.live, a.kind, a.name, check)
		j.result = fmt.aprintf("Saved %s %q%s", kind_label(a.kind), strings.trim_space(a.name), meta.note == "" ? "" : fmt.aprintf(" (%s)", meta.note))
	case .Delete:
		if e := remove_all_err(a.entry.path); e != nil {j.err = e}
		j.result = fmt.aprintf("Deleted %q", a.entry.name)
	case .Load:
		j.err = job_load(j)
	case .Autosave:
		j.err = job_autosave(j)
	}
}

remove_all_err :: proc(p: string) -> Err {
	if e := os.remove_all(p); e != nil {return os_err("remove", p, e)}
	return nil
}

job_load :: proc(j: ^Job) -> Err {
	a := j.action
	r := game_status(j.proxy)
	if r.noita {
		job_log("Closing Noita...")
		close_procs(NOITA, CLOSE_GRACE) or_return
	}
	if r.proxy {
		job_log("Closing the Entangled Worlds proxy...")
		close_procs(proxy_name(j.proxy), CLOSE_GRACE) or_return
	}
	msg := backup_to_recent(j.root, j.live, a.kind, j.loaded) or_return
	job_log(msg)
	restore(j.live, a.kind, entry_data(a.entry)) or_return
	if a.reset {
		reset_set_pieces(j.live.save00) or_return
		job_log("Reset set pieces")
	}
	j.new_loaded = Loaded{a.entry.name, a.entry.meta.hash}
	j.result = fmt.aprintf("Loaded %s %q", kind_label(a.kind), a.entry.name)
	if r.proxy {
		launch_proxy(j.proxy) or_return
		j.result = fmt.aprintf("%s, restarted the proxy", j.result)
	} else if r.noita {
		launch_steam() or_return
		j.result = fmt.aprintf("%s, restarted Noita", j.result)
	}
	return nil
}

job_autosave :: proc(j: ^Job) -> Err {
	kind: Kind = j.running.proxy ? .Ew : .Run
	j.result = write_autosave(j.root, j.live, kind, !j.action.on_exit, j.action.on_exit ? "on game exit" : "") or_return
	return nil
}

poll_job :: proc(app: ^App) {
	context.allocator = heap // app.state.loaded may grow here
	{
		sync.guard(&worker_mutex)
		for s in worker_logs {
			app_log(app, s)
			delete(s, heap)
		}
		clear(&worker_logs)
	}
	j := app.job
	if j == nil || !thread.is_done(j.thread) {return}
	thread.join(j.thread)
	thread.destroy(j.thread)
	if err, bad := j.err.?; bad {
		prefix := j.action.type == .Autosave ? "Error: autosave failed: " : "Error: "
		app_log(app, fmt.tprintf("%s%s", prefix, err))
	} else {
		app_log(app, j.result)
	}
	if j.action.type == .Load {
		if j.running.noita {app.skip_exit_until = rl.GetTime() + 2 * POLL_SECS}
		// The swap rewrote Noita's autosave files; that is not a new Noita autosave.
		app.autosave_seen = noita_autosave_mtime(app)
		app.autosave_pending = app.autosave_seen
	}
	changed := false
	if l, ok := j.new_loaded.?; ok {
		app.state.loaded[strings.clone(kind_dir(j.action.kind), heap)] = Loaded{strings.clone(l.name, heap), strings.clone(l.hash, heap)}
		changed = true
	}
	if changed {
		if err, bad := save_state(data_dir(app.settings), app.state).?; bad {app_log(app, fmt.tprintf("Error: saving state: %s", err))}
	}
	virtual.arena_destroy(&j.arena)
	free(j, heap)
	app.job = nil
	refresh_lists(app)
}

poll_game :: proc(app: ^App) {
	now := rl.GetTime()
	if now - app.last_poll < POLL_SECS {return}
	app.last_poll = now
	prev := app.running
	app.running = game_status(app.settings.proxy_exe)
	if prev.noita != app.running.noita {
		defer refresh_lists(app)
		closed_by_load := !app.running.noita && ((app.job != nil && app.job.action.type == .Load) || now < app.skip_exit_until)
		app_log(app, app.running.noita ? "Noita started" : closed_by_load ? "Noita exited (closed for the load)" : "Noita exited")
		if !app.running.noita && app.settings.autosave && !closed_by_load {app.pending_exit_autosave = true}
	}
	// Follow Noita's own autosaves (every 3 min): copy once its files held still for a poll.
	if m := noita_autosave_mtime(app); m != app.autosave_seen {
		if m == app.autosave_pending {
			app.autosave_seen = m
			if m != {} && app.running.noita && app.settings.autosave {app.want_autosave = true}
		} else {
			app.autosave_pending = m
		}
	}
	if app.job != nil {return}
	if app.pending_exit_autosave {
		app.pending_exit_autosave = false
		app.want_autosave = false
		run_action(app, {type = .Autosave, on_exit = true})
	} else if app.want_autosave {
		app.want_autosave = false
		run_action(app, {type = .Autosave})
	}
}

noita_autosave_mtime :: proc(app: ^App) -> time.Time {
	lv, ok := live(app)
	if !ok {return {}}
	fi, e := os.stat(join(lv.save00, "world", AUTOSAVE_PLAYER), context.temp_allocator)
	return e == nil ? fi.modification_time : {}
}

// Route an action through a confirmation when it can lose something.
request :: proc(app: ^App, a: Action) {
	#partial switch a.type {
	case .Load:
		warn := make([dynamic]string, context.temp_allocator)
		r := app.running
		if r.noita || r.proxy {
			append(&warn, r.noita && r.proxy ? "Closes Noita and the proxy, losing recent progress" : r.noita ? "Closes Noita, losing recent progress" : "Closes the proxy, losing recent progress")
		}
		if a.entry.meta.mid_run {append(&warn, "On launch choose Restore")}
		c := Confirm {
			title = fmt.aprintf("Load \"%s\"?", a.entry.name, allocator = heap),
			ok = "Load",
			warn = strings.clone(strings.join(warn[:], "\n", context.temp_allocator), heap),
			action = clone_action(a),
		}
		if a.entry.meta.mid_run {c.check_label, c.check_tip = "Reset holy mountains", "Restocks used ones"}
		app.confirm = c
	case .Save:
		lv, ok := live(app)
		if a.kind == .Unlocks || !ok || !mid_run(lv.save00) {
			run_action(app, a)
			break
		}
		app.confirm = Confirm {
			title    = "Save mid-run?",
			ok       = "Save",
			warn     = "Restores like a crash",
			warn_tip = "Save & Quit in Noita first for an exact save",
			action   = clone_action(a),
		}
	case .Delete:
		if !a.stored {
			run_action(app, a)
			break
		}
		app.confirm = Confirm{title = fmt.aprintf("Delete \"%s\"?", a.entry.name, allocator = heap), ok = "Delete", action = clone_action(a), danger = true}
	case .Rename:
		field_set(&app.rename, a.entry.name)
		app.fresh_dialog = true
		app.confirm = Confirm{title = fmt.aprintf("Rename \"%s\"", a.entry.name, allocator = heap), ok = "Rename", action = clone_action(a), input = true}
	case:
		run_action(app, a)
	}
}

clone_action :: proc(a: Action) -> Action {
	c := a
	c.name = strings.clone(a.name, heap)
	c.entry.name = strings.clone(a.entry.name, heap)
	c.entry.path = strings.clone(a.entry.path, heap)
	c.entry.meta.hash = strings.clone(a.entry.meta.hash, heap)
	c.entry.meta.created = strings.clone(a.entry.meta.created, heap)
	c.entry.meta.note = strings.clone(a.entry.meta.note, heap)
	c.entry.meta.run = strings.clone(a.entry.meta.run, heap)
	return c
}

run_action :: proc(app: ^App, a: Action) {
	if app.job != nil {return}
	if a.type == .Play {
		err: Err
		if a.ew {
			err = app.settings.proxy_exe == "" ? "proxy path not set" : launch_proxy(app.settings.proxy_exe)
		} else {
			err = launch_steam()
		}
		if e, bad := err.?; bad {
			app_log(app, fmt.tprintf("Error: launch failed: %s", e))
		} else {
			app_log(app, a.ew ? "Started the Entangled Worlds proxy" : "Started Noita via Steam")
		}
		return
	}
	#partial switch a.type {
	case .Rename:
		rename_entry(app, a)
		return
	case .Pin:
		if e, bad := set_pinned(a.entry.path, a.pin).?; bad {app_log(app, fmt.tprintf("Error: %s", e))}
		refresh_lists(app)
		return
	}
	lv, ok := live(app)
	if !ok {
		app_log(app, "Noita save folder not found. Set it in Settings.")
		return
	}
	label := "Working"
	#partial switch a.type {
	case .Save: label = "Saving"; app.name.len = 0
	case .Load:
		label = "Loading"
		if !app.settings.cloud_warned {
			app.confirm = Confirm{title = "Steam Cloud", warn = "May overwrite loaded saves", ok = "OK", notice = true}
		}
	case .Delete: label = "Deleting"; app.selected = ""
	case .Autosave: label = "Autosaving"
	}
	start_job(app, label, a, lv)
}

init_local_offset :: proc() {
	reg, ok := timezone.region_load("local", heap)
	if !ok || reg == nil {return}
	now := time.now()
	utc, ok1 := time.time_to_datetime(now)
	if !ok1 {return}
	loc, ok2 := timezone.datetime_to_tz(utc, reg)
	if !ok2 {return}
	loc.tz = nil
	t, ok3 := time.datetime_to_time(loc)
	if ok3 {local_offset = time.diff(now, t)}
}

main :: proc() {
	heap = runtime.heap_allocator()
	context.allocator = heap
	worker_logs = make([dynamic]string, heap)
	init_local_offset()

	app := new(App)
	app.settings = load_settings()
	app.state = load_state(data_dir(app.settings), heap)
	app.log = make([dynamic]string, heap)
	app.open_sections = make(map[string]bool, heap)
	app.details = make(map[string]^Detail, heap)
	app.last_poll = -POLL_SECS
	_ = virtual.arena_init_growing(&app.lists_arena)
	resolve_paths(app)
	load_game_data(app)
	refresh_lists(app)
	form_load(app)
	if lv, ok := live(app); ok {
		app_log(app, fmt.tprintf("Save: %s", lv.save00))
	} else {
		app_log(app, "Save folder not found. Set it in Settings.")
	}

	rl.SetTraceLogLevel(.WARNING)
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .WINDOW_HIDDEN, .WINDOW_HIGHDPI})
	rl.InitWindow(800, 600, "Noita Multiverse") // placeholder, apply_min_size(true) sets the real size
	defer rl.CloseWindow()
	update_scale(app.settings.ui_scale)
	app.assets_dirty = false
	assets_load(app.gd, app.install_dir, app.settings.font)
	apply_min_size(true)
	if !clay_init(f32(rl.GetScreenWidth()) / k, f32(rl.GetScreenHeight()) / k) {fmt.eprintln("clay init failed")}
	rl.ClearWindowState({.WINDOW_HIDDEN})
	rl.SetExitKey(.KEY_NULL)
	rl.SetTargetFPS(30)

	// Debug: NMV_SCREENSHOT=file.png [NMV_TAB=n] saves one frame and exits.
	shot, want_shot := os.lookup_env("NMV_SCREENSHOT", heap)
	if t, ok := os.lookup_env("NMV_TAB", heap); ok {app.tab = Tab(clamp(int(t[0] - '0'), 0, len(Tab) - 1))}
	frames := 0
	when HARNESS {harness_init()}

	for !rl.WindowShouldClose() {
		context.allocator = context.temp_allocator
		poll_job(app)
		poll_game(app)
		poll_details(app)
		update_scale(app.settings.ui_scale)
		if app.assets_dirty {
			app.assets_dirty = false
			assets_load(app.gd, app.install_dir, app.settings.font)
		} else if fonts_stale {
			load_fonts(font_install, font_key)
		}
		apply_min_size(false)
		when HARNESS {if harness_frame(app) {break}}

		ui_input()
		gui_begin()
		act := ui(app)
		confirmed := confirm_dialog(app)
		if a := more_popup(app); a.type != .None {act = a}
		tooltip()
		ui_render(gui_end())
		when HARNESS {harness_after_render()}

		if act.type != .None {request(app, act)}
		if confirmed.type != .None {run_action(app, confirmed)}
		free_all(context.temp_allocator)
		frames += 1
		if want_shot && frames == 5 {
			screenshot(shot)
			break
		}
	}
}

// rl.TakeScreenshot double-applies the HiDPI scale in raylib 6.
screenshot :: proc(path: string) {
	w, h := rl.GetRenderWidth(), rl.GetRenderHeight()
	img := rl.Image{data = rlgl.ReadScreenPixels(w, h), width = w, height = h, mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
	rl.ExportImage(img, strings.clone_to_cstring(path, context.temp_allocator))
	rl.UnloadImage(img)
}
