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
import mu "vendor:microui"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"

POLL_SECS :: 2.0
CLOSE_GRACE :: 10 * time.Second
LOG_H :: 150

Tab :: enum {
	Runs,
	Unlocks,
	Ew,
	Recent,
	Autosave,
	Settings,
}

TAB_LABELS := [Tab]string {
	.Runs     = "Runs",
	.Unlocks  = "Unlocks",
	.Ew       = "Entangled Worlds",
	.Recent   = "Recent",
	.Autosave = "Autosave",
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
}

Action :: struct {
	type:    Action_Type,
	kind:    Kind,
	name:    string,
	entry:   Entry,
	on_exit: bool,
	ew:      bool,
	reset:   bool, // load: reset set pieces
}

Confirm :: struct {
	title, body, ok: string,
	action:          Action,
	check_label:     string, // optional checkbox, sets action.reset
	check:           bool,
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
	limit:          int,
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
	buf: [1024]u8,
	len: int,
}

field_set :: proc(f: ^Field, s: string) {f.len = copy(f.buf[:], s)}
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
	lists_arena:           virtual.Arena,
	lists:                 Lists,
	f_data, f_root, f_ew, f_proxy: Field,
	f_limit, f_scale:      mu.Real,
	f_autosave:            bool,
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
}

form_load :: proc(app: ^App) {
	s := app.settings
	field_set(&app.f_data, s.data_dir)
	field_set(&app.f_root, s.noita_save_root)
	field_set(&app.f_ew, s.ew_save_state)
	field_set(&app.f_proxy, s.proxy_exe)
	app.f_autosave = s.autosave
	app.f_limit = mu.Real(s.recent_limit)
	app.f_scale = mu.Real(s.ui_scale)
}

form_apply :: proc(app: ^App) {
	context.allocator = heap
	s := &app.settings
	s.data_dir = strings.clone(field_str(&app.f_data), heap)
	s.noita_save_root = strings.clone(field_str(&app.f_root), heap)
	s.ew_save_state = strings.clone(field_str(&app.f_ew), heap)
	s.proxy_exe = strings.clone(field_str(&app.f_proxy), heap)
	s.autosave = app.f_autosave
	s.recent_limit = max(int(app.f_limit), 1)
	s.ui_scale = f32(app.f_scale)
	persist_settings(app)
	app.state = load_state(data_dir(s^), heap)
	resolve_paths(app)
	refresh_lists(app)
	app_log(app, "Settings saved")
}

persist_settings :: proc(app: ^App) {
	if err, bad := save_settings(app.settings).?; bad {app_log(app, fmt.tprintf("Error: saving settings: %s", err))}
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
	j.limit = app.settings.recent_limit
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
	case .None, .Play:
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
	msg := backup_to_recent(j.root, j.live, a.kind, j.loaded, j.limit) or_return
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
		b := strings.builder_make(heap)
		fmt.sbprintf(&b, "Load %s \"%s\" into the live save?\nThe current state is backed up to Recent first.", kind_label(a.kind), a.entry.name)
		r := app.running
		if r.noita || r.proxy {
			what := r.noita && r.proxy ? "Noita and the Entangled Worlds proxy" : r.noita ? "Noita" : "The Entangled Worlds proxy"
			fmt.sbprintf(&b, "\n\n%s will be closed and restarted. Progress since Noita's last autosave (up to 3 min) will be lost.", what)
		}
		if a.entry.meta.mid_run {
			fmt.sbprint(&b, "\n\nThis save was taken mid-run and restores like a crash: Noita will say an autosave was found, choose Restore (\"Nah. Destroy it\" deletes the run). Holy mountains and other set pieces may come back broken.")
		}
		if !app.settings.cloud_warned {
			fmt.sbprint(&b, "\n\nSteam Cloud syncs this save. On the next launch Steam may report a conflict or restore its cloud copy over the loaded save. Turn off Steam Cloud for Noita, or pick the local copy when Steam asks. This warning is shown once.")
		}
		ok := r.noita || r.proxy ? "Close game and load" : "Load"
		check := a.entry.meta.mid_run ? "Reset set pieces (fixes broken holy mountains; used ones come back restocked)" : ""
		app.confirm = Confirm{fmt.aprintf("Load %s", kind_label(a.kind), allocator = heap), strings.to_string(b), ok, clone_action(a), check, false}
	case .Save:
		lv, ok := live(app)
		if a.kind == .Unlocks || !ok || !mid_run(lv.save00) {
			run_action(app, a)
			break
		}
		body := "Noita is mid-run. This save will restore like a crash: holy mountains and other set pieces may come back broken.\n\nFor an exact save, use Save & Quit in Noita first, then save here."
		app.confirm = Confirm{"Save mid-run", strings.clone(body, heap), "Save anyway", clone_action(a), "", false}
	case .Delete:
		app.confirm = Confirm{"Delete save", fmt.aprintf("Delete \"%s\"? This cannot be undone.", a.entry.name, allocator = heap), "Delete", clone_action(a), "", false}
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
			app.settings.cloud_warned = true
			persist_settings(app)
		}
	case .Delete: label = "Deleting"; app.selected = ""
	case .Autosave: label = "Autosaving"
	}
	start_job(app, label, a, lv)
}

// ---- UI helpers ----

button_if :: proc(ctx: ^mu.Context, label: string, enabled: bool) -> bool {
	if enabled {return .SUBMIT in mu.button(ctx, label)}
	saved := ctx.style.colors
	ctx.style.colors[.TEXT] = {110, 110, 110, 255}
	ctx.style.colors[.BUTTON] = {45, 45, 45, 255}
	mu.button(ctx, label, .NONE, {.ALIGN_CENTER, .NO_INTERACT})
	ctx.style.colors = saved
	return false
}

selectable :: proc(ctx: ^mu.Context, label: string, selected: bool) -> bool {
	saved := ctx.style.colors
	if selected {ctx.style.colors[.BUTTON] = {60, 90, 140, 255}} else {ctx.style.colors[.BUTTON] = ctx.style.colors[.PANEL_BG]}
	res := mu.button(ctx, label, .NONE, {})
	ctx.style.colors = saved
	return .SUBMIT in res
}

dim_label :: proc(ctx: ^mu.Context, s: string) {
	saved := ctx.style.colors[.TEXT]
	ctx.style.colors[.TEXT] = {130, 130, 130, 255}
	mu.label(ctx, s)
	ctx.style.colors[.TEXT] = saved
}

// ---- UI ----

ui :: proc(ctx: ^mu.Context, app: ^App) -> (act: Action) {
	w, h := ui_size()
	if cnt := mu.get_container(ctx, "main"); cnt != nil {cnt.rect = {0, 0, w, h}}
	if !mu.begin_window(ctx, "main", {0, 0, w, h}, {.NO_TITLE, .NO_RESIZE, .NO_CLOSE, .NO_SCROLL}) {return}
	defer mu.end_window(ctx)
	busy := app.job != nil
	modal := app.confirm != nil

	// status + launch
	mu.layout_row(ctx, {140, 140, 80, 200, -1})
	mu.label(ctx, fmt.tprintf("Noita: %s", app.running.noita ? "running" : "not running"))
	mu.label(ctx, fmt.tprintf("Proxy: %s", app.running.proxy ? "running" : "not running"))
	idle := !app.running.noita && !busy && !modal
	if button_if(ctx, "Play", idle) {act = {type = .Play}}
	if button_if(ctx, "Play with Entangled Worlds", idle && app.settings.proxy_exe != "" && !app.running.proxy) {act = {type = .Play, ew = true}}
	if busy {mu.label(ctx, fmt.tprintf("%s...", app.job.label))} else {mu.label(ctx, "")}

	// tabs
	mu.layout_row(ctx, {80, 80, 140, 80, 80, 80})
	for t in Tab {
		if selectable(ctx, TAB_LABELS[t], app.tab == t) && !modal && app.tab != t {
			app.tab = t
			app.selected = ""
		}
	}

	mu.layout_row(ctx, {-1}, -LOG_H)
	mu.begin_panel(ctx, "content")
	a: Action
	if k, ok := tab_kind(app.tab); ok {
		a = saves_tab(ctx, app, k)
	} else {
		#partial switch app.tab {
		case .Recent: a = recent_tab(ctx, app)
		case .Autosave: a = autosave_tab(ctx, app)
		case .Settings: settings_tab(ctx, app)
		}
	}
	if a.type != .None {act = a}
	mu.end_panel(ctx)

	mu.layout_row(ctx, {-1}, -1)
	mu.begin_panel(ctx, "log")
	log_cnt := mu.get_current_container(ctx)
	mu.layout_row(ctx, {-1})
	for l in app.log {mu.label(ctx, l)}
	mu.end_panel(ctx)
	if app.log_seen != len(app.log) {
		app.log_seen = len(app.log)
		log_cnt.scroll.y = log_cnt.content_size.y
	}

	if modal {act = {}}
	return
}

entry_list :: proc(ctx: ^mu.Context, app: ^App, entries: []Entry, show_name := true) -> (sel: ^Entry) {
	if len(entries) == 0 {
		dim_label(ctx, "Nothing here yet.")
		return
	}
	mu.layout_row(ctx, {-1})
	for &e in entries {
		b := strings.builder_make(context.temp_allocator)
		if show_name {fmt.sbprintf(&b, "%s    ", e.name)}
		strings.write_string(&b, e.meta.created)
		if e.meta.note != "" {fmt.sbprintf(&b, "    (%s)", e.meta.note)}
		if e.meta.mid_run {strings.write_string(&b, "    [mid-run: restores like a crash]")}
		text := strings.to_string(b)
		is_sel := app.selected == e.path
		if selectable(ctx, text, is_sel) {
			delete(app.selected, heap)
			app.selected = strings.clone(e.path, heap)
		}
		if app.selected == e.path {sel = &e}
	}
	return
}

selection_buttons :: proc(ctx: ^mu.Context, app: ^App, kind: Kind, sel: ^Entry, deletable: bool) -> (act: Action) {
	mu.layout_row(ctx, {140, 140})
	_, have_live := live(app)
	ok := sel != nil && app.job == nil
	if button_if(ctx, "Load selected", ok && have_live) {act = {type = .Load, kind = kind, entry = sel^}}
	if deletable && button_if(ctx, "Delete selected", ok) {act = {type = .Delete, entry = sel^}}
	return
}

saves_tab :: proc(ctx: ^mu.Context, app: ^App, kind: Kind) -> (act: Action) {
	ew_missing := kind == .Ew && app.resolved_ew == ""
	_, have_live := live(app)
	mu.layout_row(ctx, {220, 260})
	mu.textbox(ctx, app.name.buf[:], &app.name.len)
	name := string(app.name.buf[:app.name.len])
	if button_if(ctx, fmt.tprintf("Save current %s", kind_label(kind)), app.job == nil && valid_name(name) && have_live && !ew_missing) {
		act = {type = .Save, kind = kind, name = name}
	}
	if ew_missing {
		mu.layout_row(ctx, {-1})
		mu.label(ctx, "Entangled Worlds save_state folder not set.")
	}
	sel := entry_list(ctx, app, app.lists.named[kind][:])
	if a := selection_buttons(ctx, app, kind, sel, true); a.type != .None {act = a}
	return
}

recent_tab :: proc(ctx: ^mu.Context, app: ^App) -> (act: Action) {
	mu.layout_row(ctx, {80, 80, 140})
	for k in Kind {
		if selectable(ctx, kind_label(k), app.recent_kind == k) && app.recent_kind != k {
			app.recent_kind = k
			app.selected = ""
		}
	}
	mu.layout_row(ctx, {-1})
	dim_label(ctx, fmt.tprintf("Saves replaced by a load. The newest %d per kind are kept.", app.settings.recent_limit))
	sel := entry_list(ctx, app, app.lists.recent[app.recent_kind][:])
	return selection_buttons(ctx, app, app.recent_kind, sel, false)
}

autosave_tab :: proc(ctx: ^mu.Context, app: ^App) -> (act: Action) {
	mu.layout_row(ctx, {-1})
	if app.settings.autosave {
		mu.label(ctx, fmt.tprintf("Copies the run after each of Noita's autosaves (every 3 min) and when it exits. Newest %d per run, last %d runs.", AUTOSAVES_PER_RUN, AUTOSAVE_RUNS))
	} else {
		mu.label(ctx, "Autosave is off. Turn it on in Settings.")
	}
	if len(app.lists.autosave) == 0 {
		dim_label(ctx, "No autosave yet.")
		return
	}
	sel: ^Entry
	for g in app.lists.autosave {
		mu.layout_row(ctx, {-1})
		dim_label(ctx, fmt.tprintf("Run started %s", pretty_run_id(g.run)))
		if s := entry_list(ctx, app, g.entries[:], show_name = false); s != nil {sel = s}
	}
	mu.layout_row(ctx, {140})
	_, have_live := live(app)
	if button_if(ctx, "Load selected", sel != nil && app.job == nil && have_live) {
		e := sel^
		e.name = fmt.tprintf("autosave %s", e.meta.created)
		act = {type = .Load, kind = e.meta.kind, entry = e}
	}
	return
}

settings_tab :: proc(ctx: ^mu.Context, app: ^App) {
	row :: proc(ctx: ^mu.Context, label: string, f: ^Field, auto: string) {
		mu.layout_row(ctx, {230, -1})
		mu.label(ctx, label)
		mu.push_id(ctx, uintptr(f))
		mu.textbox(ctx, f.buf[:], &f.len)
		mu.pop_id(ctx)
		mu.label(ctx, "")
		dim_label(ctx, auto == "" ? "auto: not found" : fmt.tprintf("auto: %s", auto))
	}
	row(ctx, "App data folder", &app.f_data, default_app_dir())
	row(ctx, "Noita save folder", &app.f_root, detect_save_root_cached())
	row(ctx, "Entangled Worlds save_state", &app.f_ew, default_ew_state())
	mu.layout_row(ctx, {230, -1})
	mu.label(ctx, "Entangled Worlds proxy executable")
	mu.textbox(ctx, app.f_proxy.buf[:], &app.f_proxy.len)
	mu.label(ctx, "")
	dim_label(ctx, "required for Entangled Worlds; no default")
	mu.layout_row(ctx, {230, 120})
	mu.label(ctx, "Autosave")
	mu.checkbox(ctx, "after Noita's autosaves and on exit", &app.f_autosave)
	mu.label(ctx, "Recent entries per kind")
	mu.number(ctx, &app.f_limit, 1, "%.0f")
	mu.label(ctx, "UI scale (0 = auto)")
	mu.number(ctx, &app.f_scale, 0.05, "%.2f")
	app.f_limit = clamp(app.f_limit, 1, 1000)
	app.f_scale = clamp(app.f_scale, 0, 4)
	mu.layout_row(ctx, {230, -1})
	mu.label(ctx, "")
	dim_label(ctx, fmt.tprintf("auto: %.2f", os_scale))
	mu.layout_row(ctx, {-1})
	dim_label(ctx, "Empty path fields use the auto-detected value.")
	mu.layout_row(ctx, {100})
	if .SUBMIT in mu.button(ctx, "Apply") {form_apply(app)}
}

// Detection scans Steam libraries; do it once per second at most.
detect_cache: struct {
	at:    f64,
	value: string,
}

detect_save_root_cached :: proc() -> string {
	now := rl.GetTime()
	if detect_cache.at == 0 || now - detect_cache.at > 1 {
		delete(detect_cache.value, heap)
		detect_cache.value = strings.clone(detect_save_root(), heap)
		detect_cache.at = now
	}
	return detect_cache.value
}

confirm_window :: proc(ctx: ^mu.Context, app: ^App) -> (act: Action) {
	c, ok := &app.confirm.?
	if !ok {return}
	w, h := ui_size()
	cw, ch := min(w - 40, i32(520)), min(h - 40, i32(260))
	rect := mu.Rect{(w - cw) / 2, (h - ch) / 2, cw, ch}
	if cnt := mu.get_container(ctx, "confirm"); cnt != nil {
		cnt.rect = rect
		cnt.open = true
		mu.bring_to_front(ctx, cnt)
	}
	close := false
	if mu.begin_window(ctx, "confirm", rect, {.NO_CLOSE, .NO_RESIZE, .NO_TITLE}) {
		mu.layout_row(ctx, {-1})
		mu.label(ctx, c.title)
		mu.text(ctx, c.body)
		if c.check_label != "" {mu.checkbox(ctx, c.check_label, &c.check)}
		mu.layout_row(ctx, {120, 180})
		if .SUBMIT in mu.button(ctx, "Cancel") {close = true}
		if .SUBMIT in mu.button(ctx, c.ok) {
			act = c.action
			act.reset = c.check
			close = true
		}
		mu.end_window(ctx)
	}
	// Cancel is the default.
	if key_pressed(.ESCAPE) || key_pressed(.ENTER) {close = true}
	if close {app.confirm = nil}
	return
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
	app.last_poll = -POLL_SECS
	_ = virtual.arena_init_growing(&app.lists_arena)
	resolve_paths(app)
	refresh_lists(app)
	form_load(app)
	if lv, ok := live(app); ok {
		app_log(app, fmt.tprintf("Live save: %s", lv.save00))
	} else {
		app_log(app, "Noita save folder not found. Set it in Settings.")
	}

	rl.SetTraceLogLevel(.WARNING)
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .WINDOW_HIDDEN, .WINDOW_HIGHDPI})
	rl.InitWindow(900, 600, "Noita Multiverse")
	defer rl.CloseWindow()
	update_scale(app.settings.ui_scale)
	rl.ClearWindowState({.WINDOW_HIDDEN})
	rl.SetExitKey(.KEY_NULL)
	rl.SetTargetFPS(30)

	ctx := new(mu.Context)
	ui_init(ctx)

	// Debug: NMV_SCREENSHOT=file.png [NMV_TAB=n] saves one frame and exits.
	shot, want_shot := os.lookup_env("NMV_SCREENSHOT", heap)
	if t, ok := os.lookup_env("NMV_TAB", heap); ok {app.tab = Tab(clamp(int(t[0] - '0'), 0, len(Tab) - 1))}
	frames := 0
	when HARNESS {harness_init()}

	for !rl.WindowShouldClose() {
		context.allocator = context.temp_allocator
		poll_job(app)
		poll_game(app)
		update_scale(app.settings.ui_scale)
		when HARNESS {if harness_frame(app) {break}}

		ui_input(ctx)
		mu.begin(ctx)
		act := ui(ctx, app)
		confirmed := confirm_window(ctx, app)
		mu.end(ctx)
		ui_render(ctx)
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
