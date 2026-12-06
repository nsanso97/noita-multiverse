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

@(test)
run_roundtrip_keeps_unlocks_and_stats :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("run")
	defer os.remove_all(f.root)
	meta, err := save_named(f.store, f.live, .Run, "a", false)
	testing.expect_value(t, err, nil)
	h, _ := live_hash(f.live, .Run)
	testing.expect_value(t, meta.hash, h)
	data := join(named_dir(f.store, .Run), "a", DATA)
	testing.expect(t, os.exists(join(data, "mod_config.xml")))
	testing.expect(t, !os.exists(join(data, PERSISTENT)))
	testing.expect(t, !os.exists(join(data, STATS)))

	set_run(f, "B")
	put(join(f.live.save00, "persistent", "flags", "f1"), "unlock B")
	put(join(f.live.save00, "stats", "s"), "stats B")
	e := list_entries(named_dir(f.store, .Run))[0]
	testing.expect_value(t, restore(f.live, .Run, entry_data(e)), nil)

	s := f.live.save00
	testing.expect_value(t, read(join(s, "player.xml")), "player A")
	testing.expect_value(t, read(join(s, "mod_config.xml")), "mods A")
	testing.expect_value(t, read(join(s, "world", "chunk_0")), "world A")
	testing.expect_value(t, read(join(s, "persistent", "flags", "f1")), "unlock B")
	testing.expect_value(t, read(join(s, "stats", "s")), "stats B")
	testing.expect(t, !os.exists(sibling(s, "mv-new")))
	testing.expect(t, !os.exists(sibling(s, "mv-old")))
}

@(test)
unlocks_roundtrip_keeps_run :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("unl")
	defer os.remove_all(f.root)
	_, err := save_named(f.store, f.live, .Unlocks, "u", false)
	testing.expect_value(t, err, nil)
	testing.expect(t, os.exists(join(named_dir(f.store, .Unlocks), "u", DATA, "flags", "f1")))
	set_run(f, "B")
	put(join(f.live.save00, "persistent", "flags", "f1"), "unlock B")
	put(join(f.live.save00, "persistent", "flags", "f2"), "extra")
	e := list_entries(named_dir(f.store, .Unlocks))[0]
	testing.expect_value(t, restore(f.live, .Unlocks, entry_data(e)), nil)
	s := f.live.save00
	testing.expect_value(t, read(join(s, "persistent", "flags", "f1")), "unlock A")
	testing.expect(t, !os.exists(join(s, "persistent", "flags", "f2")))
	testing.expect_value(t, read(join(s, "player.xml")), "player B")
}

@(test)
ew_roundtrip_restores_state_and_run :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ew")
	defer os.remove_all(f.root)
	_, err := save_named(f.store, f.live, .Ew, "e", false)
	testing.expect_value(t, err, nil)
	data := join(named_dir(f.store, .Ew), "e", DATA)
	testing.expect(t, os.exists(join(data, "run", "player.xml")))
	testing.expect(t, os.exists(join(data, "save_state", "state.bin")))
	set_run(f, "B")
	put(join(f.live.ew_state, "state.bin"), "ew B")
	e := list_entries(named_dir(f.store, .Ew))[0]
	testing.expect_value(t, restore(f.live, .Ew, entry_data(e)), nil)
	testing.expect_value(t, read(join(f.live.ew_state, "state.bin")), "ew A")
	testing.expect_value(t, read(join(f.live.save00, "player.xml")), "player A")
	testing.expect_value(t, read(join(f.live.save00, "persistent", "flags", "f1")), "unlock A")
}

@(test)
recent_skips_known_and_trims :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("rec")
	defer os.remove_all(f.root)
	save_named(f.store, f.live, .Run, "a", false)
	msg, err := backup_to_recent(f.store, f.live, .Run, {}, 2)
	testing.expect_value(t, err, nil)
	testing.expectf(t, strings.contains(msg, "unchanged"), "msg: %s", msg)
	testing.expect_value(t, len(list_entries(recent_dir(f.store, .Run))), 0)

	h, _ := live_hash(f.live, .Run)
	loaded := Loaded{"a", h}
	for i in 0 ..< 3 {
		set_run(f, fmt.aprintf("R%d", i))
		_, err = backup_to_recent(f.store, f.live, .Run, loaded, 2)
		testing.expect_value(t, err, nil)
	}
	rec := list_entries(recent_dir(f.store, .Run))
	testing.expect_value(t, len(rec), 2)
	testing.expect_value(t, rec[0].meta.note, "loaded from a, then played")
	testing.expect_value(t, read(join(entry_data(rec[0]), "player.xml")), "player R2")

	os.remove(join(f.live.save00, "player.xml"))
	msg, _ = backup_to_recent(f.store, f.live, .Run, {}, 2)
	testing.expectf(t, strings.contains(msg, "empty"), "msg: %s", msg)
}

set_session :: proc(f: Fx, id: string) {
	put(join(f.live.save00, "world_state.xml"), fmt.aprintf(`<Entity session_stat_file="??STA/sessions/%s" />`, id))
}

@(test)
autosaves_grouped_by_run_and_pruned :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("auto")
	defer os.remove_all(f.root)
	set_session(f, "20260101-000000")
	for i in 0 ..< AUTOSAVES_PER_RUN + 2 {
		set_run(f, fmt.aprintf("%d", i))
		_, err := write_autosave(f.store, f.live, .Run, true, "")
		testing.expect_value(t, err, nil)
	}
	msg, _ := write_autosave(f.store, f.live, .Run, true, "")
	testing.expectf(t, strings.contains(msg, "unchanged"), "msg: %s", msg)
	groups := list_autosaves(f.store)
	testing.expect_value(t, len(groups), 1)
	testing.expect_value(t, groups[0].run, "20260101-000000")
	testing.expect_value(t, len(groups[0].entries), AUTOSAVES_PER_RUN)
	testing.expect_value(t, groups[0].entries[0].meta.run, "20260101-000000")

	for i in 1 ..= AUTOSAVE_RUNS {
		set_session(f, fmt.aprintf("20260102-0000%02d", i))
		write_autosave(f.store, f.live, .Run, true, "")
	}
	testing.expect_value(t, len(list_autosaves(f.store)), AUTOSAVE_RUNS)

	os.remove(join(f.live.save00, "player.xml"))
	msg, _ = write_autosave(f.store, f.live, .Run, true, "")
	testing.expectf(t, strings.contains(msg, "no run"), "msg: %s", msg)
}

@(test)
mid_run_save_reuses_matching_autosave :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("midrun")
	defer os.remove_all(f.root)
	set_session(f, "20260101-000000")
	w := join(f.live.save00, "world")
	put(join(w, AUTOSAVE_MARKER), "marker")
	put(join(w, AUTOSAVE_PLAYER), "P1")
	write_autosave(f.store, f.live, .Run, true, "")

	put(join(w, "chunk_0"), "world newer") // chunks stream on after Noita's autosave
	meta, err := save_named(f.store, f.live, .Run, "m1", true)
	testing.expect_value(t, err, nil)
	testing.expect(t, strings.has_prefix(meta.note, "from autosave"))
	testing.expect(t, meta.mid_run)
	testing.expect_value(t, read(join(named_dir(f.store, .Run), "m1", DATA, "world", "chunk_0")), "world A")

	put(join(w, AUTOSAVE_PLAYER), "P2") // Noita autosaved again; no copy of it yet
	meta, err = save_named(f.store, f.live, .Run, "m2", true)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, meta.note, "")
	testing.expect_value(t, read(join(named_dir(f.store, .Run), "m2", DATA, "world", "chunk_0")), "world newer")

	os.remove(join(w, AUTOSAVE_MARKER)) // clean Save & Quit: live save is current
	meta, _ = save_named(f.store, f.live, .Run, "q", true)
	testing.expect(t, !meta.mid_run)
}

@(test)
names_are_validated :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("names")
	defer os.remove_all(f.root)
	_, err := save_named(f.store, f.live, .Run, "../x", false)
	testing.expect(t, err != nil)
	_, err = save_named(f.store, f.live, .Run, "dup", false)
	testing.expect_value(t, err, nil)
	_, err = save_named(f.store, f.live, .Run, "dup", false)
	testing.expect(t, err != nil)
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
pinned_entries_survive_pruning :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("pin")
	defer os.remove_all(f.root)
	set_session(f, "20260101-000000")
	for i in 0 ..< 3 {
		put(join(f.live.save00, "player.xml"), fmt.aprintf("p%d", i))
		write_autosave(f.store, f.live, .Run, false, "")
	}
	group := join(autosave_dir(f.store), "20260101-000000")
	es := list_entries(group)
	testing.expect_value(t, len(es), 3)
	testing.expect_value(t, set_pinned(es[2].path, true), nil)
	prune_unpinned(list_entries(group)[:], 1)
	left := list_entries(group)
	testing.expect_value(t, len(left), 2)
	testing.expect(t, left[1].meta.pinned)
	testing.expect_value(t, set_pinned(left[1].path, false), nil)
	prune_unpinned(list_entries(group)[:], 1)
	testing.expect_value(t, len(list_entries(group)), 1)
}

@(test)
old_recent_limit_ignored :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	dir := fmt.aprintf(".tmp/test-settings-%d", os.get_pid())
	defer os.remove_all(dir)
	path := join(dir, "settings.json")
	put(path, `{"autosave": false, "recent_limit": 5, "ui_scale": 2}`)
	s := DEFAULT_SETTINGS
	testing.expect(t, load_json(path, &s))
	testing.expect_value(t, s.autosave, false)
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
	dir := fmt.aprintf(".tmp/test-settings2-%d", os.get_pid())
	defer os.remove_all(dir)
	path := join(dir, "settings.json")
	put(path, `{"autosave": false}`)
	s := DEFAULT_SETTINGS
	testing.expect(t, load_json(path, &s))
	testing.expect_value(t, s.ui_scale, 0)
}
