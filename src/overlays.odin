package main

import "core:fmt"
import "core:strings"

// Overlays on Clay: floating elements on Root, above everything microui draws.
// z: more backdrop < more popup < confirm backdrop (includes the dialog) < tooltip.
Z_MORE :: 900
Z_CONFIRM :: 1000
Z_TIP :: 2000

// ---- tooltip ----

// Where a tooltip of `size` goes: at the cursor, or beside `anchor`; flips and clamps to the window.
tip_place :: proc(anchor: Rect, size, m: [2]i32, w, h: i32) -> [2]i32 {
	x, y := m.x + 10, m.y + 14
	if anchor.w > 0 {
		x, y = anchor.x + anchor.w + SP3, anchor.y + (anchor.h - size.y) / 2
		if x + size.x > w - M {x = anchor.x - size.x - SP3}
	} else {
		if x + size.x > w - M {x = m.x - size.x - 4}
		if y + size.y > h - M {y = m.y - size.y - 4}
	}
	return {max(x, M), max(y, M)}
}

// Sized by Clay; the position uses last frame's size (a new tip is unclamped for one frame).
tooltip :: proc() {
	if len(tip_lines) == 0 {return}
	e := eid("tip")
	prev, _ := element_rect(e)
	at := tip_place(tip_anchor, {prev.w, prev.h}, gin.pointer, gui.w, gui.h)
	icol: i32 // indent of stat labels, when any has an icon
	lab_w, val_w: i32
	for l in tip_lines {if l.kind == .Stat && sprite_idx(l.icon) >= 0 {icol = 12}}
	for l in tip_lines {
		if l.kind == .Stat {
			lab_w = max(lab_w, icol + tw(l.text))
			val_w = max(val_w, tw(l.value))
		}
	}
	min_w := lab_w > 0 ? lab_w + SP5 + val_w + 2 * (1 + TIP_PAD) : 0
	float := Float{to = .Root, z = Z_TIP, offset = {f32(at.x), f32(at.y)}, passthrough = true}
	if box(e, {w = sz_fit(f32(min_w)), dir = .Column, gap = SP1, pad = pad_all(1 + TIP_PAD), float = float, paint = {kind = .Shape, shape = .Info, c0 = COL_WHITE}}) {
		for l in tip_lines {
			switch l.kind {
			case .Title:
				ih := LINE_H
				if i := sprite_idx(l.icon); i >= 0 {_, sh := sprite_size(i); ih = max(sh, LINE_H)}
				if box(ID_ANON, {h = sz_fixed(ih), gap = SP2, ay = .Center}) {
					sprite_el(l.icon)
					label(l.text, l.col)
				}
			case .Stat:
				if box(ID_ANON, {w = sz_grow(), h = sz_fixed(LINE_H), ay = .Center}) {
					if icol > 0 {
						if box(ID_ANON, {w = sz_fixed(icol), h = sz_fixed(LINE_H), ay = .Center}) {sprite_el(l.icon, COL_TEXT)}
					}
					label(l.text, l.col)
					if box(ID_ANON, {w = sz_grow(SP5)}) {}
					label(l.value, l.vcol)
				}
			case .Text: if box(ID_ANON, {h = sz_fixed(LINE_H)}) {label(l.text, l.col)}
			case .Gap: spacer(1, SP2 - SP1)
			}
		}
	}
}

// ---- confirm dialog ----

DLG_PAD :: SP5

// A full-window capture backdrop; `dim` is its fill alpha.
backdrop :: proc(z: i16, dim: u8) -> Box {
	return {w = sz_fixed(gui.w), h = sz_fixed(gui.h), bg = {0, 0, 0, dim}, float = {to = .Root, z = z}}
}

// Centred with integer offsets from last frame's size (Clay's own centring leaves x.5, which would
// shift the text a unit). Not drawn (off-screen) until it has been laid out once.
dlg_shown: bool
centered_offset :: proc(e: Id) -> [2]f32 {
	r, found := element_rect(e)
	if !found || !dlg_shown {return {-10000, -10000}}
	return {f32((gui.w - r.w) / 2), f32((gui.h - r.h) / 2)}
}

confirm_dialog :: proc(app: ^App) -> (act: Action) {
	c, ok := &app.confirm.?
	if !ok {
		dlg_shown = false
		return
	}
	warns := c.warn == "" ? []string{} : strings.split(c.warn, "\n", context.temp_allocator)
	warn_icon := "data/ui_gfx/inventory/icon_warning.png"
	has_icon := sprite_idx(warn_icon) >= 0
	WH: i32 = has_icon ? 18 : max(LINE_H, 11) // warning row height
	cancel_label := c.notice ? "Don't show again" : "Cancel"
	okw := max(btn_w(c.ok), 40)
	cwid := btn_w(cancel_label)
	close, submit := false, false
	if box(eid("confirm.backdrop"), backdrop(Z_CONFIRM, 150)) {}
	{
		dlg := Box {
			w     = sz_fit(200, f32(gui.w - 2 * M)),
			dir   = .Column,
			pad   = pad_all(DLG_PAD),
			float = {to = .Root, z = Z_CONFIRM + 1, offset = centered_offset(eid("confirm"))},
			paint = {kind = .Shape, shape = .Panel, c0 = COL_WHITE},
		}
		if box(eid("confirm"), dlg) {
			if box(ID_ANON, {h = sz_fixed(TXT_H), ay = .Center}) {label(fit(c.title, gui.w - 2 * M - 2 * DLG_PAD), c.danger ? COL_RED : COL_GOLD)}
			spacer(1, SP3)
			for l, i in warns {
				row := eid("confirm.warn", u32(i))
				if box(row, {h = sz_fixed(WH), ay = .Center}) {
					if has_icon {
						if box(ID_ANON, {w = sz_fixed(16), h = sz_fixed(16)}) {sprite_el(warn_icon)}
						spacer(SP3, 1)
					} else {
						bmp_el(.Warn, COL_GOLD, 7, WH)
						spacer(SP3 + SP2, 1)
					}
					label(l, COL_TEXT)
				}
				if c.warn_tip != "" && hover_el(row) {
					a, _ := element_rect(row)
					tip_begin(a)
					tip_text(c.warn_tip)
				}
				spacer(1, SP2)
			}
			if c.input {
				spacer(1, SP2)
				text_field("confirm.name", &app.rename, "", app.fresh_dialog)
				app.fresh_dialog = false
				spacer(1, SP2)
			}
			if c.check_label != "" {
				spacer(1, SP2)
				e, hot := check_el("confirm.check", c.check_label, &c.check)
				if hot && c.check_tip != "" {
					a, _ := element_rect(e)
					tip_begin(a)
					tip_text(c.check_tip)
				}
			}
			spacer(1, c.check_label != "" ? SP3 + SP3 - SP2 : SP3)
			valid := !c.input || valid_name(field_str(&app.rename))
			if box(ID_ANON, {w = sz_grow(f32(cwid + 2 + okw)), h = sz_fixed(BTN_H), gap = SP3, ax = .Right}) {
				if button_el("confirm.cancel", cancel_label, cwid, .Default) {
					if c.notice {
						app.settings.cloud_warned = true
						persist_settings(app)
					}
					close = true
				}
				if button_el("confirm.ok", c.ok, okw, c.danger ? .Danger : .Primary, valid) {submit = true}
			}
		}
	}
	if submit {
		act = c.action
		act.reset = c.check
		if c.input {act.name = strings.clone(field_str(&app.rename), context.temp_allocator)}
		close = true
	}
	// Cancel is the default.
	if .Escape in gin.keys {close = true}
	if .Enter in gin.keys {
		if c.input && valid_name(field_str(&app.rename)) {
			act = c.action
			act.name = strings.clone(field_str(&app.rename), context.temp_allocator)
		}
		close = true
	}
	dlg_shown = !close
	if close {
		app.confirm = nil
		gui.focus = 0
	}
	return
}

// ---- "More" popup (above the More button) ----

// Set by the detail pane every frame its More button is drawn.
more: struct {
	valid:  bool,
	anchor: Rect,
	act:    Action, // Delete for the selected entry
}

more_popup :: proc(app: ^App) -> (act: Action) {
	if !app.more_open {return}
	if !more.valid || app.confirm != nil || .Escape in gin.keys {
		app.more_open = false
		return
	}
	pw, ph := btn_w("Delete") + 2 * SP3, BTN_H + 2 * SP3
	bd := eid("more.backdrop")
	if box(bd, {w = sz_fixed(gui.w), h = sz_fixed(gui.h), float = {to = .Root, z = Z_MORE}}) {}
	if interact(bd).pressed {app.more_open = false}
	pos := [2]f32{f32(more.anchor.x + more.anchor.w - pw), f32(more.anchor.y - ph - SP2)}
	pop := Box {
		w     = sz_fixed(pw),
		h     = sz_fixed(ph),
		pad   = pad_all(SP3),
		float = {to = .Root, z = Z_MORE + 1, offset = pos},
		paint = {kind = .Shape, shape = .Panel, c0 = COL_WHITE},
	}
	if box(eid("more"), pop) {
		if button_el("more.delete", "Delete", pw - 2 * SP3, .Danger) {
			act = more.act
			app.more_open = false
		}
	}
	return
}
