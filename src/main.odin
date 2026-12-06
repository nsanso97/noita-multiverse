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
LAUNCH_COOLDOWN :: 10.0 // seconds the Play buttons stay off after a launch

// A launch was just made and no poll has seen the game yet.
launch_cooling :: proc(app: ^App, now: f64) -> bool {return now < app.launch_until}

Tab :: enum {
	Runs,
	Settings,
}

TAB_LABELS := [Tab]string {
	.Runs     = "Runs",
	.Settings = "Settings",
}

Action_Type :: enum {
	None,
	Load,
	Delete,
	Quit_Save, // Save & Quit seen: copy the live state to Recent
	Play,
	Rename,
	Save, // move a Recent entry into Saves under a name
	Stage, // the proxy wrote save_state/: stage it and attach it by seed
}

Action :: struct {
	type:    Action_Type,
	name:    string,
	entry:   Entry,
	progress: bool, // load: only persistent/
	found:    bool, // Quit_Save, Stage: the start check
	ew:      bool,
	reset:   bool, // load: reset set pieces
	stored:  bool, // delete: a stored save (asks first)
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
	ew:             bool, // the session was EW
	loaded:         Loaded,
	// outputs
	result:         string,
	err:            Err,
	new_loaded:     Maybe(Loaded),
}

Lists :: struct {
	named:  [dynamic]Entry,
	recent: [dynamic]Entry,
}

Field :: struct {
	buf:   [1024]u8,
	len:   int,
	caret: int, // Clay text fields only
}

// False, and the field unchanged, when `s` doesn't fit: never cut.
field_set :: proc(f: ^Field, s: string) -> bool {
	if len(s) > len(f.buf) {return false}
	f.len = copy(f.buf[:], s)
	f.caret = f.len
	return true
}
field_str :: proc(f: ^Field) -> string {return strings.trim_space(string(f.buf[:f.len]))}

App :: struct {
	settings:              Settings,
	state:                 State,
	resolved_root:         string,
	resolved_ew:           string,
	tab:                   Tab,
	selected:              string,
	filter:                Field,
	rename:                Field,
	open_sections:         map[string]bool, // user-toggled sections; see section_open
	log_open:              bool,
	click_path:            string, // double-click tracking
	click_time:            f64,
	scroll_to_sel:         bool,
	gd:                    ^Game_Data, // nil when the Noita install isn't found
	install_dir:           string,
	details:               map[string]^Detail,
	tip:                   string,
	fresh_dialog:          bool,
	more_open:             bool, // the "More" popup
	running:               Running,
	last_poll:             f64,
	quit_seen:             time.Time, // player.xml mtime last acted on (Noita writes it only on Save & Quit)
	found_pending:         bool, // start check not done yet
	quit_pending:          bool, // player.xml changed; copied once Noita has exited and no job runs
	ew_session:            bool, // an EW connection was seen during this Noita session
	ew_seen:               time.Time, // run_info_v2.bit mtime last acted on
	launch_until:          f64, // Play buttons off until this time (rl.GetTime) or until a poll sees the game
	start_stage:           bool, // stage a live save_state/ no entry holds, once the run copy is done
	stage_pending:         bool, // run_info_v2.bit changed; staged once no job runs
	job:                   ^Job,
	log:                   [dynamic]string,
	log_seen:              int,
	confirm:               Maybe(Confirm),
	assets_dirty:          bool, // reload fonts and sprites on the UI thread
	lists_arena:           virtual.Arena,
	lists:                 Lists,
	f_data, f_root, f_ew, f_proxy, f_install: Field,
	f_scale:               f32,
	f_font:                Font_Id,
	f_noita_cmd, f_ew_cmd: Field,
	f_noita_mode:          Noita_Launch,
	f_ew_mode:             EW_Launch,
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
	app.lists.named = list_entries(named_dir(root))
	app.lists.recent = list_entries(recent_dir(root))
	prune_details(app)
}

form_load :: proc(app: ^App) {
	s := app.settings
	load :: proc(app: ^App, f: ^Field, v, what: string) {
		if !field_set(f, v) {app_log(app, fmt.tprintf("Error: %s is too long for its field (%d bytes, max %d), not shown", what, len(v), len(f.buf)))}
	}
	load(app, &app.f_data, s.data_dir, "data folder")
	load(app, &app.f_root, s.noita_save_root, "save folder")
	load(app, &app.f_ew, s.ew_save_state, "EW state folder")
	load(app, &app.f_proxy, s.proxy_exe, "proxy path")
	load(app, &app.f_install, s.noita_install, "install folder")
	app.f_scale = s.ui_scale
	app.f_font = font_resolve(s.font, app.install_dir != "")
	load(app, &app.f_noita_cmd, s.noita_cmd, "Noita command")
	load(app, &app.f_ew_cmd, s.ew_cmd, "EW command")
	app.f_noita_mode = noita_launch(s)
	app.f_ew_mode = ew_launch(s)
}

form_apply :: proc(app: ^App) {
	context.allocator = heap
	s := &app.settings
	s.data_dir = strings.clone(field_str(&app.f_data), heap)
	s.noita_save_root = strings.clone(field_str(&app.f_root), heap)
	s.ew_save_state = strings.clone(field_str(&app.f_ew), heap)
	s.proxy_exe = strings.clone(field_str(&app.f_proxy), heap)
	s.noita_install = strings.clone(field_str(&app.f_install), heap)
	s.ui_scale = f32(app.f_scale)
	delete(s.font, heap)
	s.font = strings.clone(FONT_DEFS[app.f_font].key, heap)
	delete(s.noita_launch, heap)
	delete(s.noita_cmd, heap)
	delete(s.ew_launch, heap)
	delete(s.ew_cmd, heap)
	s.noita_launch = strings.clone(NOITA_LAUNCH_KEYS[app.f_noita_mode], heap)
	s.noita_cmd = strings.clone(field_str(&app.f_noita_cmd), heap)
	s.ew_launch = strings.clone(EW_LAUNCH_KEYS[app.f_ew_mode], heap)
	s.ew_cmd = strings.clone(field_str(&app.f_ew_cmd), heap)
	persist_settings(app)
	app.state = load_state(data_dir(s^), heap)
	resolve_paths(app)
	app.ew_seen = ew_mtime(app)
	load_game_data(app)
	steam_cmd_invalidate()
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
	j.ew = app.ew_session
	l := app.state.loaded[LOADED_KEY]
	j.loaded = Loaded{strings.clone(l.name, ja), strings.clone(l.hash, ja)}
	j.thread = thread.create_and_start_with_poly_data(j, run_job)
	app.job = j
}

run_job :: proc(j: ^Job) {
	context.allocator = virtual.arena_allocator(&j.arena)
	a := j.action
	switch a.type {
	case .None, .Play, .Rename, .Save:
	case .Delete:
		if e := remove_all_err(a.entry.path); e != nil {j.err = e}
		j.result = fmt.aprintf("Deleted %q", a.entry.name)
	case .Load:
		j.err = job_load(j)
	case .Quit_Save:
		j.err = job_quit_save(j)
	case .Stage:
		j.err = job_stage(j)
	}
}

remove_all_err :: proc(p: string) -> Err {
	if e := os.remove_all(p); e != nil {return os_err("remove", p, e)}
	return nil
}

job_load :: proc(j: ^Job) -> Err {
	a := j.action
	if r := load_block_reason(game_status(j.proxy)); r != "" {return r}
	msg := backup_to_recent(j.root, j.live, j.loaded, state = true) or_return
	job_log(msg)
	what := ""
	if a.progress {
		restore_progress(j.live, entry_data(a.entry)) or_return
		what = " progress"
	} else {
		restore(j.live, entry_data(a.entry)) or_return
		if a.reset {
			reset_set_pieces(j.live.save00) or_return
			job_log("Reset set pieces")
		}
		j.new_loaded = Loaded{a.entry.name, a.entry.meta.hash}
	}
	j.result = fmt.aprintf("Loaded%s %q", what, a.entry.name)
	return nil
}

job_quit_save :: proc(j: ^Job) -> Err {
	if j.action.found {
		j.result = found_on_start(j.root, j.live, j.ew) or_return
	} else {
		j.result = backup_to_recent(j.root, j.live, {}, label = "Save & Quit", ew = j.ew, check = true) or_return
	}
	if j.ew || j.action.found { // the proxy may have written before this entry existed
		if m := attach_pending(j.root) or_return; m != "" {j.result = fmt.aprintf("%s. %s", j.result, m)}
	}
	return nil
}

job_stage :: proc(j: ^Job) -> Err {
	if j.action.found {
		staged := stage_unknown(j.root, j.live.ew_state) or_return
		j.result = staged ? "Staged the proxy's save_state" : "Start check: no new save_state"
	} else {
		stage_pending(j.root, j.live.ew_state) or_return
		j.result = "Staged the proxy's save_state"
	}
	if m := attach_pending(j.root) or_return; m != "" {j.result = fmt.aprintf("%s. %s", j.result, m)}
	return nil
}

// The load's swaps rewrote player.xml and save_state/ (mtime included): neither is a Save & Quit
// or a proxy write, and a Stage flagged meanwhile would attach the loaded world over a newer one.
rebaseline_after_load :: proc(app: ^App) {
	app.quit_seen = player_mtime(app)
	app.quit_pending = false
	app.ew_seen = ew_mtime(app)
	app.stage_pending = false
}

// Record the last loaded save, freeing the previous one. An existing key is kept by the map.
set_loaded :: proc(st: ^State, l: Loaded) {
	if old, ok := st.loaded[LOADED_KEY]; ok {
		delete(old.name, heap)
		delete(old.hash, heap)
		st.loaded[LOADED_KEY] = Loaded{strings.clone(l.name, heap), strings.clone(l.hash, heap)}
		return
	}
	if st.loaded == nil {st.loaded = make(map[string]Loaded, heap)}
	st.loaded[strings.clone(LOADED_KEY, heap)] = Loaded{strings.clone(l.name, heap), strings.clone(l.hash, heap)}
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
		app_log(app, fmt.tprintf("Error: %s", err))
	} else {
		app_log(app, j.result)
	}
	if j.action.type == .Load {
		rebaseline_after_load(app)
	}
	if j.action.type == .Quit_Save && !app.running.noita {set_ew_session(app, false)}
	changed := false
	if l, ok := j.new_loaded.?; ok {
		set_loaded(&app.state, l)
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
	steam_cmd_tick(app)
	prev := app.running
	app.running = game_status(app.settings.proxy_exe)
	if app.running.noita || app.running.proxy {app.launch_until = 0}
	if prev.noita != app.running.noita {
		app_log(app, app.running.noita ? "Noita started" : "Noita exited")
		if app.running.noita {set_ew_session(app, false)}
		refresh_lists(app)
	}
	if app.running.noita && app.running.proxy && !app.ew_session {
		for pid in pids_named(proxy_name(app.settings.proxy_exe)) {
			if ew_connected(pid) {
				set_ew_session(app, true)
				app_log(app, "Entangled Worlds session detected")
				break
			}
		}
	}
	// The proxy writes run_info_v2.bit last, so its mtime marks a new save_state/.
	if t := ew_mtime(app); t != app.ew_seen {
		app.ew_seen = t
		if t != {} {app.stage_pending = true}
	}
	if app.start_stage && !app.running.proxy && !app.found_pending && !app.quit_pending && app.job == nil && app.resolved_ew != "" {
		app.start_stage = false
		run_action(app, {type = .Stage, found = true})
	}
	if app.stage_pending && app.job == nil && app.resolved_ew != "" {
		app.stage_pending = false
		run_action(app, {type = .Stage})
	}
	// Noita rewrites player.xml only on Save & Quit; copy once the game has exited.
	if t := player_mtime(app); t != app.quit_seen {
		app.quit_seen = t
		if t != {} {app.quit_pending = true}
	}
	if app.found_pending && !app.running.noita && app.job == nil {
		app.found_pending = false
		run_action(app, {type = .Quit_Save, found = true})
	}
	if app.quit_pending && !app.running.noita && app.job == nil {
		app.quit_pending = false
		run_action(app, {type = .Quit_Save})
	}
}

ew_mtime :: proc(app: ^App) -> time.Time {
	if app.resolved_ew == "" {return {}}
	fi, e := os.stat(join(app.resolved_ew, RUN_INFO), context.temp_allocator)
	return e == nil ? fi.modification_time : {}
}

set_ew_session :: proc(app: ^App, on: bool) {
	if app.ew_session == on {return}
	app.ew_session = on
	if err, bad := save_session(data_dir(app.settings), on).?; bad {app_log(app, fmt.tprintf("Error: saving session: %s", err))}
}

player_mtime :: proc(app: ^App) -> time.Time {
	lv, ok := live(app)
	if !ok {return {}}
	fi, e := os.stat(join(lv.save00, "player.xml"), context.temp_allocator)
	return e == nil ? fi.modification_time : {}
}

can_load :: proc(app: ^App) -> bool {return load_block_reason(app.running) == ""}

// Route an action through a confirmation when it can lose something.
request :: proc(app: ^App, a: Action) {
	#partial switch a.type {
	case .Load:
		if r := load_block_reason(app.running); r != "" {
			app_log(app, fmt.tprintf("Error: %s", r))
			break
		}
		warn := make([dynamic]string, context.temp_allocator)
		if a.entry.meta.mid_run && !a.progress {append(&warn, "On launch choose Restore")}
		c := Confirm {
			title = fmt.aprintf(a.progress ? "Restore progress of \"%s\"?" : "Load \"%s\"?", a.entry.name, allocator = heap),
			ok = a.progress ? "Restore" : "Load",
			warn = strings.clone(strings.join(warn[:], "\n", context.temp_allocator), heap),
			action = clone_action(a),
		}
		if a.entry.meta.mid_run && !a.progress {c.check_label, c.check_tip = "Reset holy mountains", "Restocks used ones"}
		app.confirm = c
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
	case .Save:
		field_set(&app.rename, "")
		app.fresh_dialog = true
		app.confirm = Confirm{title = "Save as", ok = "Save", action = clone_action(a), input = true}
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
		how := ""
		s := app.settings
		if a.ew {
			cmd := ""
			switch ew_launch(s) {
			case .Default:
			case .Steam: cmd, err = steam_cmd(app.install_dir) // built now, not from the cache
			case .Custom: cmd = strings.trim_space(s.ew_cmd)
			}
			if err == nil {
				if s.proxy_exe == "" {
					err = "proxy path not set"
				} else if ew_launch(s) == .Custom && cmd == "" {
					err = "EW launch command is empty"
				} else {
					err = launch_proxy(s.proxy_exe, cmd)
				}
			}
			how = "Started the Entangled Worlds proxy"
		} else if noita_launch(s) == .Custom {
			err = launch_custom(s.noita_cmd, app.install_dir)
			how = "Started Noita with the custom command"
		} else {
			err = launch_steam()
			how = "Started Noita via Steam"
		}
		if e, bad := err.?; bad {
			app_log(app, fmt.tprintf("Error: launch failed: %s", e))
		} else {
			app.launch_until = rl.GetTime() + LAUNCH_COOLDOWN
			app_log(app, how)
		}
		return
	}
	#partial switch a.type {
	case .Rename:
		rename_entry(app, a)
		return
	case .Save:
		if e, bad := save_from_recent(data_dir(app.settings), a.entry, a.name).?; bad {
			app_log(app, fmt.tprintf("Error: %s", e))
		} else {
			app_log(app, fmt.tprintf("Saved %q", strings.trim_space(a.name)))
		}
		refresh_lists(app)
		return
	case .Load:
		if r := load_block_reason(app.running); r != "" {
			app_log(app, fmt.tprintf("Error: %s", r))
			return
		}
	}
	if a.type == .Stage {
		start_job(app, "Staging", a, Live{"", app.resolved_ew})
		return
	}
	lv, ok := live(app)
	if !ok {
		app_log(app, "Noita save folder not found. Set it in Settings.")
		return
	}
	label := "Working"
	#partial switch a.type {
	case .Load:
		label = "Loading"
		if !app.settings.cloud_warned {
			app.confirm = Confirm{title = "Steam Cloud", warn = "May overwrite loaded saves", ok = "OK", notice = true}
		}
	case .Delete: label = "Deleting"; app.selected = ""
	case .Quit_Save: label = "Saving"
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
	app.ew_session = load_session(data_dir(app.settings))
	app.log = make([dynamic]string, heap)
	app.open_sections = make(map[string]bool, heap)
	app.details = make(map[string]^Detail, heap)
	app.last_poll = -POLL_SECS
	_ = virtual.arena_init_growing(&app.lists_arena)
	resolve_paths(app)
	load_game_data(app)
	app.running = game_status(app.settings.proxy_exe) // so a running Noita isn't a new session
	lv0, _ := live(app)
	if n := startup_recover(data_dir(app.settings), lv0); n > 0 {
		app_log(app, fmt.tprintf("Recovered or removed %d leftovers of an interrupted swap", n))
	}
	refresh_lists(app)
	form_load(app)
	app.quit_seen = player_mtime(app)
	app.ew_seen = ew_mtime(app) // later changes are staged by the mtime watch
	app.start_stage = true
	app.found_pending = true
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
		steam_cmd_poll()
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
		picker_ui()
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
