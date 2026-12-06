package main

import "core:math"
import clay "../vendor/clay-odin"
import rl "vendor:raylib"

// Custom elements carry `rawptr(index + 1)` into a per-frame table; the renderer draws them with
// the pixel routines of pixel.odin into the element's rect (units).

Paint_Kind :: enum u8 {
	None,
	Shape, // shape(s, c0)
	Boxed, // shape(s) filled c0, then the line shape in c1
	Bmp, // bitmap centred in the rect, c0
	Sprite, // Noita sprite (index) at the rect's top-left, 1:1, tinted c0
	Outline, // 1px square outline, c0
	Row, // list row: fill c0, 2px shade strip c1, 1px outline c2 (if alpha)
	Slot, // slot cell (18x18 body): `gold` frame, bg sprite `bg`, icon sprite `sprite` (-1: dots); `hot` adds the hover frame
	Perk, // 16x16 perk: sprite (-1: dots), count `text` bottom right, `hot` adds an outline
}

Paint :: struct {
	kind:   Paint_Kind,
	shape:  Shape,
	bmp:    Bmp,
	sprite: int,
	bg:     int,
	gold:   bool,
	hot:    bool,
	text:   string,
	c0, c1, c2: Color,
}

PAINT_MAX :: 512

paint_tab: [PAINT_MAX]Paint
paint_n: int

paints_reset :: proc() {paint_n = 0}

paint_add :: proc(p: Paint) -> rawptr {
	if paint_n >= PAINT_MAX {return nil}
	paint_tab[paint_n] = p
	paint_n += 1
	return rawptr(uintptr(paint_n))
}

paint_draw :: proc(ref: rawptr, r: Rect) {
	i := int(uintptr(ref)) - 1
	if i < 0 || i >= paint_n {return}
	p := paint_tab[i]
	switch p.kind {
	case .None:
	case .Shape: draw_shape(p.shape, r, p.c0)
	case .Boxed:
		draw_shape(p.shape, r, p.c0)
		draw_shape(Shape(int(p.shape) + 1), r, p.c1)
	case .Bmp: draw_bmp(p.bmp, r, p.c0)
	case .Sprite:
		sprite_at(p.sprite, r.x, r.y, p.c0)
	case .Outline: outline_gl(r, p.c0)
	case .Row:
		rl.DrawRectangleRec(urect(r), to_rl_color(p.c0))
		rl.DrawRectangleRec(ufr(r.x, r.y + r.h - 2, r.w, 2), to_rl_color(p.c1))
		if p.c2.a > 0 {outline_gl(r, p.c2)}
	case .Slot:
		draw_shape(p.gold ? .Slot_Gold : .Slot, r, COL_WHITE)
		if p.bg >= 0 {sprite_at(p.bg, r.x - 1, r.y - 1)}
		icon :: proc(p: Paint, r: Rect, c: Color) {
			if p.sprite >= 0 {sprite_at(p.sprite, r.x + 1, r.y + 1)} else {draw_bmp(.Unknown, r, c)}
		}
		icon(p, r, COL_DIM)
		if p.hot {
			draw_shape(.Slot_Hover, r, COL_WHITE)
			icon(p, r, COL_TEXT)
		}
	case .Perk:
		if p.sprite >= 0 {sprite_at(p.sprite, r.x, r.y)} else {draw_bmp(.Unknown, r, COL_DIM)}
		if p.text != "" {
			x := r.x + 16 - text_w(.Num, p.text)
			y := noita_fonts ? r.y + 10 : r.y + 17 - LINE_H
			draw_text(.Num, p.text, x, y, COL_WHITE)
			when HARNESS {harness_text_at(p.text, {x, y, text_w(.Num, p.text), LINE_H}, COL_WHITE)}
		}
		if p.hot {outline_gl({r.x - 1, r.y - 1, 18, 18}, COL_GOLD_LINE)}
	}
}

sprite_at :: proc(i: int, x, y: i32, tint := COL_WHITE) {
	t := sprite_texs[i]
	rl.DrawTexturePro(t, {0, 0, f32(t.width), f32(t.height)}, ufr(x, y, t.width, t.height), {}, 0, to_rl_color(tint))
}

// Noita sprite at its natural size; false if unavailable.
sprite_el :: proc(path: string, tint := COL_WHITE) -> bool {
	i := sprite_idx(path)
	if i < 0 {return false}
	w, h := sprite_size(i)
	if box(ID_ANON, {w = sz_fixed(w), h = sz_fixed(h), paint = {kind = .Sprite, sprite = i, c0 = tint}}) {}
	return true
}

// Code-drawn icon in a `w` x `h` box (0 = its natural size).
bmp_el :: proc(b: Bmp, c: Color, w := i32(0), h := i32(0)) {
	bw, bh := bmp_size(b)
	if box(ID_ANON, {w = sz_fixed(w > 0 ? w : bw), h = sz_fixed(h > 0 ? h : bh), paint = {kind = .Bmp, bmp = b, c0 = c}}) {}
}

color_u8 :: proc(c: clay.Color) -> Color {
	f :: proc(v: f32) -> u8 {return u8(clamp(v + 0.5, 0, 255))}
	return {f(c[0]), f(c[1]), f(c[2]), f(c[3])}
}

// Clip stack depth; deeper scissors keep the parent's.
CLIP_DEPTH :: 16

clip_intersect :: proc(a, b: Rect) -> Rect {
	x0, y0 := max(a.x, b.x), max(a.y, b.y)
	x1, y1 := min(a.x + a.w, b.x + b.w), min(a.y + a.h, b.y + b.h)
	return {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

// Whole-pixel scissor for a unit rect.
set_scissor :: proc(r: Rect) {
	rl.EndScissorMode()
	u := urect(r)
	rl.BeginScissorMode(i32(math.round(u.x)), i32(math.round(u.y)), i32(math.round(u.width)), i32(math.round(u.height)))
}

// Draws Clay's commands on top of whatever is already in the frame.
gui_render :: proc(cmds: []clay.RenderCommand) {
	full := Rect{0, 0, gui.w, gui.h}
	stack: [CLIP_DEPTH]Rect
	depth := 0
	set_scissor(full)
	defer set_scissor(full)
	for &c in cmds {
		r := rect_units(c.boundingBox)
		#partial switch c.commandType {
		case .Rectangle:
			d := c.renderData.rectangle
			if d.backgroundColor[3] > 0 && r.w > 0 && r.h > 0 {
				rl.DrawRectangleRec(urect(r), to_rl_color(color_u8(d.backgroundColor)))
			}
		case .Border:
			d := c.renderData.border
			col := to_rl_color(color_u8(d.color))
			w := i32(d.width.left)
			if w > 0 && d.color[3] > 0 {
				rl.DrawRectangleRec(urect({r.x, r.y, w, r.h}), col)
				rl.DrawRectangleRec(urect({r.x + r.w - w, r.y, w, r.h}), col)
				rl.DrawRectangleRec(urect({r.x + w, r.y, r.w - 2 * w, w}), col)
				rl.DrawRectangleRec(urect({r.x + w, r.y + r.h - w, r.w - 2 * w, w}), col)
			}
		case .Text:
			d := c.renderData.text
			if d.stringContents.length <= 0 {continue}
			s := string(([^]u8)(d.stringContents.chars)[:d.stringContents.length])
			f := d.fontId < u16(len(Face)) ? Face(d.fontId) : Face.Text
			col := color_u8(d.textColor)
			cur := depth > 0 ? stack[min(depth, CLIP_DEPTH) - 1] : full
			if clip_intersect(r, cur).w <= 0 || clip_intersect(r, cur).h <= 0 {continue} // scrolled out
			draw_text(f, s, r.x, r.y, col)
			when HARNESS {harness_text_at(s, {r.x, r.y, text_w(f, s), LINE_H}, col)}
		case .Custom:
			paint_draw(c.renderData.custom.customData, r)
		case .ScissorStart:
			parent := depth > 0 ? stack[min(depth, CLIP_DEPTH) - 1] : full
			cur := clip_intersect(r, parent)
			if depth < CLIP_DEPTH {
				stack[depth] = cur
				set_scissor(cur)
			}
			depth += 1
		case .ScissorEnd:
			if depth > 0 {
				depth -= 1
				if depth < CLIP_DEPTH {set_scissor(depth > 0 ? stack[depth - 1] : full)}
			}
		}
	}
}
