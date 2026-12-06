package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:testing"

// Noita seed 3802027940; B differs in a byte that survives the double conversion.
RUN_INFO_A := [14]u8{0x09, 0, 0, 0, 0x90, 0x00, 0x87, 0x47, 0xaf, 0x3c, 0xc5, 0x85, 0x2b, 0x2e}
RUN_INFO_B := [14]u8{0x09, 0, 0, 0, 0x90, 0x00, 0x87, 0x47, 0xae, 0x3c, 0xc5, 0x85, 0x2b, 0x2e}
EW_SEED_A :: u64(3326899831916414855)
NOITA_SEED_A :: u32(3802027940)

// A fake proxy save_state/ holding `info` and a world file.
put_state :: proc(dir: string, info: []u8, tag := "w") {
	os.remove_all(dir)
	put(join(dir, RUN_INFO), string(info))
	put(join(dir, "world_chunks.bit"), tag)
}

// What Noita leaves after Save & Quit: the session in world_state.xml and its stats file.
set_stats :: proc(f: Fx, id: string, seed: u32) {
	set_session(f, id)
	put(join(f.live.save00, "stats", "sessions", fmt.aprintf("%s_stats.xml", id)), fmt.aprintf(`<Stats><stats world_seed="%d" /></Stats>`, seed))
}

// Simulate a Save & Quit of a new run in session `id` with world seed `seed`.
quit_save :: proc(f: Fx, tag, id: string, seed: u32, ew: bool) -> Entry {
	set_run(f, tag)
	set_stats(f, id, seed)
	_, err := backup_to_recent(f.store, f.live, {}, label = "Save & Quit", ew = ew)
	assert(err == nil)
	return list_entries(recent_dir(f.store))[0]
}

entry_named :: proc(root, name: string) -> Entry {
	for e in list_entries(recent_dir(root)) {if e.name == name {return e}}
	for e in list_entries(named_dir(root)) {if e.name == name {return e}}
	return {}
}

fresh_entry :: proc(f: Fx, e: Entry) -> Entry {return entry_named(f.store, e.name)}

@(test)
meta_records_ew_and_seed :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewmeta")
	defer os.remove_all(f.root)
	e := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, true)
	testing.expect(t, e.meta.ew)
	testing.expect(t, e.meta.has_seed)
	testing.expect_value(t, e.meta.seed, NOITA_SEED_A)
	testing.expect(t, !has_state(e))
	e = quit_save(f, "C", "20261206-100001", 0, false) // no stats file seed
	testing.expect(t, !e.meta.ew)
	testing.expect(t, !e.meta.has_seed)
}

@(test)
proxy_write_after_quit_attaches :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewa")
	defer os.remove_all(f.root)
	e := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, true)
	put_state(f.live.ew_state, RUN_INFO_A[:])
	testing.expect_value(t, stage_pending(f.store, f.live.ew_state), nil)
	p, ok := read_pending(f.store)
	testing.expect(t, ok && p.has_seed)
	testing.expect_value(t, p.ew_seed, EW_SEED_A)
	msg, err := attach_pending(f.store)
	testing.expect_value(t, err, nil)
	testing.expectf(t, msg != "", "msg: %s", msg)
	n := fresh_entry(f, e)
	testing.expect(t, has_state(n))
	testing.expect_value(t, n.meta.ew_seed, EW_SEED_A)
	testing.expect(t, n.meta.hash != e.meta.hash) // hash covers save_state/
	testing.expect_value(t, n.meta.run_hash, e.meta.run_hash)
	testing.expect_value(t, read(join(entry_data(n), SAVE_STATE, "world_chunks.bit")), "w")
	h, _, _ := data_hashes(entry_data(n))
	testing.expect_value(t, h, n.meta.hash)
	testing.expect(t, !os.exists(pending_dir(f.store)))
	testing.expect(t, os.exists(join(f.live.ew_state, RUN_INFO))) // live state untouched
	// a repeat of the same Save & Quit is not a new entry
	_, err = backup_to_recent(f.store, f.live, {}, label = "Save & Quit", ew = true)
	testing.expect_value(t, len(list_entries(recent_dir(f.store))), 1)
}

@(test)
quit_after_proxy_write_attaches :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewb")
	defer os.remove_all(f.root)
	put_state(f.live.ew_state, RUN_INFO_A[:])
	testing.expect_value(t, stage_pending(f.store, f.live.ew_state), nil)
	m0, _ := attach_pending(f.store)
	testing.expect_value(t, m0, "") // nothing to attach to yet
	testing.expect(t, os.exists(pending_dir(f.store)))
	e := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, true)
	msg, err := attach_pending(f.store)
	testing.expect_value(t, err, nil)
	testing.expect(t, msg != "")
	testing.expect(t, has_state(fresh_entry(f, e)))
	testing.expect(t, !os.exists(pending_dir(f.store)))
}

@(test)
same_seed_newest_entry_wins :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewc")
	defer os.remove_all(f.root)
	old := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, true)
	newer := quit_save(f, "C", "20261206-100000", NOITA_SEED_A, true)
	testing.expect(t, newer.name > old.name)
	put_state(f.live.ew_state, RUN_INFO_A[:])
	stage_pending(f.store, f.live.ew_state)
	attach_pending(f.store)
	testing.expect(t, has_state(fresh_entry(f, newer)))
	testing.expect(t, !has_state(fresh_entry(f, old)))
	// a later write goes to the newest again and replaces its state
	put_state(f.live.ew_state, RUN_INFO_A[:], "w2")
	stage_pending(f.store, f.live.ew_state)
	attach_pending(f.store)
	testing.expect_value(t, read(join(entry_data(fresh_entry(f, newer)), SAVE_STATE, "world_chunks.bit")), "w2")
	testing.expect(t, !has_state(fresh_entry(f, old)))
}

@(test)
unmatched_state_stays_until_replaced :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewd")
	defer os.remove_all(f.root)
	e := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, true)
	put_state(f.live.ew_state, RUN_INFO_B[:], "after reset")
	stage_pending(f.store, f.live.ew_state)
	msg, _ := attach_pending(f.store)
	testing.expect_value(t, msg, "")
	testing.expect(t, !has_state(fresh_entry(f, e)))
	p, ok := read_pending(f.store)
	testing.expect(t, ok)
	testing.expect(t, ew_noita_seed(p.ew_seed) != NOITA_SEED_A)
	// a newer write replaces the staged one and matches
	put_state(f.live.ew_state, RUN_INFO_A[:], "again")
	stage_pending(f.store, f.live.ew_state)
	testing.expect_value(t, read(join(pending_dir(f.store), SAVE_STATE, "world_chunks.bit")), "again")
	attach_pending(f.store)
	testing.expect(t, has_state(fresh_entry(f, e)))
}

@(test)
non_ew_entry_is_never_chosen :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewe")
	defer os.remove_all(f.root)
	plain := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, false)
	testing.expect(t, plain.meta.has_seed)
	put_state(f.live.ew_state, RUN_INFO_A[:])
	stage_pending(f.store, f.live.ew_state)
	msg, _ := attach_pending(f.store)
	testing.expect_value(t, msg, "")
	testing.expect(t, !has_state(fresh_entry(f, plain)))
	// an older EW entry still gets it past a newer non-EW one
	set_run(f, "A0")
	ew_old := quit_save(f, "C", "20261206-100001", NOITA_SEED_A, true)
	quit_save(f, "D", "20261206-100002", NOITA_SEED_A, false)
	attach_pending(f.store)
	testing.expect(t, has_state(fresh_entry(f, ew_old)))
}

@(test)
state_without_seed_is_not_attached :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewf")
	defer os.remove_all(f.root)
	e := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, true)
	put(join(f.live.ew_state, RUN_INFO), "junk")
	testing.expect_value(t, stage_pending(f.store, f.live.ew_state), nil)
	p, ok := read_pending(f.store)
	testing.expect(t, ok && !p.has_seed)
	msg, _ := attach_pending(f.store)
	testing.expect_value(t, msg, "")
	testing.expect(t, !has_state(fresh_entry(f, e)))
	os.remove(join(f.live.ew_state, RUN_INFO))
	testing.expect(t, stage_pending(f.store, f.live.ew_state) != nil)
}

@(test)
load_swaps_state_in_or_clears_it :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewg")
	defer os.remove_all(f.root)
	e := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, true)
	put_state(f.live.ew_state, RUN_INFO_A[:], "mine")
	stage_pending(f.store, f.live.ew_state)
	attach_pending(f.store)
	e = fresh_entry(f, e)
	plain := quit_save(f, "C", "20261206-100001", 0, false)

	// live state differs; load the entry with save_state
	set_run(f, "Z")
	put_state(f.live.ew_state, RUN_INFO_B[:], "live")
	_, err := backup_to_recent(f.store, f.live, {}, state = true)
	testing.expect_value(t, err, nil)
	back := list_entries(recent_dir(f.store))[0]
	testing.expect(t, back.meta.ew)
	testing.expect_value(t, read(join(entry_data(back), SAVE_STATE, "world_chunks.bit")), "live")
	testing.expect_value(t, restore(f.live, entry_data(e)), nil)
	testing.expect_value(t, read(join(f.live.save00, "player.xml")), "player B")
	testing.expect_value(t, read(join(f.live.ew_state, "world_chunks.bit")), "mine")
	testing.expect(t, !os.exists(join(f.live.save00, SAVE_STATE)))
	testing.expect_value(t, read(join(f.live.save00, "persistent", "flags", "f1")), "unlock A") // progress stays

	// load an entry without it: the live save_state is backed up, then cleared
	_, err = backup_to_recent(f.store, f.live, {}, state = true)
	testing.expect_value(t, err, nil)
	back = list_entries(recent_dir(f.store))[0]
	testing.expect_value(t, read(join(entry_data(back), SAVE_STATE, "world_chunks.bit")), "mine")
	testing.expect_value(t, restore(f.live, entry_data(plain)), nil)
	testing.expect(t, os.exists(f.live.ew_state))
	testing.expect_value(t, len(children(f.live.ew_state, "")), 0)
	testing.expect_value(t, read(join(f.live.save00, "player.xml")), "player C")
	// nothing left in the live save_state: a backup has none
	set_run(f, "Y")
	backup_to_recent(f.store, f.live, {}, state = true)
	testing.expect(t, !has_state(list_entries(recent_dir(f.store))[0]))
}

@(test)
old_meta_loads_with_defaults :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewh")
	defer os.remove_all(f.root)
	d := join(recent_dir(f.store), "20260101-000000")
	put(join(d, META), `{"kind": 1, "created": "2026-01-01 00:00:00", "hash": "abc", "note": "n", "run": "r", "mid_run": false}`)
	put(join(d, DATA, "player.xml"), "p")
	es := list_entries(recent_dir(f.store))
	testing.expect_value(t, len(es), 1)
	testing.expect_value(t, es[0].meta.hash, "abc")
	testing.expect(t, !es[0].meta.ew && !es[0].meta.has_seed)
	testing.expect_value(t, es[0].meta.seed, 0)
	testing.expect_value(t, entry_key(es[0].meta, false), "abc") // no run_hash: falls back
}

@(test)
meta_roundtrips_u64_seed :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewi")
	defer os.remove_all(f.root)
	p := join(f.root, "m.json")
	testing.expect_value(t, save_json(p, Meta{ew = true, seed = max(u32), has_seed = true, ew_seed = max(u64)}), nil)
	m: Meta
	testing.expect(t, load_json(p, &m))
	testing.expect_value(t, m.ew_seed, max(u64))
	testing.expect_value(t, m.seed, max(u32))
}

@(test)
load_block_reasons :: proc(t: ^testing.T) {
	testing.expect_value(t, load_block_reason({}), "")
	testing.expect_value(t, load_block_reason({noita = true}), "Close Noita to load")
	testing.expect_value(t, load_block_reason({proxy = true}), "Close the proxy to load")
	testing.expect_value(t, load_block_reason({noita = true, proxy = true}), "Close Noita and the proxy to load")
}

@(test)
session_flag_persists :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewj")
	defer os.remove_all(f.root)
	testing.expect(t, !load_session(f.store))
	testing.expect_value(t, save_session(f.store, true), nil)
	testing.expect(t, load_session(f.store))
	testing.expect_value(t, save_session(f.store, false), nil)
	testing.expect(t, !load_session(f.store))
}

@(test)
start_stages_only_unknown_state :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewl")
	defer os.remove_all(f.root)
	e := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, true)
	testing.expect_value(t, len(children(f.live.ew_state, "")), 1) // fx's state.bin, no run_info
	st, err := stage_unknown(f.store, f.live.ew_state)
	testing.expect(t, !st && err == nil)
	// unknown: staged, then attached to the matching entry
	put_state(f.live.ew_state, RUN_INFO_A[:])
	st, err = stage_unknown(f.store, f.live.ew_state)
	testing.expect(t, st && err == nil)
	attach_pending(f.store)
	testing.expect(t, has_state(fresh_entry(f, e)))
	testing.expect(t, fresh_entry(f, e).meta.state_hash != "")
	// already attached: not staged again
	st, _ = stage_unknown(f.store, f.live.ew_state)
	testing.expect(t, !st)
	testing.expect(t, !os.exists(pending_dir(f.store)))
	// equal to the pending one: not staged again
	put_state(f.live.ew_state, RUN_INFO_B[:], "other")
	st, _ = stage_unknown(f.store, f.live.ew_state)
	testing.expect(t, st)
	attach_pending(f.store) // matches nothing, stays
	st, _ = stage_unknown(f.store, f.live.ew_state)
	testing.expect(t, !st)
}

@(test)
start_with_pending_already_staged_attaches :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewstart")
	defer os.remove_all(f.root)
	put_state(f.live.ew_state, RUN_INFO_A[:])
	testing.expect_value(t, stage_pending(f.store, f.live.ew_state), nil)
	e := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, true)
	// start check: the live state is already staged, so nothing new is staged, but it still attaches
	j := Job{action = {type = .Stage, found = true}, root = f.store, live = Live{"", f.live.ew_state}}
	testing.expect_value(t, job_stage(&j), nil)
	testing.expect(t, strings_has(j.result, "no new save_state"))
	testing.expect(t, strings_has(j.result, "Attached"))
	testing.expect(t, has_state(fresh_entry(f, e)))
	testing.expect(t, !os.exists(pending_dir(f.store)))
	// the Save & Quit start copy attaches too
	f2 := fx("ewstart2")
	defer os.remove_all(f2.root)
	put_state(f2.live.ew_state, RUN_INFO_A[:])
	set_stats(f2, "20261206-100000", NOITA_SEED_A)
	stage_pending(f2.store, f2.live.ew_state)
	// pending exists before any entry: found copy creates the entry, then attaches
	jq := Job{action = {type = .Quit_Save, found = true}, root = f2.store, live = f2.live, ew = true}
	testing.expect_value(t, job_quit_save(&jq), nil)
	es := list_entries(recent_dir(f2.store))
	testing.expect_value(t, len(es), 1)
	testing.expect(t, has_state(es[0]))
}

@(test)
attached_pending_is_not_attached_twice :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewtwice")
	defer os.remove_all(f.root)
	e := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, true)
	put_state(f.live.ew_state, RUN_INFO_A[:])
	stage_pending(f.store, f.live.ew_state)
	attach_pending(f.store)
	n := fresh_entry(f, e)
	testing.expect_value(t, n.meta.state_hash, hash_items(children(join(entry_data(n), SAVE_STATE), "")[:]) or_else "")
	// the staged copy came back (e.g. its removal failed earlier): the entry already holds it
	stage_pending(f.store, f.live.ew_state)
	put(join(entry_data(n), SAVE_STATE, "world_chunks.bit"), "edited after attach")
	msg, err := attach_pending(f.store)
	testing.expect_value(t, err, nil)
	testing.expect(t, strings_has(msg, "already attached"))
	testing.expect_value(t, read(join(entry_data(n), SAVE_STATE, "world_chunks.bit")), "edited after attach")
	testing.expect(t, !os.exists(pending_dir(f.store)))
}

@(test)
attach_writes_meta_matching_staged_copy :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	f := fx("ewmeta2")
	defer os.remove_all(f.root)
	e := quit_save(f, "B", "20261206-100000", NOITA_SEED_A, true)
	put_state(f.live.ew_state, RUN_INFO_A[:])
	stage_pending(f.store, f.live.ew_state)
	p, _ := read_pending(f.store)
	testing.expect_value(t, attach_state(f.store, e), nil)
	n := fresh_entry(f, e)
	testing.expect_value(t, n.meta.state_hash, p.state_hash)
	h, rh, _ := data_hashes(entry_data(n))
	testing.expect_value(t, n.meta.hash, h)
	testing.expect_value(t, n.meta.run_hash, rh)
	// a failing meta write leaves the old save_state/ in place
	os.remove_all(join(f.live.ew_state))
	put_state(f.live.ew_state, RUN_INFO_A[:], "w9")
	stage_pending(f.store, f.live.ew_state)
	os.remove(join(n.path, META))
	os.make_directory_all(join(n.path, META, "blocker")) // META is now a dir: the rename onto it fails
	testing.expect(t, attach_state(f.store, n) != nil)
	testing.expect_value(t, read(join(entry_data(n), SAVE_STATE, "world_chunks.bit")), "w")
}
