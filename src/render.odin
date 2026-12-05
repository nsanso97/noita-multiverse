package main

import "core:math"
import "core:strings"
import "core:unicode/utf8"
import mu "vendor:microui"
import rl "vendor:raylib"

// raylib (WINDOW_HIGHDPI) maps its units to physical px by os_scale; microui units map to raylib units by
// k = ui_scale / os_scale, which is 1 unless the user overrides the scale.
FONT_TTF :: #load("../assets/OpenSans-Regular.ttf")
FONT_SIZE :: 16

atlas: rl.Texture2D // icons only
font: rl.Font
os_scale: f32 = 1
ui_scale: f32 = 1
k: f32 = 1

ui_init :: proc(ctx: ^mu.Context) {
	mu.init(ctx, set_clipboard, get_clipboard)
	ctx.text_width = text_width
	ctx.text_height = proc(_: mu.Font) -> i32 {return FONT_SIZE}

	pixels := make([][4]u8, mu.DEFAULT_ATLAS_WIDTH * mu.DEFAULT_ATLAS_HEIGHT)
	defer delete(pixels)
	for a, i in mu.default_atlas_alpha {pixels[i] = {255, 255, 255, a}}
	img := rl.Image {
		data    = raw_data(pixels),
		width   = mu.DEFAULT_ATLAS_WIDTH,
		height  = mu.DEFAULT_ATLAS_HEIGHT,
		mipmaps = 1,
		format  = .UNCOMPRESSED_R8G8B8A8,
	}
	atlas = rl.LoadTextureFromImage(img)
	rl.SetTextureFilter(atlas, .BILINEAR)
}

update_scale :: proc(override: f32) {
	o := rl.GetWindowScaleDPI().x
	s := clamp(override > 0 ? override : o, 0.5, 4)
	if font.texture.id != 0 && o == os_scale && abs(s - ui_scale) < 0.01 {return}
	old_k := k
	os_scale, ui_scale, k = o, s, s / o
	load_font()
	if r := k / old_k; abs(r - 1) > 0.01 && !rl.IsWindowMaximized() && !rl.IsWindowFullscreen() {
		rl.SetWindowSize(i32(f32(rl.GetScreenWidth()) * r), i32(f32(rl.GetScreenHeight()) * r))
	}
}

// Rasterized at physical size, drawn 1 texel per pixel.
load_font :: proc() {
	if font.texture.id != 0 {rl.UnloadFont(font)}
	cps: [95 + 96]rune
	n := 0
	for r in rune(32) ..= 126 {cps[n] = r; n += 1}
	for r in rune(160) ..= 255 {cps[n] = r; n += 1}
	data := FONT_TTF
	size := i32(math.round(FONT_SIZE * ui_scale))
	font = rl.LoadFontFromMemory(".ttf", raw_data(data), i32(len(data)), size, raw_data(cps[:]), i32(n))
	rl.SetTextureFilter(font.texture, .BILINEAR)
}

// Physical px.
glyph_advance :: proc(r: rune) -> f32 {
	if r < ' ' {return 0}
	i := rl.GetGlyphIndex(font, r)
	if a := font.glyphs[i].advanceX; a != 0 {return f32(a)}
	return font.recs[i].width
}

text_width :: proc(_: mu.Font, s: string) -> i32 {
	w: f32
	for r in s {w += glyph_advance(r)}
	return i32(math.ceil(w / ui_scale))
}

// Window size in microui units.
ui_size :: proc() -> (w, h: i32) {
	return i32(f32(rl.GetScreenWidth()) / k), i32(f32(rl.GetScreenHeight()) / k)
}

px :: proc(v: i32) -> i32 {return i32(math.round(f32(v) * k))}

// Edges rounded separately so adjacent rects don't gap.
px_rect :: proc(r: mu.Rect) -> (x, y, w, h: i32) {
	x, y = px(r.x), px(r.y)
	return x, y, px(r.x + r.w) - x, px(r.y + r.h) - y
}

// Snap to a physical pixel.
snap :: proc(v: f32) -> f32 {return math.round(v * os_scale) / os_scale}

set_clipboard :: proc(_: rawptr, text: string) -> bool {
	rl.SetClipboardText(strings.clone_to_cstring(text, context.temp_allocator))
	return true
}

get_clipboard :: proc(_: rawptr) -> (string, bool) {
	c := rl.GetClipboardText()
	return string(c), c != nil
}

KEYS := [?]struct {
	rl: rl.KeyboardKey,
	mu: mu.Key,
} {
	{.LEFT_SHIFT, .SHIFT},
	{.RIGHT_SHIFT, .SHIFT},
	{.LEFT_CONTROL, .CTRL},
	{.RIGHT_CONTROL, .CTRL},
	{.LEFT_ALT, .ALT},
	{.RIGHT_ALT, .ALT},
	{.BACKSPACE, .BACKSPACE},
	{.DELETE, .DELETE},
	{.ENTER, .RETURN},
	{.KP_ENTER, .RETURN},
	{.LEFT, .LEFT},
	{.RIGHT, .RIGHT},
	{.HOME, .HOME},
	{.END, .END},
	{.A, .A},
	{.X, .X},
	{.C, .C},
	{.V, .V},
}

ui_input :: proc(ctx: ^mu.Context) {
	when HARNESS {harness_input(ctx); return}
	mp := rl.GetMousePosition()
	mx, my := i32(mp.x / k), i32(mp.y / k)
	mu.input_mouse_move(ctx, mx, my)
	if w := rl.GetMouseWheelMove(); w != 0 {mu.input_scroll(ctx, 0, i32(w * -30))}
	buttons := [?]struct {
		rl: rl.MouseButton,
		mu: mu.Mouse,
	}{{.LEFT, .LEFT}, {.RIGHT, .RIGHT}, {.MIDDLE, .MIDDLE}}
	for b in buttons {
		if rl.IsMouseButtonPressed(b.rl) {mu.input_mouse_down(ctx, mx, my, b.mu)}
		if rl.IsMouseButtonReleased(b.rl) {mu.input_mouse_up(ctx, mx, my, b.mu)}
	}
	for k in KEYS {
		if rl.IsKeyPressed(k.rl) || rl.IsKeyPressedRepeat(k.rl) {mu.input_key_down(ctx, k.mu)}
		if rl.IsKeyReleased(k.rl) {mu.input_key_up(ctx, k.mu)}
	}
	buf: [512]u8
	n := 0
	for r := rl.GetCharPressed(); r != 0 && n < len(buf) - 4; r = rl.GetCharPressed() {
		bytes, w := utf8.encode_rune(r)
		copy(buf[n:], bytes[:w])
		n += w
	}
	if n > 0 {mu.input_text(ctx, string(buf[:n]))}
}

to_rl_color :: proc(c: mu.Color) -> rl.Color {return {c.r, c.g, c.b, c.a}}

ui_render :: proc(ctx: ^mu.Context) {
	when HARNESS {harness_begin_render()}
	rl.BeginDrawing()
	defer rl.EndDrawing()
	rl.ClearBackground(to_rl_color(ctx.style.colors[.WINDOW_BG]))
	rl.BeginScissorMode(0, 0, rl.GetScreenWidth(), rl.GetScreenHeight())
	defer rl.EndScissorMode()

	cmd: ^mu.Command
	for variant in mu.next_command_iterator(ctx, &cmd) {
		switch c in variant {
		case ^mu.Command_Text:
			when HARNESS {harness_text(c)}
			x, y := snap(f32(px(c.pos.x))), snap(f32(px(c.pos.y)))
			for r in c.str {
				if r < ' ' {continue} // mu.text leaves the '\n' on each line
				rl.DrawTextCodepoint(font, r, {x, y}, f32(font.baseSize) / os_scale, to_rl_color(c.color))
				x += glyph_advance(r) / os_scale
			}
		case ^mu.Command_Rect:
			x, y, w, h := px_rect(c.rect)
			rl.DrawRectangle(x, y, w, h, to_rl_color(c.color))
		case ^mu.Command_Icon:
			src := mu.default_atlas[int(c.id)]
			x, y, w, h := px_rect(c.rect)
			sw, sh := f32(src.w) * k, f32(src.h) * k
			dst := rl.Rectangle{snap(f32(x) + (f32(w) - sw) / 2), snap(f32(y) + (f32(h) - sh) / 2), sw, sh}
			rl.DrawTexturePro(atlas, rect_f(src), dst, {}, 0, to_rl_color(c.color))
		case ^mu.Command_Clip:
			rl.EndScissorMode()
			x, y, w, h := px_rect(c.rect)
			rl.BeginScissorMode(x, y, w, h)
		case ^mu.Command_Jump:
			unreachable()
		}
	}
}

rect_f :: proc(r: mu.Rect) -> rl.Rectangle {return {f32(r.x), f32(r.y), f32(r.w), f32(r.h)}}
