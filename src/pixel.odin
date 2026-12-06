package main

import "core:strings"
import mu "vendor:microui"
import rl "vendor:raylib"

// Pixel-art drawing on top of microui's Command_Icon: ids below 100 are microui's own icons,
// then shapes (panels, boxes, slots), bitmaps (code-drawn icons) and sprites (Noita PNGs).
// Nolla's art is loaded at runtime from the user's install and never stored in the repo;
// without it every shape falls back to flat rectangles in the same palette.

SHAPE_BASE :: 100
BMP_BASE :: 200
SPRITE_BASE :: 1000

Shape :: enum {
	Panel, // 9piece0: gold frame
	Panel_Gray, // 9piece0_gray
	Info, // inventory/info_box: tooltips
	Slot, // quick_inventory_box; the rect is the 18x18 body
	Slot_Hover,
	Slot_Gold, // hotbar highlight
	Box, // flat 1px box with cut corners, fill
	Box_Line,
}

// Textures of the shapes; id 0 = not available.
Skin :: struct {
	panel, panel_gray, info, slot, slot_hover, slot_gold: rl.Texture2D,
}
skin: Skin
ui_gd: ^Game_Data
sprite_texs: [dynamic]rl.Texture2D
sprite_index: map[string]int

// (Re)load everything that comes from the Noita install. Call on the UI thread.
assets_load :: proc(gd: ^Game_Data, install, font: string) {
	for t in sprite_texs {rl.UnloadTexture(t)}
	clear(&sprite_texs)
	clear(&sprite_index)
	for t in ([]rl.Texture2D{skin.panel, skin.panel_gray, skin.info, skin.slot, skin.slot_hover, skin.slot_gold}) {
		if t.id != 0 {rl.UnloadTexture(t)}
	}
	skin = {}
	ui_gd = gd
	load_fonts(install, font)
	if gd == nil {return}
	skin.panel = load_wak_tex("data/ui_gfx/decorations/9piece0.png")
	skin.panel_gray = load_wak_tex("data/ui_gfx/decorations/9piece0_gray.png")
	skin.info = load_wak_tex("data/ui_gfx/inventory/info_box.png")
	skin.slot = load_wak_tex("data/ui_gfx/inventory/quick_inventory_box.png")
	skin.slot_hover = load_wak_tex("data/ui_gfx/inventory/quick_inventory_box_hovered.png")
	skin.slot_gold = load_wak_tex("data/ui_gfx/inventory/highlight.png")
}

load_wak_tex :: proc(path: string) -> (t: rl.Texture2D) {
	png := game_data_icon_png(ui_gd, path)
	if png == nil {return}
	img := rl.LoadImageFromMemory(".png", raw_data(png), i32(len(png)))
	if img.data == nil {return}
	t = rl.LoadTextureFromImage(img)
	rl.UnloadImage(img)
	rl.SetTextureFilter(t, .POINT)
	return
}

// Sprite index for a data.wak png path, or -1. Decoded on first use.
sprite_idx :: proc(path: string) -> int {
	if ui_gd == nil || path == "" {return -1}
	if i, ok := sprite_index[path]; ok {return i}
	if sprite_index == nil {sprite_index = make(map[string]int, heap)}
	if sprite_texs == nil {sprite_texs = make([dynamic]rl.Texture2D, heap)}
	idx := -1
	if t := load_wak_tex(path); t.id != 0 {
		append(&sprite_texs, t)
		idx = len(sprite_texs) - 1
	}
	sprite_index[strings.clone(path, heap)] = idx
	return idx
}

sprite_size :: proc(i: int) -> (w, h: i32) {
	if i < 0 {return}
	return sprite_texs[i].width, sprite_texs[i].height
}

// A Noita sprite at 1:1 with its top-left at (x, y); false if it isn't available.
sprite :: proc(ctx: ^mu.Context, path: string, x, y: i32, tint := COL_WHITE) -> bool {
	i := sprite_idx(path)
	if i < 0 {return false}
	w, h := sprite_size(i)
	mu.draw_icon(ctx, mu.Icon(SPRITE_BASE + i), {x, y, w, h}, tint)
	return true
}

// ---- bitmaps: code-drawn icons, '#' = pixel ----

Bmp :: enum {
	Heart,
	Clock,
	Pin,
	Loc,
	Dots,
	Pencil,
	Check,
	Arrow_R,
	Arrow_D,
	Warn,
	Gold,
	X,
	Skull,
}

BMP := [Bmp][]string {
	.Heart   = {".##.##.", "#######", "#######", ".#####.", "..###..", "...#..."},
	.Clock   = {"..###..", ".#.#.#.", "#..#..#", "#..##.#", "#.....#", ".#...#.", "..###.."},
	.Pin     = {".###.", ".###.", ".###.", "#####", "..#..", "..#..", "..#.."},
	.Loc     = {".###.", "#...#", "#.#.#", "#...#", ".#.#.", "..#.."},
	.Dots    = {"##.##.##", "##.##.##"},
	.Pencil  = {".....##", "....###", "...###.", "..###..", ".###...", "##.#...", "##....."},
	.Check   = {"......#", ".....#.", "#...#..", ".#.#...", "..#...."},
	.Arrow_R = {"#...", "##..", "###.", "####", "###.", "##..", "#..."},
	.Arrow_D = {"#######", ".#####.", "..###..", "...#..."},
	.Warn    = {"...#...", "..###..", "..#.#..", ".#.#.#.", ".#.#.#.", "#.....#", "#######"},
	.Gold    = {"..#..", ".###.", "#.#..", ".###.", "..#.#", ".###.", "..#.."},
	.X       = {"#...#", ".#.#.", "..#..", ".#.#.", "#...#"},
	.Skull   = {".#####.", "#######", "#.###.#", "#######", ".#####.", ".#.#.#."},
}

bmp_size :: proc(b: Bmp) -> (w, h: i32) {return i32(len(BMP[b][0])), i32(len(BMP[b]))}

// Drawn centred in the rect.
bmp :: proc(ctx: ^mu.Context, b: Bmp, r: mu.Rect, c: mu.Color) {
	mu.draw_icon(ctx, mu.Icon(BMP_BASE + int(b)), r, c)
}

// At (x, y), natural size.
bmp_at :: proc(ctx: ^mu.Context, b: Bmp, x, y: i32, c: mu.Color) {
	w, h := bmp_size(b)
	bmp(ctx, b, {x, y, w, h}, c)
}

draw_bmp :: proc(b: Bmp, r: mu.Rect, c: mu.Color) {
	w, h := bmp_size(b)
	x0, y0 := r.x + (r.w - w) / 2, r.y + (r.h - h) / 2
	col := to_rl_color(c)
	for row, y in BMP[b] {
		start := -1
		for i in 0 ..= len(row) {
			on := i < len(row) && row[i] == '#'
			if on && start < 0 {start = i}
			if !on && start >= 0 {
				rl.DrawRectangleRec(ufr(x0 + i32(start), y0 + i32(y), i32(i - start), 1), col)
				start = -1
			}
		}
	}
}

// ---- shapes ----

shape :: proc(ctx: ^mu.Context, s: Shape, r: mu.Rect, c := COL_WHITE) {
	mu.draw_icon(ctx, mu.Icon(SHAPE_BASE + int(s)), r, c)
}

// Flat box with cut corners: fill, then a 1px line.
boxed :: proc(ctx: ^mu.Context, s: Shape, r: mu.Rect, fill, line: mu.Color) {
	shape(ctx, s, r, fill)
	shape(ctx, Shape(int(s) + 1), r, line)
}

panel :: proc(ctx: ^mu.Context, s: Shape, r: mu.Rect) {shape(ctx, s, r)}

// 1px outline (square corners).
outline :: proc(ctx: ^mu.Context, r: mu.Rect, c: mu.Color) {
	mu.draw_rect(ctx, {r.x, r.y, r.w, 1}, c)
	mu.draw_rect(ctx, {r.x, r.y + r.h - 1, r.w, 1}, c)
	mu.draw_rect(ctx, {r.x, r.y + 1, 1, r.h - 2}, c)
	mu.draw_rect(ctx, {r.x + r.w - 1, r.y + 1, 1, r.h - 2}, c)
}

draw_icon_cmd :: proc(id: int, r: mu.Rect, c: mu.Color) {
	switch {
	case id >= SPRITE_BASE:
		t := sprite_texs[id - SPRITE_BASE]
		rl.DrawTexturePro(t, {0, 0, f32(t.width), f32(t.height)}, ufr(r.x, r.y, t.width, t.height), {}, 0, to_rl_color(c))
	case id >= BMP_BASE: draw_bmp(Bmp(id - BMP_BASE), r, c)
	case id >= SHAPE_BASE: draw_shape(Shape(id - SHAPE_BASE), r, c)
	case:
		#partial switch mu.Icon(id) {
		case .CHECK: draw_bmp(.Check, r, c)
		case .COLLAPSED: draw_bmp(.Arrow_R, r, c)
		case .EXPANDED: draw_bmp(.Arrow_D, r, c)
		case .CLOSE: draw_bmp(.X, r, c)
		}
	}
}

// 9-slice: `inset` source px per corner; stretched edges.
nine :: proc(t: rl.Texture2D, inset: i32, d: mu.Rect, tint: rl.Color) {
	sw, sh := t.width, t.height
	xs := [4]i32{0, inset, sw - inset, sw}
	ys := [4]i32{0, inset, sh - inset, sh}
	dx := [4]i32{d.x, d.x + inset, d.x + d.w - inset, d.x + d.w}
	dy := [4]i32{d.y, d.y + inset, d.y + d.h - inset, d.y + d.h}
	for j in 0 ..< 3 {
		for i in 0 ..< 3 {
			src := rl.Rectangle{f32(xs[i]), f32(ys[j]), f32(xs[i + 1] - xs[i]), f32(ys[j + 1] - ys[j])}
			rl.DrawTexturePro(t, src, ufr(dx[i], dy[j], dx[i + 1] - dx[i], dy[j + 1] - dy[j]), {}, 0, tint)
		}
	}
}

draw_shape :: proc(s: Shape, r: mu.Rect, c: mu.Color) {
	switch s {
	case .Panel, .Panel_Gray:
		t := s == .Panel ? skin.panel : skin.panel_gray
		if t.id != 0 {
			nine(t, 3, {r.x - 1, r.y - 1, r.w + 2, r.h + 2}, rl.WHITE)
		} else {
			line := s == .Panel ? COL_GOLD_LINE : COL_GRAY_SEL
			draw_box(r, COL_PANEL_FILL, true)
			draw_box(r, line, false)
		}
	case .Info:
		if skin.info.id != 0 {
			rl.DrawRectangleRec(urect(r), {11, 9, 8, 235})
			nine(skin.info, 1, r, rl.WHITE)
		} else {
			draw_box(r, alpha(COL_TIP_FILL, 255), true)
			outline_gl(r, COL_TIP_LINE)
		}
	case .Slot:
		if skin.slot.id != 0 {
			rl.DrawTexturePro(skin.slot, {0, 0, 20, 20}, ufr(r.x - 1, r.y - 1, 20, 20), {}, 0, rl.WHITE)
		} else {
			draw_box(r, COL_SLOT_FILL, true)
			draw_dashed(r)
		}
	case .Slot_Hover:
		if skin.slot_hover.id != 0 {
			rl.DrawTexturePro(skin.slot_hover, {0, 0, 24, 24}, ufr(r.x - 3, r.y - 3, 24, 24), {}, 0, rl.WHITE)
		} else {
			draw_box(r, {157, 141, 114, 255}, true)
			draw_box(r, {206, 194, 167, 255}, false)
		}
	case .Slot_Gold:
		if skin.slot_gold.id != 0 {
			rl.DrawTexturePro(skin.slot_gold, {0, 0, 19, 19}, ufr(r.x, r.y, 19, 19), {}, 0, rl.WHITE)
		} else {
			draw_box(r, COL_GOLD_FILL, true)
			draw_box(r, COL_GOLD_LINE, false)
		}
	case .Box: draw_box(r, c, true)
	case .Box_Line: draw_box(r, c, false)
	}
}

// Rect with the four corner pixels cut; filled or a 1px line.
draw_box :: proc(r: mu.Rect, c: mu.Color, filled: bool) {
	col := to_rl_color(c)
	if filled {
		rl.DrawRectangleRec(ufr(r.x + 1, r.y, r.w - 2, r.h), col)
		rl.DrawRectangleRec(ufr(r.x, r.y + 1, 1, r.h - 2), col)
		rl.DrawRectangleRec(ufr(r.x + r.w - 1, r.y + 1, 1, r.h - 2), col)
		return
	}
	rl.DrawRectangleRec(ufr(r.x + 1, r.y, r.w - 2, 1), col)
	rl.DrawRectangleRec(ufr(r.x + 1, r.y + r.h - 1, r.w - 2, 1), col)
	rl.DrawRectangleRec(ufr(r.x, r.y + 1, 1, r.h - 2), col)
	rl.DrawRectangleRec(ufr(r.x + r.w - 1, r.y + 1, 1, r.h - 2), col)
}

outline_gl :: proc(r: mu.Rect, c: mu.Color) {
	col := to_rl_color(c)
	rl.DrawRectangleRec(ufr(r.x, r.y, r.w, 1), col)
	rl.DrawRectangleRec(ufr(r.x, r.y + r.h - 1, r.w, 1), col)
	rl.DrawRectangleRec(ufr(r.x, r.y + 1, 1, r.h - 2), col)
	rl.DrawRectangleRec(ufr(r.x + r.w - 1, r.y + 1, 1, r.h - 2), col)
}

// Slot border without the texture: dashes every third pixel.
draw_dashed :: proc(r: mu.Rect) {
	line, tick := to_rl_color(COL_SLOT_LINE), to_rl_color(COL_SLOT_TICK)
	for i in 1 ..< r.w - 1 {
		c := i % 3 == 0 ? tick : line
		rl.DrawRectangleRec(ufr(r.x + i, r.y, 1, 1), c)
		rl.DrawRectangleRec(ufr(r.x + i, r.y + r.h - 1, 1, 1), c)
	}
	for i in 1 ..< r.h - 1 {
		c := i % 3 == 0 ? tick : line
		rl.DrawRectangleRec(ufr(r.x, r.y + i, 1, 1), c)
		rl.DrawRectangleRec(ufr(r.x + r.w - 1, r.y + i, 1, 1), c)
	}
}
