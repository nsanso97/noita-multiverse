package main

import "core:strings"
import "core:unicode/utf8"
import mu "vendor:microui"
import rl "vendor:raylib"

atlas: rl.Texture2D

ui_init :: proc(ctx: ^mu.Context) {
	mu.init(ctx, set_clipboard, get_clipboard)
	ctx.text_width = mu.default_atlas_text_width
	ctx.text_height = mu.default_atlas_text_height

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
}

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
	mp := rl.GetMousePosition()
	mx, my := i32(mp.x), i32(mp.y)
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
	rl.BeginDrawing()
	defer rl.EndDrawing()
	rl.ClearBackground(to_rl_color(ctx.style.colors[.WINDOW_BG]))
	rl.BeginScissorMode(0, 0, rl.GetScreenWidth(), rl.GetScreenHeight())
	defer rl.EndScissorMode()

	cmd: ^mu.Command
	for variant in mu.next_command_iterator(ctx, &cmd) {
		switch c in variant {
		case ^mu.Command_Text:
			x := f32(c.pos.x)
			for ch in c.str {
				if ch & 0xc0 == 0x80 {continue}
				src := mu.default_atlas[mu.DEFAULT_ATLAS_FONT + min(int(ch), 127)]
				rl.DrawTextureRec(atlas, rect_f(src), {x, f32(c.pos.y)}, to_rl_color(c.color))
				x += f32(src.w)
			}
		case ^mu.Command_Rect:
			rl.DrawRectangle(c.rect.x, c.rect.y, c.rect.w, c.rect.h, to_rl_color(c.color))
		case ^mu.Command_Icon:
			src := mu.default_atlas[int(c.id)]
			x := c.rect.x + (c.rect.w - src.w) / 2
			y := c.rect.y + (c.rect.h - src.h) / 2
			rl.DrawTextureRec(atlas, rect_f(src), {f32(x), f32(y)}, to_rl_color(c.color))
		case ^mu.Command_Clip:
			rl.EndScissorMode()
			rl.BeginScissorMode(c.rect.x, c.rect.y, c.rect.w, c.rect.h)
		case ^mu.Command_Jump:
			unreachable()
		}
	}
}

rect_f :: proc(r: mu.Rect) -> rl.Rectangle {return {f32(r.x), f32(r.y), f32(r.w), f32(r.h)}}
