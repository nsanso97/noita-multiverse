package main

import "core:mem/virtual"
import "core:os"
import "core:testing"
import "core:time"

SAMPLE_DIR :: ".tmp/autosave-re/samples/001"

sample_raw :: proc(name: string) -> (raw: []u8, ok: bool) {
	data, err := os.read_entire_file(join(SAMPLE_DIR, name), context.allocator)
	if err != nil {return}
	return autosave_unflz(data, context.allocator)
}

@(test)
autosave_real_sample :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	if !os.exists(join(SAMPLE_DIR, ".autosave_player")) {return} // sample not present: skip
	au, ok := read_autosave(SAMPLE_DIR, context.allocator)
	testing.expect(t, ok)
	testing.expect_value(t, len(au.wands), 3)
	if len(au.wands) != 3 {return}
	w := au.wands
	testing.expect_value(t, w[0].name, "Bolt staff")
	testing.expect_value(t, w[0].mana_max, f32(107))
	testing.expect_value(t, w[0].charge_speed, f32(27))
	testing.expect_value(t, len(w[0].spells), 3)
	for s in w[0].spells {testing.expect_value(t, s, "BOUNCY_ORB")}
	testing.expect_value(t, w[1].name, "Bomb wand")
	testing.expect_value(t, w[1].mana_max, f32(91))
	testing.expect_value(t, w[1].charge_speed, f32(16))
	testing.expect_value(t, len(w[1].spells), 1)
	testing.expect_value(t, w[1].spells[0], "LASER_EMITTER_CUTTER")
	testing.expect_value(t, w[2].name, "Rapid bolt wand")
	testing.expect_value(t, w[2].mana_max, f32(340))
	testing.expect_value(t, w[2].charge_speed, f32(107))
	testing.expect_value(t, len(w[2].spells), 2)
	if len(w[2].spells) == 2 {
		testing.expect_value(t, w[2].spells[0], "LIGHTNING_RAY")
		testing.expect_value(t, w[2].spells[1], "BLACK_HOLE")
	}
	testing.expect_value(t, len(au.loose), 7)
	if len(au.loose) == 7 {
		testing.expect_value(t, au.loose[0], "HITFX_TOXIC_CHARM")
		testing.expect_value(t, au.loose[1], "SCATTER_2")
	}
	testing.expect_value(t, len(au.perks), 0) // the sample only has PERK_<id> (offered) flags, no PERK_PICKED_
	testing.expect_value(t, au.visited_first, "$biome_excavationsite")
	testing.expect_value(t, au.session, "??STA/sessions/20261205-231341")
}

@(test)
autosave_merge_into_run_info :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	if !os.exists(join(SAMPLE_DIR, ".autosave_player")) {return}
	root := fx_run("merge")
	defer os.remove_all(root)
	d, _ := os.read_entire_file(join(SAMPLE_DIR, ".autosave_player"), context.allocator)
	w, _ := os.read_entire_file(join(SAMPLE_DIR, ".autosave_world_state"), context.allocator)
	_ = os.write_entire_file(join(root, "world", ".autosave_player"), d) // dir made by put below
	put(join(root, "world", ".autosave_world_state"), string(w))
	_ = os.write_entire_file(join(root, "world", ".autosave_player"), d)
	old := time.time_add(time.now(), -time.Hour)
	_ = os.change_times(join(root, "player.xml"), old, old)
	ri, ok := read_run_info(root, nil, context.allocator)
	testing.expect(t, ok && ri.stale && ri.from_autosave)
	testing.expect_value(t, len(ri.wands), 3)
	testing.expect_value(t, len(ri.perks), 0)
	testing.expect_value(t, ri.gold, 174) // from player.xml
	testing.expect_value(t, ri.area, "Last seen: biome_excavationsite")
	if len(ri.wands) == 3 {
		testing.expect_value(t, ri.wands[0].capacity, 3) // XML stats kept for the same name
		testing.expect(t, ri.wands[0].stats_known && !ri.wands[2].stats_known)
	}
	// garbage autosave: falls back to the XML
	put(join(root, "world", ".autosave_player"), "garbage garbage garbage")
	ri, ok = read_run_info(root, nil, context.allocator)
	testing.expect(t, ok && ri.stale && !ri.from_autosave)
	testing.expect_value(t, len(ri.wands), 1)
}

// Deterministic xorshift for corruption.
rnd :: proc(s: ^u64) -> u64 {
	s^ ~= s^ << 13
	s^ ~= s^ >> 7
	s^ ~= s^ << 17
	return s^
}

@(test)
autosave_fuzz_truncated_and_corrupt :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	praw, pok := sample_raw(".autosave_player")
	wraw, wok := sample_raw(".autosave_world_state")
	if !pok || !wok {return}
	_, _, ok := parse_autosave_player(praw, context.allocator)
	testing.expect(t, ok)
	// every truncation of the world state and a stride over the player file
	for n in 0 ..< len(wraw) {parse_autosave_world(wraw[:n], context.allocator)}
	for n := 0; n < len(praw); n += 61 {parse_autosave_player(praw[:n], context.allocator)}
	// random byte corruption
	st := u64(0x9E3779B97F4A7C15)
	for _ in 0 ..< 150 {
		p := make([]u8, len(praw))
		copy(p, praw)
		for _ in 0 ..< 1 + int(rnd(&st) % 40) {p[int(rnd(&st) % u64(len(p)))] = u8(rnd(&st))}
		parse_autosave_player(p, context.allocator)
		w := make([]u8, len(wraw))
		copy(w, wraw)
		for _ in 0 ..< 1 + int(rnd(&st) % 10) {w[int(rnd(&st) % u64(len(w)))] = u8(rnd(&st))}
		parse_autosave_world(w, context.allocator)
		free_all(context.allocator)
	}
	// pure garbage
	for _ in 0 ..< 200 {
		g := make([]u8, int(rnd(&st) % 2000))
		for &b in g {b = u8(rnd(&st))}
		parse_autosave_player(g, context.allocator)
		parse_autosave_world(g, context.allocator)
		autosave_unflz(g, context.allocator)
	}
}

@(test)
autosave_fuzz_compressed_files :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	d, err := os.read_entire_file(join(SAMPLE_DIR, ".autosave_player"), context.allocator)
	if err != nil {return}
	st := u64(12345)
	for n in 0 ..< 60 {autosave_unflz(d[:len(d) * n / 60], context.allocator)}
	for _ in 0 ..< 300 {
		c := make([]u8, len(d))
		copy(c, d)
		for _ in 0 ..< 1 + int(rnd(&st) % 8) {c[int(rnd(&st) % u64(len(c)))] = u8(rnd(&st))}
		if raw, ok := autosave_unflz(c, context.allocator); ok {parse_autosave_player(raw, context.allocator)}
	}
	// huge declared raw size is refused
	h := make([]u8, 32)
	h[0], h[4], h[5], h[6], h[7] = 20, 0xff, 0xff, 0xff, 0x7f
	_, ok := autosave_unflz(h, context.allocator)
	testing.expect(t, !ok)
}
