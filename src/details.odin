package main

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import mu "vendor:microui"
import rl "vendor:raylib"

SLOT :: 18 // slot body; the sprite adds a 1px ring
PITCH :: SLOT + SP2
PERK_P :: 16 + SP2
WAND_W :: 30 // wand sprite column
ICONS :: "data/ui_gfx/inventory/"

// Run_Info for one save, read on a worker thread.
Detail :: struct {
	arena:  virtual.Arena,
	thread: ^thread.Thread,
	done:   bool, // atomic
	ok:     bool,
	info:   Run_Info,
	dir:    string,
	gd:     ^Game_Data,
}

detail_key :: proc(e: ^Entry) -> string {return fmt.tprintf("%s|%s", e.path, e.meta.created)}

detail_for :: proc(app: ^App, e: ^Entry) -> ^Detail {
	key := detail_key(e)
	if d, ok := app.details[key]; ok {return d}
	context.allocator = heap // the ^Thread outlives the frame's temp allocator
	d := new(Detail, heap)
	_ = virtual.arena_init_growing(&d.arena)
	d.dir = strings.clone(run_root(entry_data(e^), e.meta.kind), virtual.arena_allocator(&d.arena))
	d.gd = app.gd
	d.thread = thread.create_and_start_with_poly_data(d, proc(d: ^Detail) {
		context.allocator = virtual.arena_allocator(&d.arena)
		d.info, d.ok = read_run_info(d.dir, d.gd)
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

// Forget everything read (new game data or settings).
clear_details :: proc(app: ^App) {
	for k, d in app.details {
		if d.thread != nil {thread.join(d.thread); thread.destroy(d.thread)}
		virtual.arena_destroy(&d.arena)
		free(d, heap)
		delete(k, heap)
	}
	clear(&app.details)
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

// Spell slot background by action type (item_bg_*.png).
spell_bg :: proc(app: ^App, sp: Spell_Info) -> string {
	if app.gd == nil {return ""}
	if d, ok := app.gd.spells[sp.id]; ok && d.type != "" {
		return fmt.tprintf("%sitem_bg_%s.png", ICONS, d.type)
	}
	return ""
}

hot_slot: struct {
	on:   bool,
	r:    mu.Rect,
	icon: string,
}

// A slot box with an icon; `empty` leaves just the box. Returns whether the cursor is over it.
// The hover frame bleeds into neighbours, so it is drawn last by hot_slot_draw.
slot :: proc(ctx: ^mu.Context, r: mu.Rect, icon: string, bg := "", gold := false, empty := false) -> bool {
	shape(ctx, gold ? .Slot_Gold : .Slot, r)
	if empty {return false}
	if bg != "" {sprite(ctx, bg, r.x - 1, r.y - 1)}
	if !sprite(ctx, icon, r.x + 1, r.y + 1) {
		bmp(ctx, .Dots, {r.x, r.y, r.w, r.h}, COL_DIM)
	}
	hover := hover_in(ctx, r)
	if hover {hot_slot = {true, r, icon}}
	return hover
}

hot_slot_draw :: proc(ctx: ^mu.Context) {
	if !hot_slot.on {return}
	r := hot_slot.r
	shape(ctx, .Slot_Hover, r)
	if !sprite(ctx, hot_slot.icon, r.x + 1, r.y + 1) {bmp(ctx, .Dots, r, COL_TEXT)}
	hot_slot = {}
}

Grid :: struct {
	origin: mu.Rect,
	per:    i32,
}

// Reserve a wrapped grid of n slots (x offset `off` on the first column).
grid_begin :: proc(ctx: ^mu.Context, n: int, w: i32, off: i32 = 0) -> Grid {
	per := max((w - off + SP2) / PITCH, 1)
	rows := (i32(n) + per - 1) / per
	mu.layout_row(ctx, {w}, max(rows, 1) * PITCH - SP2)
	g := Grid{mu.layout_next(ctx), per}
	g.origin.x += off
	return g
}

grid_cell :: proc(g: Grid, i: int) -> mu.Rect {
	c, r := i32(i) % g.per, i32(i) / g.per
	return {g.origin.x + c * PITCH, g.origin.y + r * PITCH, SLOT, SLOT}
}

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

draw_run_details :: proc(ctx: ^mu.Context, app: ^App, e: ^Entry, w: i32) {
	d := detail_for(app, e)
	if !sync.atomic_load(&d.done) {
		r := next_row(ctx, TXT_H)
		draw_mid(ctx, "...", r.x, r, COL_DIM)
		return
	}
	if !d.ok {
		r := next_row(ctx, TXT_H)
		draw_mid(ctx, "No run data", r.x, r, COL_DIM)
		return
	}
	ri := &d.info
	defer hot_slot_draw(ctx)
	stale := ri.stale && ri.player_time != {}

	// hp, gold (dimmed with a clock when as of the last Save & Quit), skull; area right-aligned on the same row
	r := next_row(ctx, TXT_H)
	tc := stale ? COL_DIM : COL_TEXT
	x := r.x
	bmp(ctx, .Heart, {x, r.y, 7, r.h}, stale ? alpha(COL_HEART, 130) : COL_HEART)
	hp := fmt.tprintf("%.0f/%.0f", ri.hp, ri.max_hp)
	draw_mid(ctx, hp, x + 12, r, tc)
	x += 12 + tw(hp) + SP5
	gc := stale ? alpha(COL_MONEY, 130) : COL_MONEY
	if !sprite(ctx, "data/ui_gfx/hud/money.png", x, r.y + 2, gc) {bmp(ctx, .Gold, {x, r.y, 5, r.h}, gc)}
	gs := thousands(ri.gold)
	draw_mid(ctx, gs, x + 13, r, tc)
	x += 13 + tw(gs)
	if stale {
		x += SP4
		bmp(ctx, .Clock, {x, r.y, 7, r.h}, COL_DIM)
		if hover_in(ctx, {r.x, r.y, x + 7 - r.x, r.h}) {
			t := time.time_add(ri.player_time, local_offset)
			h, m, _ := time.clock(t)
			tip_begin()
			tip_text(fmt.tprintf("as of %02d:%02d", h, m), COL_DIM)
		}
		x += 7
	}
	if ri.dead {
		sr := mu.Rect{x + SP4, r.y - 2, 16, 16}
		if !sprite(ctx, ICONS + "icon_danger.png", sr.x, sr.y) {bmp(ctx, .Skull, sr, COL_RED)}
		if hover_in(ctx, sr) {
			tip_begin()
			tip_text(ri.killed_by != "" ? fmt.tprintf("Killed by %s", ri.killed_by) : "Dead", COL_RED)
		}
		x = sr.x + 16
	}
	area := strings.trim_prefix(ri.area, "Last seen: ")
	if area == "" {area = "?"}
	// Same row if it fits beside the left group, else its own row below.
	ar := r
	aw := 5 + SP3 + tw(area)
	if x + SP4 + aw <= r.x + w {
		ar.x = r.x + w - aw
	} else {
		gap(ctx, SP1)
		ar = next_row(ctx, TXT_H)
	}
	bmp(ctx, .Loc, {ar.x, ar.y, 5, ar.h}, COL_GOLD)
	draw_mid(ctx, fit(area, r.x + w - ar.x - 5 - SP3), ar.x + 5 + SP3, ar, COL_TEXT)

	// perks
	if len(ri.perks) > 0 {
		gap(ctx, SP4)
		per := max((w + SP2) / PERK_P, 1)
		rows := (i32(len(ri.perks)) + i32(per) - 1) / i32(per)
		pr := next_row(ctx, rows * PERK_P - SP2)
		for p, i in ri.perks {
			c, rw := i32(i) % per, i32(i) / per
			cell := mu.Rect{pr.x + c * PERK_P, pr.y + rw * PERK_P, 16, 16}
			if !sprite(ctx, p.icon, cell.x, cell.y) {bmp(ctx, .Dots, cell, COL_DIM)}
			if p.count > 1 {
				s := fmt.tprintf("%d", p.count)
				draw_str(ctx, s, cell.x + 16 - text_w(.Num, s), noita_fonts ? cell.y + 10 : cell.y + 17 - LINE_H, COL_WHITE, .Num)
			}
			if hover_in(ctx, cell) {
				outline(ctx, {cell.x - 1, cell.y - 1, 18, 18}, COL_GOLD_LINE)
				tip_begin()
				tip_title(p.count > 1 ? fmt.tprintf("%s x%d", p.name, p.count) : p.name, p.icon)
			}
		}
	}
	// loose spells
	if len(ri.spells) > 0 {
		gap(ctx, SP4)
		g := grid_begin(ctx, len(ri.spells), w)
		for sp, i in ri.spells {
			if slot(ctx, grid_cell(g, i), sp.icon, spell_bg(app, sp)) {spell_tip(app, sp)}
		}
	}
	// flasks and items
	if len(ri.items) > 0 {
		gap(ctx, SP4)
		g := grid_begin(ctx, len(ri.items), w)
		for it, i in ri.items {
			if slot(ctx, grid_cell(g, i), it.icon) {item_tip(it)}
		}
	}
	// wands: sprite, then slots
	for &wd in ri.wands {
		gap(ctx, SP4)
		ac := make([dynamic]Spell_Info, context.temp_allocator)
		nslots := max(wd.capacity, 1)
		for sp in wd.spells {
			if sp.always_cast {append(&ac, sp)} else {nslots = max(nslots, sp.slot + 1)}
		}
		n := len(ac) + nslots
		g := grid_begin(ctx, n, w, WAND_W + SP3)
		// wand sprite, hover shows its tooltip
		wr := mu.Rect{g.origin.x - WAND_W - SP3, g.origin.y, WAND_W, SLOT}
		if i := sprite_idx(wd.icon); i >= 0 {
			sw, sh := sprite_size(i)
			sprite(ctx, wd.icon, wr.x, wr.y + (SLOT - sh) / 2)
		} else {
			bmp(ctx, .Dots, wr, COL_DIM)
		}
		hover_any := hover_in(ctx, wr)
		for sp, i in ac {
			if slot(ctx, grid_cell(g, i), sp.icon, spell_bg(app, sp), gold = true) {spell_tip(app, sp)}
		}
		for i in 0 ..< nslots {
			cell := grid_cell(g, len(ac) + i)
			found := false
			for sp in wd.spells {
				if !sp.always_cast && sp.slot == i {
					if slot(ctx, cell, sp.icon, spell_bg(app, sp)) {spell_tip(app, sp)}
					found = true
					break
				}
			}
			if !found {slot(ctx, cell, "", empty = true)}
		}
		if hover_any {wand_tip(wd)}
	}

	gap(ctx, 2)
}
