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
}

Paint :: struct {
	kind:   Paint_Kind,
	shape:  Shape,
	bmp:    Bmp,
	sprite: int,
	c0, c1: Color,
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
		t := sprite_texs[p.sprite]
		rl.DrawTexturePro(t, {0, 0, f32(t.width), f32(t.height)}, ufr(r.x, r.y, t.width, t.height), {}, 0, to_rl_color(p.c0))
	case .Outline: outline_gl(r, p.c0)
	}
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
