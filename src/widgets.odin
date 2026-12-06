package main

import "core:unicode/utf8"

// Clay widgets: button, check box, text field. Looks match the old microui ones.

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

// The one text input (frame, padding, caret, dimmed hint while empty). `focus` takes focus once.
text_field :: proc(name: string, f: ^Field, hint: string, focus := false) {
	e := eid(name)
	it := interact(e)
	if focus {gui.focus = e.id}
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
	line := focused ? COL_GOLD_LINE : it.hot ? COL_GRAY_HOT : COL_GRAY_LINE
	pre := s[:f.caret]
	scroll := focused && found ? field_scroll(text_w(.Text, pre), r.w) : 0
	if box(e, {w = sz_grow(), h = sz_fixed(BTN_H), pad = {INPUT_PAD, INPUT_PAD, 0, 0}, ay = .Center, clip_x = true, child_offset = {f32(-scroll), 0}, paint = {kind = .Boxed, shape = .Box, c0 = {0, 0, 0, 153}, c1 = line}}) {
		if focused {
			label(pre, COL_TEXT)
			if box(ID_ANON, {w = sz_fixed(1), h = sz_fixed(LINE_H), bg = COL_TEXT}) {}
			label(s[f.caret:], COL_TEXT)
		} else if f.len > 0 {
			label(s, COL_TEXT)
		}
		if f.len == 0 && !focused {label(fit(hint, (found ? r.w : 1000) - 2 * INPUT_PAD), COL_DISABLED)}
	}
}
