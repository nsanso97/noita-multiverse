package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import clay "../vendor/clay-odin"
import rl "vendor:raylib"

// raylib window calls (SetWindowSize, SetWindowMinSize) are physical px on X11 and Windows: `win_px`. GetScreenWidth is render / os_scale.
// raylib (WINDOW_HIGHDPI) maps its own units to physical px by os_scale, so 1 unit = k raylib units.

Face :: enum {
	Text,
	Num, // font_small_numbers (digits)
}

// The Font setting. Noita's own comes from the install; the rest are embedded.
Font_Id :: enum {
	Noita,
	Departure_Mono,
	Plex_Sans,
}

Font_Def :: struct {
	key, label: string,
	data:       []u8,
	em:         f32, // pixel fonts: native em in px; 0 = sans
	ratio:      f32, // (ascent - descent) / em, what raylib takes as the size
	cap:        f32, // sans: cap height / em
}

FONT_DEFS := [Font_Id]Font_Def {
	.Noita = {"noita", "Noita", nil, 0, 0, 0},
	.Departure_Mono = {"departure-mono", "Departure Mono", #load("../assets/DepartureMono-Regular.otf"), 11, 1.2727, 0},
	.Plex_Sans = {"plex-sans", "IBM Plex Sans", #load("../assets/IBMPlexSans-Regular.ttf"), 0, 1.3, 0.69},
}

FONT_FALLBACK :: Font_Id.Departure_Mono
// Every font gets Noita's 11-unit line and cap middle (font_pixel: caps 6 units, x-height 5).
LINE_UNITS :: 11
NOITA_CAP :: 6.0 // cap height of font_pixel, units
DM_CAP :: 8.0 // cap height of Departure Mono, its pixels
CAP_MID :: 5.0 // middle of the capitals, units from the top of the line

Glyph :: struct {
	sx, sy, w, h, ox, oy, adv: f32, // atlas px; units = value / Pfont.div
}

Pfont :: struct {
	tex:    rl.Texture2D,
	glyphs: map[rune]Glyph,
	shadow: bool, // draw our own 1px shadow (the Noita atlas has it baked in)
	owns:   bool, // tex is ours to unload
	div:    f32, // atlas px per unit: 1 for pixel fonts, S for sans
}

pfonts: [Face]Pfont
noita_fonts: bool // true: Noita's own font is active
os_scale: f32 = 1
ui_scale: f32 = 1
S: i32 = 2
k: f32 = 2

LINE_H: i32 = 11 // line height of the active font, in units
font_install: string
font_key: string // the Font setting
fonts_stale: bool // sans fonts are rasterized per S

// Integer physical px per unit: the scale setting (or the OS scale) times 2, rounded.
scale_factor :: proc(s: f32) -> i32 {return max(i32(math.round(s * 2)), 1)}

// The scale in use: the setting, or 0 = auto: the display's detected scale.
resolve_scale :: proc(setting, detected: f32) -> f32 {
	return clamp(setting > 0 ? setting : detected, 0.5, 4)
}

update_scale :: proc(setting: f32) {
	o := rl.GetWindowScaleDPI().x
	s := resolve_scale(setting, o)
	ns := scale_factor(s)
	if o == os_scale && ns == S && ui_scale == s {return}
	old_s := S
	if ns != S {fonts_stale = true}
	os_scale, ui_scale, S = o, s, ns
	k = f32(S) / o
	if ns != old_s && !rl.IsWindowMaximized() && !rl.IsWindowFullscreen() {
		rl.SetWindowSize(i32(f32(rl.GetRenderWidth()) * f32(ns) / f32(old_s)), i32(f32(rl.GetRenderHeight()) * f32(ns) / f32(old_s)))
	}
}

// raylib's window calls (SetWindowSize, SetWindowMinSize, monitor size) go straight to GLFW, which on X11 and
// Windows counts physical px (GetScreenWidth is render / os_scale, a different unit), so units * S.
win_px :: proc(units: i32) -> i32 {return units * S}

min_applied: [3]i32 // units w, h and k*1000 last applied

// Set the window minimum from the layout; grow the window if it is smaller. First call also picks the first-launch size: 1.5x the minimum.
apply_min_size :: proc(first: bool) {
	w, h := min_ui_size()
	key := [3]i32{w, h, i32(k * 1000)}
	if !first && key == min_applied {return}
	min_applied = key
	rl.SetWindowMinSize(win_px(w), win_px(h))
	sw, sh := rl.GetRenderWidth(), rl.GetRenderHeight()
	nw, nh := max(sw, win_px(w)), max(sh, win_px(h))
	if first {
		nw, nh = win_px(w) * 3 / 2, win_px(h) * 3 / 2
		m := rl.GetCurrentMonitor()
		mw, mh := rl.GetMonitorWidth(m), rl.GetMonitorHeight(m)
		if mw > 0 && mh > 0 {
			nw, nh = min(nw, mw * 9 / 10), min(nh, mh * 9 / 10)
			nw, nh = max(nw, win_px(w)), max(nh, win_px(h)) // the minimum wins over a tiny monitor
		}
	}
	debug_scale(w, h)
	if (first ? nw != sw || nh != sh : nw > sw || nh > sh) && !rl.IsWindowMaximized() && !rl.IsWindowFullscreen() {rl.SetWindowSize(nw, nh)}
}

debug_scale :: proc(w, h: i32) {
	if os.get_env("NMV_DEBUG_SCALE", context.temp_allocator) == "" {return}
	m := rl.GetCurrentMonitor()
	fmt.eprintfln("scale: os %.3f S %d k %.3f screen %dx%d render %dx%d monitor %dx%d min %dx%d units = %dx%d px",
		os_scale, S, k, rl.GetScreenWidth(), rl.GetScreenHeight(), rl.GetRenderWidth(), rl.GetRenderHeight(),
		rl.GetMonitorWidth(m), rl.GetMonitorHeight(m), w, h, win_px(w), win_px(h))
}

// ---- fonts ----

free_fonts :: proc() {
	for &f in pfonts {
		if f.owns {rl.UnloadTexture(f.tex)}
		if f.glyphs != nil && f.owns {delete(f.glyphs)}
		f = {}
	}
}

font_by_key :: proc(key: string) -> (Font_Id, bool) {
	for d, id in FONT_DEFS {if d.key == key {return id, true}}
	return {}, false
}

// Setting value to the font used: unknown or unavailable falls back (Noita, else the embedded default).
font_resolve :: proc(key: string, have_install: bool) -> Font_Id {
	id, ok := font_by_key(key)
	if !ok {id = .Noita}
	if id == .Noita && !have_install {return FONT_FALLBACK}
	return id
}

// Font_Id after `id` in the cycle, skipping Noita without an install.
font_next :: proc(id: Font_Id, have_install: bool) -> Font_Id {
	n := Font_Id((int(id) + 1) % len(Font_Id))
	if n == .Noita && !have_install {n = Font_Id(1)}
	return n
}

// The chosen font; Noita's font_pixel and font_small_numbers come from <install>/data/fonts.
load_fonts :: proc(install, key: string) {
	free_fonts()
	delete(font_install, heap)
	font_install = strings.clone(install, heap)
	delete(font_key, heap)
	font_key = strings.clone(key, heap)
	fonts_stale = false
	noita_fonts = false
	defer clay_fonts_changed()
	id := font_resolve(key, install != "")
	if id == .Noita {
		ok := true
		for f, i in ([Face]string{.Text = "font_pixel", .Num = "font_small_numbers"}) {
			ok &&= load_noita_font(&pfonts[i], join(install, "data", "fonts"), f)
		}
		if ok {noita_fonts = true; set_metrics(11); return}
		free_fonts()
		id = FONT_FALLBACK
	}
	load_ttf_font(FONT_DEFS[id])
}

// Layout sizes follow the line height.
set_metrics :: proc(line_h: i32) {
	LINE_H = line_h
	ROW_H = max(19, line_h + 8)
	BTN_H = max(21, line_h + 10)
	HDR_H = BTN_H + 2 * SP3
	TXT_H = max(15, line_h + 4)
}

load_noita_font :: proc(pf: ^Pfont, dir, name: string) -> bool {
	xml, e := os.read_entire_file(join(dir, strings.concatenate({name, ".xml"}, context.temp_allocator)), context.temp_allocator)
	if e != nil {return false}
	img := rl.LoadImage(strings.clone_to_cstring(join(dir, strings.concatenate({name, ".png"}, context.temp_allocator)), context.temp_allocator))
	if img.data == nil {return false}
	pf.tex = rl.LoadTextureFromImage(img)
	pf.owns = true
	pf.div = 1
	rl.UnloadImage(img)
	rl.SetTextureFilter(pf.tex, .POINT)
	pf.glyphs = make(map[rune]Glyph, 512, heap)
	num :: proc(tag, key: string) -> f32 {
		n, _ := strconv_i32(xml_attr_in(tag, key))
		return f32(n)
	}
	rest := string(xml)
	for {
		i := strings.index(rest, "<QuadChar")
		if i < 0 {break}
		rest = rest[i + 9:]
		e := strings.index_byte(rest, '>')
		if e < 0 {break}
		tag := rest[:e]
		id := num(tag, "id")
		pf.glyphs[rune(id)] = {num(tag, "rect_x"), num(tag, "rect_y"), num(tag, "rect_w"), num(tag, "rect_h"), num(tag, "offset_x"), num(tag, "offset_y"), num(tag, "width")}
	}
	return ' ' in pf.glyphs && 'H' in pf.glyphs || name == "font_small_numbers" && '0' in pf.glyphs
}

// Pixel fonts: rasterized at their native em, 1 atlas px = `dpx` physical px (a whole number, point
// filtered), picked so the caps come closest to Noita's 6 units at this scale.
// Sans: em sized so its caps are halfway between Noita's and the pixel font's; bilinear.
load_ttf_font :: proc(def: Font_Def) {
	cps: [95]rune
	for r, i in rune(32) ..= 126 {cps[i] = r}
	pixel := def.em > 0
	dpx := max(i32(math.floor(0.75 * f32(S) + 0.5)), 1) // Departure Mono's pixel in physical px
	div: f32 = f32(S) / f32(dpx) // atlas px per unit
	size: i32
	if pixel {
		size = i32(math.round(def.em * def.ratio))
	} else {
		cap := (NOITA_CAP + DM_CAP * f32(dpx) / f32(S)) / 2 // units
		size = i32(math.round(cap / def.cap * f32(S) * def.ratio))
		div = f32(S)
	}
	f := rl.LoadFontFromMemory(".ttf", raw_data(def.data), i32(len(def.data)), size, raw_data(cps[:]), i32(len(cps)))
	rl.SetTextureFilter(f.texture, pixel ? .POINT : .BILINEAR)
	pf := &pfonts[.Text]
	pf.tex = f.texture
	pf.shadow = pixel
	pf.owns = true
	pf.div = div
	pf.glyphs = make(map[rune]Glyph, 128, heap)
	// Put the caps' middle where Noita's is.
	dy: f32
	if h := rl.GetGlyphIndex(f, 'H'); h >= 0 {
		g := f.glyphs[h]
		dy = CAP_MID * div - (f32(g.offsetY) + f.recs[h].height / 2)
		if pixel {dy = math.round(dy)}
	}
	for r in cps {
		i := rl.GetGlyphIndex(f, r)
		rec := f.recs[i]
		g := f.glyphs[i]
		adv := f32(g.advanceX)
		if adv == 0 {adv = rec.width}
		pf.glyphs[r] = {rec.x, rec.y, rec.width, rec.height, f32(g.offsetX), f32(g.offsetY) + dy, adv}
	}
	set_metrics(LINE_UNITS)
	// Num is a view of the same texture; only .Text unloads it
	pfonts[.Num] = pf^
	pfonts[.Num].owns = false
	// the texture is ours now; free the rest
	rl.UnloadFont({baseSize = f.baseSize, glyphCount = f.glyphCount, glyphPadding = f.glyphPadding, recs = f.recs, glyphs = f.glyphs})
}

strconv_i32 :: proc(s: string) -> (i32, bool) {
	n: i32
	if s == "" {return 0, false}
	neg := s[0] == '-'
	for c in s[neg ? 1 : 0:] {
		if c < '0' || c > '9' {return 0, false}
		n = n * 10 + i32(c - '0')
	}
	return neg ? -n : n, true
}

pfont_of :: proc(f: Face) -> ^Pfont {
	if pfonts[f].tex.id == 0 {return &pfonts[.Text]}
	return &pfonts[f]
}

glyph_of :: proc(pf: ^Pfont, r: rune) -> (Glyph, bool) {
	if g, ok := pf.glyphs[r]; ok {return g, true}
	if g, ok := pf.glyphs['?']; ok {return g, true}
	return {adv = 3 * pf.div}, false
}

text_w :: proc(f: Face, s: string) -> i32 {
	pf := pfont_of(f)
	w: f32
	for r in s {
		if r < ' ' {continue}
		g, _ := glyph_of(pf, r)
		w += g.adv
	}
	return i32(math.ceil(w / pf.div))
}

// Unit rect to raylib units; edges land on whole physical pixels.
ufr :: proc(x, y, w, h: i32) -> rl.Rectangle {
	return {f32(x * S) / os_scale, f32(y * S) / os_scale, f32(w * S) / os_scale, f32(h * S) / os_scale}
}

urect :: proc(r: Rect) -> rl.Rectangle {return ufr(r.x, r.y, r.w, r.h)}

draw_text :: proc(f: Face, s: string, x, y: i32, c: Color) {
	pf := pfont_of(f)
	pen: f32 // atlas px
	// atlas px to physical px; rects snap to whole physical px
	phys :: proc(v: f32, div: f32) -> f32 {return v * f32(S) / div}
	rect :: proc(pf: ^Pfont, g: Glyph, x, y: i32, pen: f32, d: i32) -> rl.Rectangle {
		px := math.round(f32(x * S) + phys(pen + g.ox, pf.div)) + f32(d * S)
		py := math.round(f32(y * S) + phys(g.oy, pf.div)) + f32(d * S)
		return {px / os_scale, py / os_scale, phys(g.w, pf.div) / os_scale, phys(g.h, pf.div) / os_scale}
	}
	for r in s {
		if r < ' ' {continue}
		g, ok := glyph_of(pf, r)
		if ok && g.w > 0 {
			src := rl.Rectangle{g.sx, g.sy, g.w, g.h}
			if pf.shadow {rl.DrawTexturePro(pf.tex, src, rect(pf, g, x, y, pen, 1), {}, 0, {0, 0, 0, c.a})}
			rl.DrawTexturePro(pf.tex, src, rect(pf, g, x, y, pen, 0), {}, 0, to_rl_color(c))
		}
		pen += g.adv
	}
}

// Window size in units.
ui_size :: proc() -> (w, h: i32) {
	return i32(f32(rl.GetScreenWidth()) / k), i32(f32(rl.GetScreenHeight()) / k)
}

GKEYS := [?]struct {
	rl: rl.KeyboardKey,
	g:  Gkey,
} {
	{.BACKSPACE, .Backspace},
	{.DELETE, .Delete},
	{.LEFT, .Left},
	{.RIGHT, .Right},
	{.HOME, .Home},
	{.END, .End},
}

ui_input :: proc() {
	gin_begin_frame()
	when HARNESS {harness_input(); return}
	mp := rl.GetMousePosition()
	gin.pointer = {i32(math.floor(mp.x / k)), i32(math.floor(mp.y / k))}
	gin.down = rl.IsMouseButtonDown(.LEFT)
	gin.pressed = rl.IsMouseButtonPressed(.LEFT)
	gin.released = rl.IsMouseButtonReleased(.LEFT)
	gin.wheel = rl.GetMouseWheelMove()
	gin.shift = rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT)
	for g in GKEYS {if rl.IsKeyPressed(g.rl) || rl.IsKeyPressedRepeat(g.rl) {gin.keys += {g.g}}}
	if rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.KP_ENTER) {gin.keys += {.Enter}}
	if rl.IsKeyPressed(.ESCAPE) {gin.keys += {.Escape}}
	buf: [512]u8
	n := 0
	for r := rl.GetCharPressed(); r != 0 && n < len(buf) - 4; r = rl.GetCharPressed() {
		bytes, w := utf8.encode_rune(r)
		copy(buf[n:], bytes[:w])
		n += w
	}
	if n > 0 {gin_text(string(buf[:n]))}
}

to_rl_color :: proc(c: Color) -> rl.Color {return {c.r, c.g, c.b, c.a}}

ui_render :: proc(cmds: []clay.RenderCommand) {
	when HARNESS {harness_begin_render()}
	rl.BeginDrawing()
	defer rl.EndDrawing()
	rl.ClearBackground(to_rl_color(COL_BG))
	rl.BeginScissorMode(0, 0, rl.GetScreenWidth(), rl.GetScreenHeight())
	defer rl.EndScissorMode()
	gui_render(cmds)
}

// Own types.
Rect :: struct {
	x, y, w, h: i32,
}
Color :: struct {
	r, g, b, a: u8,
}

// ---- theme: Noita's palette (see .tmp/noita-style/STYLE.md) ----

COL_BG :: Color{11, 9, 8, 255}
COL_TEXT :: Color{204, 204, 204, 255}
COL_WHITE :: Color{255, 255, 255, 255}
COL_DIM :: Color{148, 128, 100, 255}
COL_DISABLED :: Color{105, 99, 87, 255}
COL_GOLD :: Color{237, 169, 73, 255} // title / hover text, frame accent
COL_GOLD_LINE :: Color{201, 137, 48, 255}
COL_GOLD_FILL :: Color{56, 43, 34, 255} // selected hotbar slot fill
COL_GRAY_LINE :: Color{105, 99, 87, 255} // idle tab border
COL_GRAY_HOT :: Color{165, 157, 143, 255} // hovered tab border
COL_GRAY_SEL :: Color{148, 128, 100, 255}
COL_PANEL_FILL :: Color{0, 0, 0, 212}
COL_BOX_FILL :: Color{14, 13, 12, 242}
COL_ROW :: Color{33, 35, 50, 255}
COL_ROW_SHADE :: Color{28, 30, 44, 255}
COL_ROW_HOT :: Color{157, 158, 164, 255}
COL_SLOT_FILL :: Color{61, 48, 43, 218} // sampled from quick_inventory_box
COL_SLOT_CAST :: Color{103, 124, 156, 255} // always-cast border: the light edge of progress_menu/grid_box.png
COL_SLOT_CAST_FILL :: Color{34, 41, 51, 255} // always-cast fill: the body of progress_menu/grid_box.png (opaque there)
COL_SLOT_LINE :: Color{121, 71, 56, 255}
COL_TIP_LINE :: Color{222, 215, 206, 255}
COL_TIP_FILL :: Color{42, 33, 30, 235}
COL_GREEN :: Color{135, 191, 28, 255}
COL_RED :: Color{252, 67, 85, 255}
COL_HEART :: Color{216, 68, 56, 255}
COL_MONEY :: Color{255, 170, 64, 255}
COL_BLUE :: Color{66, 168, 226, 255}
COL_SCROLL :: Color{121, 71, 56, 255}

alpha :: proc(c: Color, a: u8) -> Color {return {c.r, c.g, c.b, a}}
