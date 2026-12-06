package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:testing"
import "core:time"

FX_PLAYER :: `<Entity name="DEBUG_NAME:player" tags="player_unit">
  <_Transform position.x="24.8" position.y="1398.5" rotation="0" />
  <DamageModelComponent hp="4.4" max_hp="5" />
  <WalletComponent money="174" />
  <Entity name="inventory_quick" tags="">
    <_Transform position.x="0" />
    <Entity name="" tags="teleportable_NOT,wand,item">
      <AbilityComponent mana="10" mana_max="107" mana_charge_speed="27" ui_name="Bolt staff" sprite_file="data/items_gfx/handgun.xml">
        <gun_config actions_per_round="2" deck_capacity="3" reload_time="28" shuffle_deck_when_empty="1" />
        <gunaction_config fire_rate_wait="15" spread_degrees="-2.5" />
      </AbilityComponent>
      <ItemComponent inventory_slot.x="1" uses_remaining="-1" />
      <Entity tags="card_action">
        <ItemActionComponent action_id="MODDED_SPELL" />
        <ItemComponent inventory_slot.x="1" uses_remaining="5" permanently_attached="0" />
      </Entity>
      <Entity tags="card_action">
        <AbilityComponent ui_name="spell ability"><gun_config deck_capacity="99" /></AbilityComponent>
        <ItemActionComponent action_id="BOUNCY_ORB" />
        <ItemComponent inventory_slot.x="0" uses_remaining="-1" permanently_attached="1" />
      </Entity>
    </Entity>
    <Entity tags="hittable,potion">
      <DamageModelComponent hp="0.5" max_hp="0.5" />
      <ItemComponent inventory_slot.x="0" item_name="$item_potion" ui_sprite="data/ui_gfx/items/potion.png" />
      <MaterialInventoryComponent><count_per_material_type>
        <Material count="300" material="water" /><Material count="575" material="lava" />
      </count_per_material_type></MaterialInventoryComponent>
    </Entity>
  </Entity>
  <Entity name="inventory_full" tags="">
    <Entity tags="card_action">
      <ItemActionComponent action_id="BLACK_HOLE" />
      <ItemComponent inventory_slot.x="0" uses_remaining="3" />
    </Entity>
  </Entity>
</Entity>`

FX_WORLD :: `<Entity tags="world_state"><WorldStateComponent session_stat_file="??STA/sessions/20261205-231341">
  <lua_globals><E key="visited_biomes" value="$biome_holymountain,$biome_coalmine," />
  <E key="PERK_PICKED_FASTER_WANDS_PICKUP_COUNT" value="3" /></lua_globals>
  <flags><string>new_action_x</string><string>PERK_FASTER_WANDS</string><string>PERK_PICKED_FASTER_WANDS</string><string>PERK_OFFERED_ONLY</string><string>PERK_PICKED_MODDED</string></flags>
</WorldStateComponent></Entity>`

FX_STATS :: `<Stats><stats dead="0" killed_by="" playtime_str="0:00:18" world_seed="751455089" /></Stats>`

fx_run :: proc(tag: string) -> string {
	tmp, _ := os.temp_directory(context.allocator)
	root := join(tmp, fmt.aprintf("nmv-test-%s-%d", tag, os.get_pid()))
	os.remove_all(root)
	put(join(root, "player.xml"), FX_PLAYER)
	put(join(root, "world_state.xml"), FX_WORLD)
	put(join(root, "stats", "sessions", "20261205-231341_stats.xml"), FX_STATS)
	return root
}

@(test)
run_info_fixture_raw_ids :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	root := fx_run("ri")
	defer os.remove_all(root)
	ri, ok := read_run_info(root, nil, context.allocator)
	testing.expect(t, ok)
	testing.expect_value(t, ri.hp, f32(110))
	testing.expect_value(t, ri.max_hp, f32(125))
	testing.expect_value(t, ri.gold, 174)
	testing.expect(t, !ri.polymorphed && !ri.dead && !ri.stale)
	testing.expect_value(t, ri.has_seed, true)
	testing.expect_value(t, ri.seed, u32(751455089))
	testing.expect_value(t, ri.playtime, "0:00:18")
	testing.expect_value(t, ri.area, "$biome_holymountain"[1:]) // no game data: raw key
	testing.expect_value(t, len(ri.perks), 2)
	testing.expect_value(t, ri.perks[0].id, "FASTER_WANDS")
	testing.expect_value(t, ri.perks[0].count, 3)
	testing.expect_value(t, ri.perks[1].name, "MODDED")
	testing.expect_value(t, len(ri.wands), 1)
	w := ri.wands[0]
	testing.expect_value(t, w.name, "Bolt staff")
	testing.expect_value(t, w.capacity, 3)
	testing.expect_value(t, w.cast_delay, 15)
	testing.expect_value(t, w.recharge, 28)
	testing.expect_value(t, w.spells_per_cast, 2)
	testing.expect(t, w.shuffle)
	testing.expect_value(t, w.spread, f32(-2.5))
	testing.expect_value(t, w.mana_max, f32(107))
	testing.expect_value(t, len(w.spells), 2)
	testing.expect_value(t, w.spells[0].id, "BOUNCY_ORB")
	testing.expect(t, w.spells[0].always_cast)
	testing.expect_value(t, w.spells[1].uses_remaining, 5)
	testing.expect_value(t, len(ri.items), 1)
	testing.expect_value(t, ri.items[0].fill, 875)
	testing.expect_value(t, ri.items[0].contents[0].id, "lava")
	testing.expect_value(t, ri.items[0].icon, "data/ui_gfx/items/potion.png")
	testing.expect_value(t, len(ri.spells), 1)
	testing.expect_value(t, ri.spells[0].id, "BLACK_HOLE")
}

@(test)
run_info_stale_and_polymorph :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	root := fx_run("stale")
	defer os.remove_all(root)
	put(join(root, "player.xml"), `<Entity><DamageModelComponent hp="0" max_hp="4" /></Entity>`)
	old := time.time_add(time.now(), -time.Hour)
	_ = os.change_times(join(root, "player.xml"), old, old)
	put(join(root, "world", ".autosave_player"), "x")
	ri, ok := read_run_info(root, nil, context.allocator)
	testing.expect(t, ok)
	testing.expect(t, ri.stale && ri.polymorphed && ri.dead)
	testing.expect(t, time.diff(ri.player_time, ri.autosave_time) > 0)
	_, ok = read_run_info(join(root, "nope"), nil, context.allocator)
	testing.expect(t, !ok)
}

@(test)
wak_reads_synthetic_archive :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	tmp, _ := os.temp_directory(context.allocator)
	p := join(tmp, fmt.aprintf("nmv-test-wak-%d.wak", os.get_pid()))
	defer os.remove(p)
	name := "data/a.txt"
	start := 16 + 12 + len(name)
	b := make([dynamic]u8)
	le :: proc(b: ^[dynamic]u8, v: int) {for k in 0 ..< 4 {append(b, u8(v >> uint(8 * k)))}}
	le(&b, 0); le(&b, 1); le(&b, start); le(&b, 0)
	le(&b, start); le(&b, 5); le(&b, len(name))
	append(&b, name)
	append(&b, "hello")
	_ = os.write_entire_file(p, b[:])
	w, ok := wak_open(p)
	testing.expect(t, ok)
	defer wak_close(&w)
	d, rok := wak_read(&w, name)
	testing.expect(t, rok)
	testing.expect_value(t, string(d), "hello")
	_, rok = wak_read(&w, "nope")
	testing.expect(t, !rok)
}

@(test)
vdf_path_parse :: proc(t: ^testing.T) {
	ps := vdf_paths("\"0\"\n{\n\t\"path\"\t\t\"/a/b\"\n\t\"path\" \"D:\\\\Games\\\\Steam\"\n}")
	testing.expect_value(t, len(ps), 2)
	testing.expect_value(t, ps[0], "/a/b")
	testing.expect_value(t, ps[1], "D:\\Games\\Steam")
}

PRINT_SAMPLE :: #config(PRINT_SAMPLE, false)

// Real install; skipped when Noita isn't found.
@(test)
real_install_names_and_icons :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	dir, found := find_noita_install()
	if !found {return}
	gd, ok := game_data_load(dir)
	testing.expect(t, ok)
	if !ok {return}
	defer game_data_destroy(gd)
	testing.expect_value(t, gd.spells["BOUNCY_ORB"].name, "$action_bouncy_orb")
	testing.expect_value(t, tr(gd, "$action_bouncy_orb"), "Energy sphere")
	testing.expect_value(t, tr(gd, "$biome_coalmine"), "Mines")
	testing.expect_value(t, tr(gd, "$perk_critical_hit"), "Critical Hit +")
	testing.expect(t, len(game_data_icon_png(gd, gd.perks["CRITICAL_HIT"].icon)) > 8)
	testing.expect_value(t, game_data_sprite_png(gd, "data/items_gfx/handgun.xml"), "data/items_gfx/handgun.png")
	testing.expect_value(t, biome_at(gd, 24.8, 1398.5), "Holy Mountain")
	testing.expect_value(t, biome_at(gd, 0, -100000), "Sky")
	if _, e := os.stat(".tmp/save-probe/player.xml", context.allocator); e == nil {
		ri, rok := read_run_info(".tmp/save-probe", gd, context.allocator)
		testing.expect(t, rok)
		if PRINT_SAMPLE {fmt.printfln("%#v", ri)}
	}
}
