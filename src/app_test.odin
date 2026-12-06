package main

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:sync"
import "core:testing"
import "core:time"

@(test)
set_loaded_replaces_without_leaking :: proc(t: ^testing.T) {
	heap = runtime.heap_allocator()
	st: State
	set_loaded(&st, {"a", "h1"})
	set_loaded(&st, {"b", "h2"})
	testing.expect_value(t, len(st.loaded), 1)
	testing.expect_value(t, st.loaded[LOADED_KEY], Loaded{"b", "h2"})
	for k, v in st.loaded {delete(k, heap); delete(v.name, heap); delete(v.hash, heap)}
	delete(st.loaded)
}

@(test)
load_clears_pending_stage_and_rebaselines :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("rebase")
	defer os.remove_all(f.root)
	app := new(App)
	app.resolved_root = f.root
	app.resolved_ew = f.live.ew_state
	// the loader's swap rewrote the files, and the poll noticed during the job
	put(join(f.live.ew_state, RUN_INFO), "x")
	app.stage_pending, app.quit_pending = true, true
	rebaseline_after_load(app)
	testing.expect(t, !app.stage_pending)
	testing.expect(t, !app.quit_pending)
	testing.expect_value(t, app.ew_seen, ew_mtime(app))
}

@(test)
details_are_bounded_to_listed_entries :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	heap = runtime.heap_allocator()
	app := new(App)
	app.details = make(map[string]^Detail, heap)
	keep := Entry{name = "k", path = "/x/recent/k", meta = {created = "2026-01-01 00:00:00"}}
	gone := Entry{name = "g", path = "/x/recent/g", meta = {created = "2026-01-02 00:00:00"}}
	for e in ([]Entry{keep, gone}) {
		d := new(Detail, heap)
		_ = virtual.arena_init_growing(&d.arena)
		sync.atomic_store(&d.done, true)
		e := e
		app.details[fmt.aprintf("%s|%s", e.path, e.meta.created, allocator = heap)] = d
	}
	append(&app.lists.recent, keep)
	prune_details(app)
	testing.expect_value(t, len(app.details), 1)
	e := keep
	testing.expect(t, detail_key(&e) in app.details)
	for k, d in app.details {
		virtual.arena_destroy(&d.arena)
		free(d, heap)
		delete(k, heap)
	}
	delete(app.details)
}

@(test)
play_buttons_cool_down_after_launch :: proc(t: ^testing.T) {
	app: App
	testing.expect(t, !launch_cooling(&app, 5))
	app.launch_until = 5 + LAUNCH_COOLDOWN
	testing.expect(t, launch_cooling(&app, 6))
	testing.expect(t, !launch_cooling(&app, 5 + LAUNCH_COOLDOWN + 1))
}

when ODIN_OS == .Linux {
	@(test)
	custom_launch_runs_in_the_install_dir :: proc(t: ^testing.T) {
		arena := new_arena()
		defer drop_arena(arena)
		context.allocator = virtual.arena_allocator(arena)
		heap = runtime.heap_allocator()
		tmp, _ := os.temp_directory(context.allocator)
		base := join(tmp, fmt.aprintf("nmv-test-cwd-%d", os.get_pid()))
		os.remove_all(base)
		defer os.remove_all(base)
		install := join(base, "Noita")
		os.make_directory_all(install)
		out := join(base, "pwd.txt")
		testing.expect_value(t, launch_custom(fmt.aprintf(`sh -c "pwd > '%s'"`, out), install), nil)
		for _ in 0 ..< 100 {
			if os.exists(out) && len(read(out)) > 0 {break}
			time.sleep(20 * time.Millisecond)
		}
		real, _ := os.get_absolute_path(install, context.allocator)
		got := read(out)
		testing.expect_value(t, got, fmt.aprintf("%s\n", real))
	}
}
