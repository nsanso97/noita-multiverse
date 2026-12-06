package main

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import rl "vendor:raylib"

SLOT :: 18 // slot body; the sprite adds a 1px ring
PITCH :: SLOT + SP2
ICONS :: "data/ui_gfx/inventory/"

// Run_Info for one save, read on a worker thread.
Detail :: struct {
	arena:  virtual.Arena,
	thread: ^thread.Thread,
	done:   bool, // atomic
	ok:     bool,
	info:   Run_Info,
	prog:   Progress_Info,
	mods:   []Mod_Info, // enabled, load order
	dir:    string,
	gd:     ^Game_Data,
	env:    Mod_Env,
}

detail_key :: proc(e: ^Entry) -> string {return fmt.tprintf("%s|%s", e.path, e.meta.created)}

detail_for :: proc(app: ^App, e: ^Entry) -> ^Detail {
	key := detail_key(e)
	if d, ok := app.details[key]; ok {return d}
	context.allocator = heap // the ^Thread outlives the frame's temp allocator
	d := new(Detail, heap)
	_ = virtual.arena_init_growing(&d.arena)
	d.dir = strings.clone(entry_data(e^), virtual.arena_allocator(&d.arena))
	d.gd = app.gd
	d.env.install = strings.clone(app.install_dir, virtual.arena_allocator(&d.arena))
	d.thread = thread.create_and_start_with_poly_data(d, proc(d: ^Detail) {
		context.allocator = virtual.arena_allocator(&d.arena)
		d.info, d.ok = read_run_info(d.dir, d.gd)
		d.prog = read_progress(d.dir, d.gd)
		d.mods = read_mods(d.dir, mod_lookup, &d.env)
		sync.atomic_store(&d.done, true)
	})
	app.details[strings.clone(key, heap)] = d
	return d
}

// Join finished threads.
poll_details :: proc(app: ^App) {
	for _, d in app.details {
		if d.thread != nil && sync.atomic_load(&d.done) {
			thread.join(d.thread)
			thread.destroy(d.thread)
			d.thread = nil
		}
	}
}

// Drop details of entries no longer listed (deleted, renamed, pruned). A still-running read stays
// until the next call.
prune_details :: proc(app: ^App) {
	keep := make(map[string]bool, context.temp_allocator)
	for &e in app.lists.named {keep[detail_key(&e)] = true}
	for &e in app.lists.recent {keep[detail_key(&e)] = true}
	drop := make([dynamic]string, context.temp_allocator)
	for k, d in app.details {
		if k in keep {continue}
		if d.thread != nil {
			if !sync.atomic_load(&d.done) {continue}
			thread.join(d.thread)
			thread.destroy(d.thread)
		}
		virtual.arena_destroy(&d.arena)
		free(d, heap)
		append(&drop, k)
	}
	for k in drop {
		key, _ := delete_key(&app.details, k)
		delete(key, heap)
	}
}

// Forget everything read (new game data or settings).
clear_details :: proc(app: ^App) {
	for k, d in app.details {
		if d.thread != nil {thread.join(d.thread); thread.destroy(d.thread)}
		virtual.arena_destroy(&d.arena)
		free(d, heap)
		delete(k, heap)
	}
	clear(&app.details)
	mods_cache_clear()
}

thousands :: proc(n: int) -> string {
	s := fmt.tprintf("%d", n)
	if len(s) <= 3 {return s}
	b := strings.builder_make(context.temp_allocator)
	for c, i in s {
		if i > 0 && (len(s) - i) % 3 == 0 {strings.write_byte(&b, ',')}
		strings.write_rune(&b, c)
	}
	return strings.to_string(b)
}

fmt_secs :: proc(frames: int) -> string {return fmt.tprintf("%.2f s", f32(frames) / 60)}

// ---- slots ----

// A slot box with an icon; `empty` leaves just the box. Returns whether the cursor is over it.
slot_el :: proc(id: string, icon: string, gold := false, empty := false) -> bool {
	e := eid(id)
	if empty {
		if box(e, {w = sz_fixed(SLOT), h = sz_fixed(SLOT), paint = {kind = .Shape, shape = .Slot, c0 = COL_SLOT_LINE}}) {}
		return false
	}
	hot := hover_el(e)
	if box(e, {w = sz_fixed(SLOT), h = sz_fixed(SLOT), paint = {kind = .Slot, gold = gold, sprite = sprite_idx(icon), hot = hot}}) {}
	return hot
}

// Rows of a wrapped grid of `n` cells; `off` indents every row (the wand's column).
grid_per :: proc(w: i32, off: i32 = 0) -> i32 {return max((w - off + SP2) / PITCH, 1)}

grid_rows :: proc(n: int, per: i32) -> int {return max((n + int(per) - 1) / int(per), 1)}

spell_tip :: proc(app: ^App, sp: Spell_Info) {
	tip_begin()
	tip_title(sp.name != "" ? sp.name : sp.id, sp.icon)
	if sp.always_cast {tip_text("Always cast", COL_GOLD)}
	if app.gd != nil {
		if d, ok := app.gd.spells[sp.id]; ok && d.mana != 0 {
			tip_stat("Mana drain", fmt.tprintf("%d", d.mana), ICONS + "icon_mana_drain.png")
		}
	}
	if sp.uses_remaining >= 0 {tip_stat("Uses", fmt.tprintf("%d", sp.uses_remaining), ICONS + "icon_action_max_uses.png")}
}

wand_tip :: proc(wd: Wand_Info) {
	tip_begin()
	tip_title(wd.name != "" ? wd.name : "Wand", wd.icon)
	tip_gap()
	if wd.stats_known {
		tip_stat("Shuffle", wd.shuffle ? "Yes" : "No", ICONS + "icon_gun_shuffle.png")
		tip_stat("Spells/Cast", fmt.tprintf("%d", wd.spells_per_cast), ICONS + "icon_gun_actions_per_round.png")
		tip_stat("Cast delay", fmt_secs(wd.cast_delay), ICONS + "icon_fire_rate_wait.png")
		tip_stat("Recharge time", fmt_secs(wd.recharge), ICONS + "icon_gun_reload_time.png")
	}
	tip_stat("Mana max", fmt.tprintf("%.0f", wd.mana_max), ICONS + "icon_mana_max.png")
	tip_stat("Mana charge", fmt.tprintf("%.0f", wd.charge_speed), ICONS + "icon_mana_charge_speed.png")
	if wd.stats_known {
		tip_stat("Capacity", fmt.tprintf("%d", wd.capacity), ICONS + "icon_gun_capacity.png")
		tip_stat("Spread", fmt.tprintf("%.1f DEG", wd.spread), ICONS + "icon_spread_degrees.png")
	}
	for sp in wd.spells {
		if sp.always_cast {
			tip_gap()
			tip_stat("Always cast", "", ICONS + "icon_gun_permanent_actions.png")
			tip_title(sp.name != "" ? sp.name : sp.id, sp.icon, COL_TEXT)
		}
	}
}

item_tip :: proc(it: Item_Info) {
	tip_begin()
	tip_title(it.name != "" ? it.name : "Item", it.icon)
	if it.is_flask {
		total := max(it.fill, 1)
		if len(it.contents) == 0 {tip_text("Empty", COL_DIM)}
		for m in it.contents[:min(len(it.contents), 6)] {
			tip_stat(m.name, fmt.tprintf("%d%%", m.amount * 100 / total))
		}
	}
}

// One cell of a wand's grid: always-cast spells first, then its slots.
wand_cell :: proc(app: ^App, wd: ^Wand_Info, ac: []Spell_Info, wi, i: int) {
	id := fmt.tprintf("wand.%d.%d", wi, i)
	if i < len(ac) {
		if slot_el(id, ac[i].icon, gold = true) {spell_tip(app, ac[i])}
		return
	}
	for sp in wd.spells {
		if !sp.always_cast && sp.slot == i - len(ac) {
			if slot_el(id, sp.icon) {spell_tip(app, sp)}
			return
		}
	}
	slot_el(id, "", empty = true)
}

// Wrapped rows of perk icons in slots, with stack counts.
perk_grid :: proc(perks: []Perk_Info, w: i32, prefix: string) {
	per := grid_per(w)
	if box(ID_ANON, {dir = .Column, gap = SP2}) {
		for r in 0 ..< grid_rows(len(perks), per) {
			if box(ID_ANON, {h = sz_fixed(SLOT), gap = SP2}) {
				for c in 0 ..< per {
					i := int(i32(r) * per + c)
					if i >= len(perks) {break}
					p := perks[i]
					id := eid(fmt.tprintf("%s.%d", prefix, i))
					hot := hover_el(id)
					cnt := p.count > 1 ? fmt.tprintf("%d", p.count) : ""
					if box(id, {w = sz_fixed(SLOT), h = sz_fixed(SLOT), paint = {kind = .Perk, sprite = sprite_idx(p.icon), crop = strings.has_prefix(p.icon, "data/items_gfx/perks/"), text = cnt, hot = hot}}) {}
					if hot {
						tip_begin()
						tip_title(p.count > 1 ? fmt.tprintf("%s x%d", p.name, p.count) : p.name, p.icon)
					}
				}
			}
		}
	}
}

// Small dim heading over a group of the detail pane.
section_label :: proc(text: string) {
	spacer(1, SP4)
	label(text, COL_DIM)
	spacer(1, SP2)
}

WAND_W :: 30 // fixed wand sprite area, units
WAND_H :: 14

// Wand sprite scaled to fit the fixed WAND_W x WAND_H area minus 1 unit padding (raw file size, aspect kept, nearest).
// Returns false if the sprite is unavailable.
wand_sprite_el :: proc(id: Id, path: string) -> bool {
	i := sprite_idx(path)
	if i < 0 {return false}
	sw, sh := sprite_size(i)
	sc := min(f32(WAND_W - 2) / f32(sw), f32(WAND_H - 2) / f32(sh))
	if box(id, {w = sz_fixed(WAND_W), h = sz_fixed(WAND_H), paint = {kind = .Sprite_Px, sprite = i, scale = sc}}) {}
	return true
}

// Wrapped rows of spell slots.
spell_grid :: proc(app: ^App, spells: []Spell_Info, w: i32, prefix: string) {
	per := grid_per(w)
	if box(ID_ANON, {dir = .Column, gap = SP2}) {
		for r in 0 ..< grid_rows(len(spells), per) {
			if box(ID_ANON, {h = sz_fixed(SLOT), gap = SP2}) {
				for c in 0 ..< per {
					i := int(i32(r) * per + c)
					if i >= len(spells) {break}
					sp := spells[i]
					if slot_el(fmt.tprintf("%s.%d", prefix, i), sp.icon) {spell_tip(app, sp)}
				}
			}
		}
	}
}

draw_run_details :: proc(app: ^App, e: ^Entry, w: i32) {
	d := detail_for(app, e)
	if !sync.atomic_load(&d.done) {
		if box(ID_ANON, {w = sz_grow(), h = sz_fixed(TXT_H), ay = .Center}) {label("...", COL_DIM)}
		return
	}
	if !d.ok {
		if box(ID_ANON, {w = sz_grow(), h = sz_fixed(TXT_H), ay = .Center}) {label("No run data", COL_DIM)}
		return
	}
	ri := &d.info
	stale := ri.stale && ri.player_time != {}

	// hp, gold (dimmed with a clock when as of the last Save & Quit), skull; area right-aligned on the same row
	tc := stale ? COL_DIM : COL_TEXT
	hp := fmt.tprintf("%.0f/%.0f", ri.hp, ri.max_hp)
	gs := thousands(ri.gold)
	gc := stale ? alpha(COL_MONEY, 130) : COL_MONEY
	lw := 12 + tw(hp) + SP5 + 13 + tw(gs) // left group
	if stale {lw += SP4 + 7}
	if ri.dead {lw += SP4 + 16}
	area := strings.trim_prefix(ri.area, "Last seen: ")
	if area == "" {area = "?"}
	aw := 5 + SP3 + tw(area)
	same_row := lw + SP4 + aw <= w // else the area goes on its own row below
	area_el :: proc(area: string, fit_w: i32) {
		if box(ID_ANON, {h = sz_fixed(TXT_H), ay = .Center}) {
			bmp_el(.Loc, COL_GOLD, 5, TXT_H)
			spacer(SP3, 1)
			label(fit(area, fit_w), COL_TEXT)
		}
	}
	if box(ID_ANON, {w = sz_grow(), h = sz_fixed(TXT_H), ay = .Center}) {
		vit := eid("det.vitals")
		if box(vit, {h = sz_fixed(TXT_H), ay = .Center}) {
			bmp_el(.Heart, stale ? alpha(COL_HEART, 130) : COL_HEART, 7, TXT_H)
			spacer(5, 1)
			label(hp, tc)
			spacer(SP5, 1)
			if i := sprite_idx("data/ui_gfx/hud/money.png"); i >= 0 {
				if box(ID_ANON, {w = sz_fixed(13), h = sz_fixed(TXT_H), pad = {0, 0, 2, 0}}) {sprite_el("data/ui_gfx/hud/money.png", gc)}
			} else {
				bmp_el(.Gold, gc, 5, TXT_H)
				spacer(8, 1)
			}
			label(gs, tc)
			if stale {
				spacer(SP4, 1)
				bmp_el(.Clock, COL_DIM, 7, TXT_H)
			}
		}
		if stale && hover_el(vit) {
			t := time.time_add(ri.player_time, local_offset)
			h, m, _ := time.clock(t)
			tip_begin()
			tip_text(fmt.tprintf("as of %02d:%02d", h, m), COL_DIM)
		}
		if ri.dead {
			spacer(SP4, 1)
			// 16x16 sprite 2 above the row's top (centred 18 high box)
			if box(ID_ANON, {w = sz_fixed(16), h = sz_fixed(18)}) {
				sk := eid("det.skull")
				if box(sk, {w = sz_fixed(16), h = sz_fixed(16)}) {
					if !sprite_el(ICONS + "icon_danger.png") {bmp_el(.Skull, COL_RED, 16, 16)}
				}
				if hover_el(sk) {
					tip_begin()
					tip_text(ri.killed_by != "" ? fmt.tprintf("Killed by %s", ri.killed_by) : "Dead", COL_RED)
				}
			}
		}
		if same_row {
			spacer(0, 1)
			area_el(area, aw)
		}
	}
	if !same_row {
		spacer(1, SP1)
		if box(ID_ANON, {w = sz_grow(), h = sz_fixed(TXT_H), ay = .Center}) {area_el(area, w - 5 - SP3)}
	}

	// perks
	if len(ri.perks) > 0 {
		section_label("Perks")
		perk_grid(ri.perks, w, "perk")
	}
	// loose spells, then flasks and items
	if len(ri.spells) > 0 {
		section_label("Spells")
		spell_grid(app, ri.spells, w, "spell")
	}
	if len(ri.items) > 0 {
		section_label("Items")
		per := grid_per(w)
		if box(ID_ANON, {dir = .Column, gap = SP2}) {
			for r in 0 ..< grid_rows(len(ri.items), per) {
				if box(ID_ANON, {h = sz_fixed(SLOT), gap = SP2}) {
					for c in 0 ..< per {
						i := int(i32(r) * per + c)
						if i >= len(ri.items) {break}
						if slot_el(fmt.tprintf("item.%d", i), ri.items[i].icon) {item_tip(ri.items[i])}
					}
				}
			}
		}
	}
	// wands: sprite column, then slots wrapping beside it; a wand's height is the taller of the two
	for &wd, wi in ri.wands {
		if wi == 0 {section_label("Wands")} else {spacer(1, SP2)}
		ac := make([dynamic]Spell_Info, context.temp_allocator)
		nslots := max(wd.capacity, 1)
		for sp in wd.spells {
			if sp.always_cast {append(&ac, sp)} else {nslots = max(nslots, sp.slot + 1)}
		}
		n := len(ac) + nslots
		per := grid_per(w, WAND_W + SP3)
		wr := eid(fmt.tprintf("wand.%d", wi))
		hover_any := false
		if box(ID_ANON, {gap = SP3}) {
			if box(ID_ANON, {w = sz_fixed(WAND_W), h = sz_fixed(SLOT), ay = .Center}) {
				if !wand_sprite_el(wr, wd.icon) {bmp_el(.Unknown, COL_DIM, WAND_W, SLOT)}
			}
			hover_any = hover_el(wr)
			if box(ID_ANON, {dir = .Column, gap = SP2}) {
				for r in 0 ..< grid_rows(n, per) {
					if box(ID_ANON, {h = sz_fixed(SLOT), gap = SP2}) {
						for c in 0 ..< per {
							i := int(i32(r) * per + c)
							if i >= n {break}
							wand_cell(app, &wd, ac[:], wi, i)
						}
					}
				}
			}
		}
		if hover_any {wand_tip(wd)}
	}
	spacer(1, 2)
}
