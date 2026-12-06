package main

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:unicode/utf8"

// Clay widgets: button, check box, text field. Looks follow Noita's UI.

// ---- text field editing (pure) ----

fld_prev :: proc(f: ^Field, i: int) -> int {
	j := i - 1
	for j > 0 && (f.buf[j] & 0xC0) == 0x80 {j -= 1}
	return max(j, 0)
}

fld_next :: proc(f: ^Field, i: int) -> int {
	j := i + 1
	for j < f.len && (f.buf[j] & 0xC0) == 0x80 {j += 1}
	return min(j, f.len)
}

// Inserts at the caret; false when it doesn't fit.
fld_insert :: proc(f: ^Field, s: string) -> bool {
	n := len(s)
	if n == 0 {return true}
	if f.len + n > len(f.buf) {return false}
	f.caret = clamp(f.caret, 0, f.len)
	copy(f.buf[f.caret + n:f.len + n], f.buf[f.caret:f.len])
	copy(f.buf[f.caret:], s)
	f.len += n
	f.caret += n
	return true
}

fld_backspace :: proc(f: ^Field) -> bool {
	f.caret = clamp(f.caret, 0, f.len)
	if f.caret == 0 {return false}
	p := fld_prev(f, f.caret)
	copy(f.buf[p:], f.buf[f.caret:f.len])
	f.len -= f.caret - p
	f.caret = p
	return true
}

fld_delete :: proc(f: ^Field) -> bool {
	f.caret = clamp(f.caret, 0, f.len)
	if f.caret >= f.len {return false}
	n := fld_next(f, f.caret)
	copy(f.buf[f.caret:], f.buf[n:f.len])
	f.len -= n - f.caret
	return true
}

// Typed text (control bytes and invalid UTF-8 dropped), then the edit keys.
fld_apply :: proc(f: ^Field, text: string, keys: bit_set[Gkey]) {
	f.caret = clamp(f.caret, 0, f.len)
	if len(text) > 0 && utf8.valid_string(text) {
		clean := true
		for b in transmute([]u8)text {if b < 32 || b == 127 {clean = false}}
		if clean {fld_insert(f, text)}
	}
	if .Backspace in keys {fld_backspace(f)}
	if .Delete in keys {fld_delete(f)}
	if .Left in keys && f.caret > 0 {f.caret = fld_prev(f, f.caret)}
	if .Right in keys && f.caret < f.len {f.caret = fld_next(f, f.caret)}
	if .Home in keys {f.caret = 0}
	if .End in keys {f.caret = f.len}
}

// Byte offset nearest to `x` units from the text origin.
caret_from_x :: proc(s: string, x: i32) -> int {
	if x <= 0 {return 0}
	pen: i32
	for r, i in s {
		w := text_w(.Text, s[i:i + utf8.rune_size(r)])
		if 2 * x < 2 * pen + w {return i}
		pen += w
	}
	return len(s)
}

// Horizontal scroll (units) that keeps a caret at `cx` visible in a field of width `w`.
field_scroll :: proc(cx, w: i32) -> i32 {return max(cx + 1 + 2 * INPUT_PAD - w, 0)}

// ---- widgets ----

// Text button of `w` units; `name` is its element id.
button_el :: proc(name, text: string, w: i32, style := Btn.Normal, enabled := true) -> bool {
	e := eid(name)
	it := interact(e, enabled)
	fill, line, tc := btn_style(style, it.hot, it.held, enabled)
	if box(e, {w = sz_fixed(w), h = sz_fixed(BTN_H), ax = .Center, ay = .Center, paint = {kind = .Boxed, shape = .Box, c0 = fill, c1 = line}}) {
		label(text, tc)
	}
	return it.clicked
}

// Check box with a label (`off_label` while off). Returns whether the pointer is over it.
check_el :: proc(name, text: string, v: ^bool, off_label := "") -> (e: Id, hot: bool) {
	e = eid(name)
	it := interact(e)
	if it.clicked {v^ = !v^}
	text := text
	if off_label != "" && !v^ {text = off_label}
	if box(e, {h = sz_fixed(BTN_H), gap = SP4, ay = .Center}) {
		if box(ID_ANON, {w = sz_fixed(11), h = sz_fixed(11), paint = {kind = .Boxed, shape = .Box, c0 = {0, 0, 0, 153}, c1 = it.hot ? COL_GRAY_HOT : COL_GRAY_LINE}}) {
			if v^ {bmp_el(.Check, COL_GOLD, 11, 11)}
		}
		label(text, it.hot ? COL_WHITE : COL_TEXT)
	}
	return e, it.hot
}

// Radio option: ring (dot while `on`) and label; returns its click. Hover like the check box.
radio_el :: proc(name, text: string, on: bool, enabled := true) -> bool {
	e := eid(name)
	it := interact(e, enabled)
	line := !enabled ? COL_DISABLED : it.hot ? COL_GRAY_HOT : COL_GRAY_LINE
	if box(e, {h = sz_fixed(BTN_H), gap = SP4, ay = .Center}) {
		if box(ID_ANON, {w = sz_fixed(9), h = sz_fixed(9), ax = .Center, ay = .Center, paint = {kind = .Bmp, bmp = .Radio, c0 = line}}) {
			if on {bmp_el(.Radio_Dot, enabled ? COL_GOLD : COL_DISABLED)}
		}
		label(text, !enabled ? COL_DISABLED : it.hot ? COL_WHITE : COL_TEXT)
	}
	return it.clicked
}

radio_w :: proc(text: string) -> i32 {return 9 + SP4 + tw(text)}

// The one text input (frame, padding, caret, dimmed hint while empty). `focus` takes focus once.
// Disabled: no input, drawn dim.
text_field :: proc(name: string, f: ^Field, hint: string, focus := false, enabled := true) {
	e := eid(name)
	it := interact(e, enabled)
	if !enabled && gui.focus == e.id {gui.focus = 0}
	if focus && enabled {gui.focus = e.id}
	r, found := element_rect(e)
	s := string(f.buf[:f.len])
	if it.pressed {
		gui.focus = e.id
		if found {f.caret = caret_from_x(s, gin.pointer.x - r.x - INPUT_PAD + field_scroll(text_w(.Text, s[:clamp(f.caret, 0, f.len)]), r.w))}
	}
	if gui.blur_from == e.id && gui.focus != e.id {fld_apply(f, gin_string(), gin.keys)} // the blur frame's input still lands
	focused := gui.focus == e.id
	if focused && (gui.blur_from == 0 || gui.blur_from == e.id) {fld_apply(f, gin_string(), gin.keys)}
	f.caret = clamp(f.caret, 0, f.len)
	s = string(f.buf[:f.len])
	line := !enabled ? COL_DISABLED : focused ? COL_GOLD_LINE : it.hot ? COL_GRAY_HOT : COL_GRAY_LINE
	tc := enabled ? COL_TEXT : COL_DISABLED
	pre := s[:f.caret]
	scroll := focused && found ? field_scroll(text_w(.Text, pre), r.w) : 0
	if box(e, {w = sz_grow(), h = sz_fixed(BTN_H), pad = {INPUT_PAD, INPUT_PAD, 0, 0}, ay = .Center, clip_x = true, child_offset = {f32(-scroll), 0}, paint = {kind = .Boxed, shape = .Box, c0 = {0, 0, 0, 153}, c1 = line}}) {
		if focused {
			label(pre, tc)
			if box(ID_ANON, {w = sz_fixed(1), h = sz_fixed(LINE_H), bg = COL_TEXT}) {}
			label(s[f.caret:], tc)
		} else if f.len > 0 {
			label(s, tc)
		}
		if f.len == 0 && !focused {label(fit(hint, (found ? r.w : 1000) - 2 * INPUT_PAD), COL_DISABLED)}
	}
}

// Square icon button; `name` is its id, its harness name and its tooltip.
icon_el :: proc(name: string, b: Bmp, style := Btn.Normal, enabled := true, on := false) -> bool {
	e := eid(name)
	it := interact(e, enabled)
	fill, line, tc := btn_style(style, it.hot, it.held, enabled)
	if on && enabled {line, tc = COL_GOLD_LINE, COL_GOLD}
	if box(e, {w = sz_fixed(BTN_H), h = sz_fixed(BTN_H), ax = .Center, ay = .Center, paint = {kind = .Boxed, shape = .Box, c0 = fill, c1 = line}}) {
		bmp_el(b, tc)
	}
	when HARNESS {if r, ok := element_rect(e); ok {hname(name, r)}}
	if hover_el(e) {tip_begin(); tip_text(name)}
	return it.clicked
}

// Drag-number field (`step` per unit dragged); shift+click edits it as text (Enter or click away commits).
num_edit: u32

number_field :: proc(name: string, v: ^f32, w: i32, step: f32, edit: ^Field) {
	e := eid(name)
	if box(ID_ANON, {w = sz_fixed(w), h = sz_fixed(BTN_H)}) {
		if num_edit == e.id {
			text_field(name, edit, "")
			enter := .Enter in gin.keys
			if enter || gui.focus != e.id {
				if f, ok := strconv.parse_f32(field_str(edit)); ok {v^ = f}
				num_edit = 0
				if enter {gui.focus = 0}
			}
			return
		}
		it := interact(e)
		if it.pressed && gin.shift {
			field_set(edit, fmt.tprintf("%.2f", v^))
			num_edit, gui.focus = e.id, e.id
		} else if it.held && !gin.shift {
			v^ += f32(gin.pointer.x - gin.prev.x) * step
		}
		line := it.hot ? COL_GRAY_HOT : COL_GRAY_LINE
		if box(e, {w = sz_grow(), h = sz_fixed(BTN_H), ax = .Center, ay = .Center, paint = {kind = .Boxed, shape = .Box, c0 = {0, 0, 0, 153}, c1 = line}}) {
			label(fmt.tprintf("%.2f", v^), COL_TEXT)
		}
	}
}

// ---- scrolling ----

// Offsets (units) of the scroll views, kept while they're not shown.
Scroll :: struct {
	id:     u32,
	y:      i32,
	bottom: bool, // go to the end once the content is known
}

scrolls: [16]Scroll

SB_W :: 4 // scrollbar width
SB_MIN :: 8 // shortest thumb

scroll_state :: proc(e: Id) -> ^Scroll {
	for &s in scrolls {if s.id == e.id {return &s}}
	for &s in scrolls {if s.id == 0 {s.id = e.id; return &s}}
	return &scrolls[0]
}

// Content (eid(name, 1)) is taller than the view (eid(name)), from the last layout.
scroll_extent :: proc(name: string) -> (view, content: i32, found: bool) {
	v, vok := element_rect(eid(name))
	c, cok := element_rect(eid(name, 1))
	return v.h, c.h, vok && cok && v.h > 0
}

scroll_bottom :: proc(name: string) {scroll_state(eid(name)).bottom = true}

// Keeps `r` (a row's last-frame rect) inside the view.
scroll_reveal :: proc(name: string, r: Rect) {
	v, ok := element_rect(eid(name))
	if !ok {return}
	s := scroll_state(eid(name))
	if r.y < v.y {s.y -= v.y - r.y} else if r.y + r.h > v.y + v.h {s.y += r.y + r.h - v.y - v.h}
}

// Clipped column (`content` is its box) with wheel scrolling and a 4 unit bar to its right once
// the content overflows. `bar_gap` extra right padding while the bar shows. Use: `if scroll_view(...) { rows }`.
@(deferred_in = scroll_end)
scroll_view :: proc(name: string, content: Box, bar_gap: u16 = 0) -> bool {
	e := eid(name)
	s := scroll_state(e)
	view, cont, found := scroll_extent(name)
	maxy := max(cont - view, 0)
	bar := found && cont > view
	if found {
		if gin.wheel != 0 && hover_el(e) {s.y -= i32(math.round(gin.wheel * 12))}
		bid := eid(name, 2)
		if it := interact(bid, bar); it.held && view > 0 {s.y += (gin.pointer.y - gin.prev.y) * cont / view}
		if s.bottom {s.y, s.bottom = maxy, false}
		s.y = clamp(s.y, 0, maxy)
	}
	box_open(ID_ANON, {w = sz_grow(), h = sz_grow()})
	box_open(e, {w = sz_grow(), h = sz_grow(), clip_x = true, clip_y = true, child_offset = {0, f32(-s.y)}})
	c := content
	if bar {c.pad.r += bar_gap}
	c.dir = .Column
	box_open(eid(name, 1), c)
	return true
}

scroll_end :: proc(name: string, _: Box, _: u16) {
	box_close() // content
	box_close() // view
	view, cont, found := scroll_extent(name)
	if found && cont > view {
		s := scroll_state(eid(name))
		maxy := cont - view
		th := max(i32(SB_MIN), view * view / cont)
		ty := s.y * (view - th) / maxy
		if box(eid(name, 2), {w = sz_fixed(SB_W), h = sz_grow(), bg = {0, 0, 0, 120}}) {
			if box(ID_ANON, {w = sz_grow(), h = sz_grow(), dir = .Column}) {
				if box(ID_ANON, {w = sz_grow(), h = sz_fixed(ty)}) {}
				if box(ID_ANON, {w = sz_grow(), h = sz_fixed(th), bg = COL_SCROLL}) {}
			}
		}
	}
	box_close() // outer
}
