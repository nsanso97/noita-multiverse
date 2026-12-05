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

@(test)
autosave_single_slot_and_names :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("auto")
	defer os.remove_all(f.root)
	write_autosave(f.store, f.live, .Run, true)
	set_run(f, "B")
	_, err := write_autosave(f.store, f.live, .Run, true)
	testing.expect_value(t, err, nil)
	a, ok := read_entry(autosave_dir(f.store))
	testing.expect(t, ok)
	testing.expect_value(t, read(join(entry_data(a), "player.xml")), "player B")
	entries, _ := os.read_all_directory_by_path(f.store, context.allocator)
	testing.expect_value(t, len(entries), 1)

	_, err = save_named(f.store, f.live, .Run, "../x", false)
	testing.expect(t, err != nil)
	_, err = save_named(f.store, f.live, .Run, "dup", false)
	testing.expect_value(t, err, nil)
	_, err = save_named(f.store, f.live, .Run, "dup", false)
	testing.expect(t, err != nil)
}
