package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:testing"

new_arena :: proc() -> ^virtual.Arena {
	a := new(virtual.Arena)
	_ = virtual.arena_init_growing(a)
	return a
}

drop_arena :: proc(a: ^virtual.Arena) {
	virtual.arena_destroy(a)
	free(a)
}

Fx :: struct {
	root:  string,
	live:  Live,
	store: string,
}

put :: proc(p, s: string) {
	os.make_directory_all(dir_of(p))
	_ = os.write_entire_file(p, s)
}

read :: proc(p: string) -> string {
	d, _ := os.read_entire_file(p, context.allocator)
	return string(d)
}

fx :: proc(tag: string) -> Fx {
	tmp, _ := os.temp_directory(context.allocator)
	root := join(tmp, fmt.aprintf("nmv-test-%s-%d", tag, os.get_pid()))
	os.remove_all(root)
	save00 := join(root, "game", "save00")
	put(join(save00, "player.xml"), "player A")
	put(join(save00, "mod_config.xml"), "mods A")
	put(join(save00, "world", "chunk_0"), "world A")
	put(join(save00, "persistent", "flags", "f1"), "unlock A")
	put(join(save00, "stats", "s"), "stats A")
	ew := join(root, "ew", "save_state")
	put(join(ew, "state.bin"), "ew A")
	return Fx{root, Live{save00, ew}, join(root, "store")}
}

set_run :: proc(f: Fx, tag: string) {
	put(join(f.live.save00, "player.xml"), fmt.aprintf("player %s", tag))
	put(join(f.live.save00, "mod_config.xml"), fmt.aprintf("mods %s", tag))
	put(join(f.live.save00, "world", "chunk_0"), fmt.aprintf("world %s", tag))
}

// Test helper: capture the live state as a named save.
save_named :: proc(root: string, live: Live, name: string, check: bool) -> (meta: Meta, err: Err) {
	mkdir_all(named_dir(root)) or_return
	return capture(live, join(named_dir(root), name), check, "")
}

@(test)
run_roundtrip_keeps_progress_and_stats :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("run")
	defer os.remove_all(f.root)
	meta, err := save_named(f.store, f.live, "a", false)
	testing.expect_value(t, err, nil)
	h, _ := live_hash(f.live, false)
	testing.expect_value(t, meta.hash, h)
	data := join(named_dir(f.store), "a", DATA)
	testing.expect(t, os.exists(join(data, "mod_config.xml")))
	testing.expect_value(t, read(join(data, PERSISTENT, "flags", "f1")), "unlock A")
	testing.expect(t, !os.exists(join(data, STATS)))

	set_run(f, "B")
	put(join(f.live.save00, "persistent", "flags", "f1"), "unlock B")
	put(join(f.live.save00, "stats", "s"), "stats B")
	e := list_entries(named_dir(f.store))[0]
	testing.expect_value(t, restore(f.live, entry_data(e)), nil)

	s := f.live.save00
	testing.expect_value(t, read(join(s, "player.xml")), "player A")
	testing.expect_value(t, read(join(s, "mod_config.xml")), "mods A")
	testing.expect_value(t, read(join(s, "world", "chunk_0")), "world A")
	testing.expect_value(t, read(join(s, "persistent", "flags", "f1")), "unlock B") // live progress kept
	testing.expect_value(t, read(join(s, "stats", "s")), "stats B")
	testing.expect(t, !os.exists(sibling(s, "mv-new")))
	testing.expect(t, !os.exists(sibling(s, "mv-old")))
}

@(test)
progress_restore_keeps_run_and_stats :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("prog")
	defer os.remove_all(f.root)
	_, err := save_named(f.store, f.live, "u", false)
	testing.expect_value(t, err, nil)
	set_run(f, "B")
	put(join(f.live.save00, "persistent", "flags", "f1"), "unlock B")
	put(join(f.live.save00, "persistent", "flags", "f2"), "extra")
	put(join(f.live.save00, "stats", "s"), "stats B")
	e := list_entries(named_dir(f.store))[0]
	testing.expect(t, has_progress(e))
	testing.expect_value(t, restore_progress(f.live, entry_data(e)), nil)
	s := f.live.save00
	testing.expect_value(t, read(join(s, "persistent", "flags", "f1")), "unlock A")
	testing.expect(t, !os.exists(join(s, "persistent", "flags", "f2")))
	testing.expect_value(t, read(join(s, "player.xml")), "player B")
	testing.expect_value(t, read(join(s, "stats", "s")), "stats B")
}

@(test)
unlock_only_change_makes_new_recent_entry :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("unlrec")
	defer os.remove_all(f.root)
	_, err := backup_to_recent(f.store, f.live, {}, label = "Save & Quit")
	testing.expect_value(t, err, nil)
	_, err = backup_to_recent(f.store, f.live, {}, label = "Save & Quit")
	testing.expect_value(t, len(list_entries(recent_dir(f.store))), 1) // unchanged: skipped
	put(join(f.live.save00, "persistent", "flags", "f2"), "new")
	_, err = backup_to_recent(f.store, f.live, {}, label = "Save & Quit")
	rec := list_entries(recent_dir(f.store))
	testing.expect_value(t, len(rec), 2)
	testing.expect_value(t, rec[0].meta.note, "Save & Quit")
}

@(test)
save_from_recent_moves_entry :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("mv")
	defer os.remove_all(f.root)
	backup_to_recent(f.store, f.live, {})
	e := list_entries(recent_dir(f.store))[0]
	testing.expect(t, save_from_recent(f.store, e, "../x") != nil)
	testing.expect_value(t, save_from_recent(f.store, e, "keep"), nil)
	testing.expect_value(t, len(list_entries(recent_dir(f.store))), 0)
	testing.expect_value(t, read(join(entry_data(list_entries(named_dir(f.store))[0]), "player.xml")), "player A")
}

@(test)
recent_skips_known_and_trims :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("rec")
	defer os.remove_all(f.root)
	save_named(f.store, f.live, "a", false)
	msg, err := backup_to_recent(f.store, f.live, {}, 2)
	testing.expect_value(t, err, nil)
	testing.expectf(t, strings.contains(msg, "unchanged"), "msg: %s", msg)
	testing.expect_value(t, len(list_entries(recent_dir(f.store))), 0)

	h, _ := live_hash(f.live, false)
	loaded := Loaded{"a", h}
	for i in 0 ..< 3 {
		set_run(f, fmt.aprintf("R%d", i))
		_, err = backup_to_recent(f.store, f.live, loaded, 2)
		testing.expect_value(t, err, nil)
	}
	rec := list_entries(recent_dir(f.store))
	testing.expect_value(t, len(rec), 2)
	testing.expect_value(t, rec[0].meta.note, "loaded from a, then played")
	testing.expect_value(t, read(join(entry_data(rec[0]), "player.xml")), "player R2")

	os.remove(join(f.live.save00, "player.xml"))
	os.remove_all(join(f.live.save00, PERSISTENT)) // progress alone would still be backed up
	msg, _ = backup_to_recent(f.store, f.live, {}, 2)
	testing.expectf(t, strings.contains(msg, "empty"), "msg: %s", msg)
}

set_session :: proc(f: Fx, id: string) {
	put(join(f.live.save00, "world_state.xml"), fmt.aprintf(`<Entity session_stat_file="??STA/sessions/%s" />`, id))
}

@(test)
names_are_validated :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("names")
	defer os.remove_all(f.root)
	for _ in 0 ..< 2 {
		set_run(f, fmt.aprintf("%d", len(list_entries(recent_dir(f.store)))))
		backup_to_recent(f.store, f.live, {})
	}
	rec := list_entries(recent_dir(f.store))
	testing.expect_value(t, len(rec), 2)
	testing.expect(t, save_from_recent(f.store, rec[0], "../x") != nil)
	testing.expect_value(t, save_from_recent(f.store, rec[0], "dup"), nil)
	testing.expect(t, save_from_recent(f.store, rec[1], "dup") != nil)
}

@(test)
unflz_and_session_id :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	// header (packed 6, raw 6), literal run "abc", match of 3 at distance 3
	data := []u8{6, 0, 0, 0, 6, 0, 0, 0, 0x02, 'a', 'b', 'c', 0x20, 0x02}
	out, ok := unflz(data)
	testing.expect(t, ok)
	testing.expect_value(t, string(out), "abcabc")
	_, ok = unflz(data[:10])
	testing.expect(t, !ok)
	testing.expect_value(t, session_id(`x="??STA/sessions/20261205-214455"`), "20261205-214455")
	testing.expect_value(t, session_id("sessions/123"), "")
	testing.expect_value(t, pretty_run_id("20261205-214455"), "2026-12-05 21:44:55")
}

@(test)
reset_set_pieces_deletes_scene_files :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("reset")
	defer os.remove_all(f.root)
	w := join(f.live.save00, "world")
	for n in PIXEL_SCENES {put(join(w, n), "x")}
	testing.expect_value(t, reset_set_pieces(f.live.save00), nil)
	for n in PIXEL_SCENES {testing.expect(t, !os.exists(join(w, n)))}
	testing.expect(t, os.exists(join(w, "chunk_0")))
	testing.expect_value(t, reset_set_pieces(f.live.save00), nil) // already gone
}

@(test)
old_recent_limit_ignored :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	tmp, _ := os.temp_directory(context.allocator) // not a shared relative parent: parallel tests raced creating it
	dir := join(tmp, fmt.aprintf("nmv-test-settings-%d", os.get_pid()))
	defer os.remove_all(dir)
	path := join(dir, "settings.json")
	put(path, `{"autosave": false, "recent_limit": 5, "ui_scale": 2}`)
	s := DEFAULT_SETTINGS
	testing.expect(t, load_json(path, &s))
	testing.expect_value(t, s.ui_scale, 2)
}

@(test)
auto_scale_resolves_from_detected :: proc(t: ^testing.T) {
	testing.expect_value(t, resolve_scale(0, 2), 2)
	testing.expect_value(t, resolve_scale(0, 1.25), 1.25)
	testing.expect_value(t, resolve_scale(1.5, 2), 1.5)
	testing.expect_value(t, resolve_scale(0, 9), 4)
	testing.expect_value(t, scale_factor(resolve_scale(0, 2)), 4)
	testing.expect_value(t, scale_factor(resolve_scale(0, 1)), 2)
	testing.expect_value(t, DEFAULT_SETTINGS.ui_scale, 0)
}

@(test)
missing_ui_scale_is_auto :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	tmp, _ := os.temp_directory(context.allocator)
	dir := join(tmp, fmt.aprintf("nmv-test-settings2-%d", os.get_pid()))
	defer os.remove_all(dir)
	path := join(dir, "settings.json")
	put(path, `{"autosave": false}`)
	s := DEFAULT_SETTINGS
	testing.expect(t, load_json(path, &s))
	testing.expect_value(t, s.ui_scale, 0)
}

@(test)
found_on_start_copies_only_new_clean_runs :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("found")
	defer os.remove_all(f.root)
	rdir := recent_dir(f.store)
	msg, err := found_on_start(f.store, f.live)
	testing.expect_value(t, err, nil)
	testing.expectf(t, strings.contains(msg, "copied"), "msg: %s", msg)
	rec := list_entries(rdir)
	testing.expect_value(t, len(rec), 1)
	testing.expect_value(t, rec[0].meta.note, "")
	found_on_start(f.store, f.live) // already in Recent
	testing.expect_value(t, len(list_entries(rdir)), 1)
	// an older Recent entry (not the newest) or a Save also counts as stored
	set_run(f, "B")
	found_on_start(f.store, f.live)
	set_run(f, "A")
	put(join(f.live.save00, "player.xml"), "player A")
	found_on_start(f.store, f.live)
	testing.expect_value(t, len(list_entries(rdir)), 2)
	// mid-run: not copied
	set_run(f, "C")
	put(join(f.live.save00, "world", AUTOSAVE_MARKER), "m")
	found_on_start(f.store, f.live)
	testing.expect_value(t, len(list_entries(rdir)), 2)
	os.remove(join(f.live.save00, "world", AUTOSAVE_MARKER))
	os.remove(join(f.live.save00, "player.xml")) // no run
	found_on_start(f.store, f.live)
	testing.expect_value(t, len(list_entries(rdir)), 2)
}

@(test)
entry_stores_run :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("runid")
	defer os.remove_all(f.root)
	set_session(f, "20261206-182511")
	_, err := backup_to_recent(f.store, f.live, {})
	testing.expect_value(t, err, nil)
	rec := list_entries(recent_dir(f.store))
	testing.expect_value(t, len(rec), 1)
	testing.expect_value(t, rec[0].meta.run, "20261206-182511")
	re, rok := read_entry(rec[0].path) // round-trips through meta.json
	testing.expect(t, rok)
	testing.expect_value(t, re.meta.run, "20261206-182511")
	// No session in world_state.xml: "unknown" (the UI hides it).
	put(join(f.live.save00, "world_state.xml"), "<Entity />")
	put(join(f.live.save00, "player.xml"), "player other")
	_, err = backup_to_recent(f.store, f.live, {})
	testing.expect_value(t, err, nil)
	rec = list_entries(recent_dir(f.store))
	testing.expect_value(t, rec[0].meta.run, "unknown")
}

@(test)
swap_recovers_missing_target :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("swaprec")
	defer os.remove_all(f.root)
	target := join(f.root, "x", "target")
	// crash between the two renames: target gone, only `.mv-old` (and a finished `.mv-new`)
	put(join(sibling(target, "mv-old"), "f"), "old")
	put(join(sibling(target, "mv-new"), "f"), "new")
	testing.expect_value(t, recover_swap(target), nil)
	testing.expect_value(t, read(join(target, "f")), "old")
	// a swap that fails before moving anything must not delete the only copy
	os.remove_all(target)
	os.rename(join(f.root, "x", "nope"), join(f.root, "x", "nope2"))
	put(join(sibling(target, "mv-old"), "f"), "old")
	err := swap_in(target, join(f.root, "x", "missing-new"))
	testing.expect(t, err != nil)
	testing.expect_value(t, read(join(target, "f")), "old")
	// a normal swap replaces and drops the old one
	testing.expect_value(t, swap_in(target, sibling(target, "mv-new")), nil)
	testing.expect_value(t, read(join(target, "f")), "new")
	testing.expect(t, !os.exists(sibling(target, "mv-old")))
}

@(test)
startup_recovers_then_cleans :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("startrec")
	defer os.remove_all(f.root)
	_, e := save_named(f.store, f.live, "a", false)
	testing.expect_value(t, e, nil)
	save_named(f.store, f.live, "b", false)
	// save00 lost to a crash; "a" has a stale old copy and an unfinished new one
	os.rename(f.live.save00, sibling(f.live.save00, "mv-old"))
	os.rename(join(named_dir(f.store), "a"), join(named_dir(f.store), "a.mv-old"))
	put(join(named_dir(f.store), "a.mv-new", "junk"), "x")
	copy_all(join(named_dir(f.store), "b"), join(named_dir(f.store), "b.mv-old"))
	put(join(f.live.ew_state, "..", "save_state.mv-new", "junk"), "x")
	n := startup_recover(f.store, f.live)
	testing.expect(t, n >= 4)
	testing.expect_value(t, read(join(f.live.save00, "player.xml")), "player A")
	testing.expect(t, os.exists(join(named_dir(f.store), "a", META)))
	testing.expect(t, !os.exists(join(named_dir(f.store), "a.mv-old")))
	testing.expect(t, !os.exists(join(named_dir(f.store), "a.mv-new")))
	testing.expect(t, !os.exists(join(named_dir(f.store), "b.mv-old")))
	testing.expect(t, os.exists(join(named_dir(f.store), "b", META)))
	testing.expect(t, !os.exists(sibling(f.live.ew_state, "mv-new")))
	testing.expect(t, !os.exists(sibling(f.live.save00, "mv-old")))
}

@(test)
backup_when_only_progress_or_state_remains :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("bkprog")
	defer os.remove_all(f.root)
	// death: no player.xml, no run, but progress and a proxy state are left
	os.remove(join(f.live.save00, "player.xml"))
	os.remove_all(join(f.live.save00, "world"))
	os.remove(join(f.live.save00, "mod_config.xml"))
	testing.expect(t, !has_run(f.live))
	_, err := backup_to_recent(f.store, f.live, {}, state = true)
	testing.expect_value(t, err, nil)
	rec := list_entries(recent_dir(f.store))
	testing.expect_value(t, len(rec), 1)
	testing.expect(t, os.exists(join(entry_data(rec[0]), PERSISTENT, "flags", "f1")))
	testing.expect(t, has_state(rec[0]))
	// only save_state/ left
	os.remove_all(join(f.live.save00, PERSISTENT))
	put(join(f.live.ew_state, "state.bin"), "ew B")
	_, err = backup_to_recent(f.store, f.live, {}, state = true)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(list_entries(recent_dir(f.store))), 2)
	// nothing at all: no backup
	os.remove_all(f.live.ew_state)
	msg, _ := backup_to_recent(f.store, f.live, {}, state = true)
	testing.expect_value(t, msg, "Live state empty, no backup needed")
}

when ODIN_OS == .Linux {
	@(test)
	restore_puts_back_state_when_run_swap_fails :: proc(t: ^testing.T) {
		arena := new_arena()
		defer drop_arena(arena)
		context.allocator = virtual.arena_allocator(arena)
		f := fx("restfail")
		blocker := join(sibling(f.live.save00, "mv-old"), "sub")
		defer {
			os.chmod(blocker, os.Permissions_Default_Directory)
			os.remove_all(f.root)
		}
		save_named(f.store, f.live, "a", false)
		data := join(named_dir(f.store), "a", DATA)
		put(join(data, SAVE_STATE, "state.bin"), "ew from a")
		set_run(f, "B")
		// the run swap can't move save00 aside: a stale, undeletable save00.mv-old is in the way
		put(join(blocker, "f"), "x")
		os.chmod(blocker, os.perm_number(0o555))
		err := restore(f.live, data)
		testing.expect(t, err != nil)
		testing.expect_value(t, read(join(f.live.ew_state, "state.bin")), "ew A")
		testing.expect_value(t, read(join(f.live.save00, "player.xml")), "player B")
	}
}

@(test)
entries_order_by_unix_time_not_local_string :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("order")
	defer os.remove_all(f.root)
	dir := recent_dir(f.store)
	// DST fall-back: the later entry has the earlier local string
	save_json(join(dir, "a", META), Meta{created = "2026-11-01 01:50:00", created_unix = 1000})
	save_json(join(dir, "b", META), Meta{created = "2026-11-01 01:10:00", created_unix = 2000})
	// an old meta without created_unix falls back to the string (local_offset 0 in tests)
	save_json(join(dir, "c", META), Meta{created = "1970-01-01 00:00:10"})
	es := list_entries(dir)
	testing.expect_value(t, len(es), 3)
	testing.expect_value(t, es[0].name, "b")
	testing.expect_value(t, es[1].name, "a")
	testing.expect_value(t, es[2].name, "c")
	testing.expect_value(t, entry_time(es[2].meta), 10)
	// capture stores it
	m, _ := save_named(f.store, f.live, "n", false)
	testing.expect(t, m.created_unix > 1_700_000_000)
}

@(test)
verified_backup_matches_its_hash :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("verified")
	defer os.remove_all(f.root)
	_, err := backup_to_recent(f.store, f.live, {}, label = "Save & Quit", check = true)
	testing.expect_value(t, err, nil)
	rec := list_entries(recent_dir(f.store))
	testing.expect_value(t, len(rec), 1)
	h, _ := live_hash(f.live, false)
	testing.expect_value(t, rec[0].meta.hash, h)
	dh, _, _ := data_hashes(entry_data(rec[0]))
	testing.expect_value(t, dh, h)
	msg, _ := backup_to_recent(f.store, f.live, {}, check = true)
	testing.expect_value(t, msg, "Live state already in Recent")
	// the start check dedupes against the same copy
	msg, _ = found_on_start(f.store, f.live)
	testing.expect(t, strings_has(msg, "already stored"))
	os.remove_all(recent_dir(f.store))
	msg, err = found_on_start(f.store, f.live)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(list_entries(recent_dir(f.store))), 1)
}

strings_has :: proc(s, sub: string) -> bool {return strings.contains(s, sub)}
