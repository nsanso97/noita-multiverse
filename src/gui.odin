package main

import "base:runtime"
import "core:fmt"
import "core:math"
import clay "../vendor/clay-odin"
import rl "vendor:raylib"

// Clay layout core. Layout is in units (1 unit = S physical px); only this file, paint.odin and
// the Clay widgets (widgets.odin, overlays.odin) speak Clay. Migration status: .tmp/clay-plan/PLAN.md.

Id :: clay.ElementId
ID_ANON :: Id{}

eid :: proc(s: string, index: u32 = 0) -> Id {return clay.ID(s, index)}

clay_ctx: ^clay.Context

clay_on_error :: proc "c" (e: clay.ErrorData) {
	context = runtime.default_context()
	fmt.eprintfln("clay: %v: %v", e.errorType, string(([^]u8)(e.errorText.chars)[:e.errorText.length]))
}

// Face is the Clay fontId; fontSize carries LINE_H so a metrics change re-measures.
clay_measure :: proc "c" (text: clay.StringSlice, cfg: ^clay.TextElementConfig, _: rawptr) -> clay.Dimensions {
	context = runtime.default_context()
	f := cfg != nil && cfg.fontId < u16(len(Face)) ? Face(cfg.fontId) : Face.Text
	s := text.length > 0 ? string(([^]u8)(text.chars)[:text.length]) : ""
	return {f32(text_w(f, s)), f32(LINE_H)}
}

// One block for Clay's whole state; lives for the process.
clay_init :: proc(w, h: f32) -> bool {
	block := make([]u8, clay.MinMemorySize(), heap)
	arena := clay.CreateArenaWithCapacityAndMemory(uint(len(block)), raw_data(block))
	clay_ctx = clay.Initialize(arena, {w, h}, {handler = clay_on_error})
	if clay_ctx == nil {return false}
	clay.SetMeasureTextFunction(clay_measure, nil)
	return true
}

// Font or glyph metrics changed.
clay_fonts_changed :: proc() {
	if clay_ctx != nil {clay.ResetMeasureTextCache()}
}

// ---- input ----

Gkey :: enum {
	Backspace,
	Delete,
	Left,
	Right,
	Home,
	End,
	Enter,
	Escape,
}

// This frame's input for Clay widgets, units. Edges last one frame; `down` persists.
Input :: struct {
	pointer:        [2]i32,
	down:           bool,
	pressed:        bool,
	released:       bool,
	wheel:          f32,
	keys:           bit_set[Gkey],
	shift:          bool, // held
	prev:           [2]i32, // pointer last frame
	text:           [256]u8,
	text_len:       int,
}

gin: Input

gin_begin_frame :: proc() {
	gin.prev = gin.pointer
	gin.pressed, gin.released, gin.wheel, gin.keys, gin.text_len = false, false, 0, {}, 0
}

gin_text :: proc(s: string) {
	n := min(len(s), len(gin.text) - gin.text_len)
	copy(gin.text[gin.text_len:], s[:n])
	gin.text_len += n
}

gin_string :: proc() -> string {return string(gin.text[:gin.text_len])}

// ---- state ----

Gui :: struct {
	w, h:      i32, // layout size, units
	hot:       u32,
	active:    u32, // pressed, until released
	focus:     u32, // keyboard focus (text fields)
	blur_from: u32, // focus owner before this frame's press cleared it
	open:      bool,
}

gui: Gui

Interact :: struct {
	hot, pressed, held, released, clicked: bool,
}

// Hover, press and click from the previous frame's layout (Clay's pointer test).
interact :: proc(e: Id, enabled := true) -> (r: Interact) {
	if !enabled {
		if gui.active == e.id {gui.active = 0}
		return
	}
	r.hot = clay.PointerOver(e)
	if r.hot && (gui.active == 0 || gui.active == e.id) {gui.hot = e.id}
	if r.hot && gin.pressed {
		gui.active = e.id
		r.pressed = true
	}
	if gui.active == e.id {
		r.held = gin.down
		if gin.released {
			r.released = true
			r.clicked = r.hot
			gui.active = 0
		}
	}
	return
}

hover_el :: proc(e: Id) -> bool {return clay.PointerOver(e)}

// Unit coordinate of a Clay float: floor, so odd centring (x.5) matches integer division.
snapu :: proc(v: f32) -> i32 {return i32(math.floor(v + 0.01))}

rect_units :: proc(b: clay.BoundingBox) -> Rect {
	x0, y0 := snapu(b.x), snapu(b.y)
	return {x0, y0, snapu(b.x + b.width) - x0, snapu(b.y + b.height) - y0}
}

// Last frame's rect of an element.
element_rect :: proc(e: Id) -> (r: Rect, found: bool) {
	d := clay.GetElementData(e)
	return rect_units(d.boundingBox), d.found
}

gui_begin :: proc() {
	clay.SetCurrentContext(clay_ctx)
	gui.w, gui.h = ui_size()
	clay.SetLayoutDimensions({f32(gui.w), f32(gui.h)})
	clay.SetPointerState({f32(gin.pointer.x), f32(gin.pointer.y)}, gin.down)
	clay.UpdateScrollContainers(false, {}, rl.GetFrameTime())
	gui.hot, gui.blur_from = 0, 0
	if !gin.down && !gin.released {gui.active = 0}
	if gin.pressed { // fields reclaim focus this frame if the press landed on them
		gui.blur_from = gui.focus
		gui.focus = 0
	}
	paints_reset()
	clay.BeginLayout()
	gui.open = true
	when HARNESS {harness_begin_ids()}
}

gui_end :: proc() -> []clay.RenderCommand {
	gui.open = false
	cmds := clay.EndLayout(rl.GetFrameTime())
	if cmds.length <= 0 || cmds.internalArray == nil {return nil}
	return cmds.internalArray[:cmds.length]
}

// ---- box: the one place that builds an element declaration ----

Size_Kind :: enum u8 {
	Fit,
	Grow,
	Fixed,
}

Size :: struct {
	kind:     Size_Kind,
	min, max: f32,
}

sz_fixed :: proc(v: $T) -> Size {return {.Fixed, f32(v), f32(v)}}
sz_fit :: proc(min: f32 = 0, max: f32 = 0) -> Size {return {.Fit, min, max}}
sz_grow :: proc(min: f32 = 0, max: f32 = 0) -> Size {return {.Grow, min, max}}

Dir :: enum u8 {
	Row,
	Column,
}

Align_X :: enum u8 {
	Left,
	Right,
	Center,
}

Align_Y :: enum u8 {
	Top,
	Bottom,
	Center,
}

Padding :: struct {
	l, r, t, b: u16,
}

pad_all :: proc(v: $T) -> Padding {return {u16(v), u16(v), u16(v), u16(v)}}

Float_To :: enum u8 {
	None,
	Parent,
	Root,
}

Anchor_Pt :: enum u8 {
	Left_Top,
	Left_Center,
	Left_Bottom,
	Center_Top,
	Center_Center,
	Center_Bottom,
	Right_Top,
	Right_Center,
	Right_Bottom,
}

// `elem` point of this box sits on the `at` point of the target, plus offset (units).
Float :: struct {
	to:          Float_To,
	z:           i16,
	offset:      [2]f32,
	elem, at:    Anchor_Pt,
	passthrough: bool, // pointer events fall through; else the element captures them
}

Box :: struct {
	w, h:         Size, // zero value = fit
	pad:          Padding,
	gap:          u16,
	dir:          Dir,
	ax:           Align_X,
	ay:           Align_Y,
	bg:           Color,
	clip_x:       bool,
	clip_y:       bool,
	child_offset: [2]f32,
	float:        Float,
	paint:        Paint, // drawn by paint.odin before the children
}

cc :: proc(c: Color) -> clay.Color {return {f32(c.r), f32(c.g), f32(c.b), f32(c.a)}}

@(private = "file")
size_axis :: proc(s: Size) -> clay.SizingAxis {
	switch s.kind {
	case .Fixed: return clay.SizingFixed(s.min)
	case .Grow: return clay.SizingGrow({min = s.min, max = s.max})
	case .Fit: return clay.SizingFit({min = s.min, max = s.max})
	}
	return clay.SizingFit({})
}

@(private = "file")
attach_pt :: proc(p: Anchor_Pt) -> clay.FloatingAttachPointType {
	return clay.FloatingAttachPointType(p) // same order
}

@(private = "file")
declaration :: proc(b: Box) -> clay.ElementDeclaration {
	d := clay.ElementDeclaration {
		layout = {
			sizing = {size_axis(b.w), size_axis(b.h)},
			padding = {b.pad.l, b.pad.r, b.pad.t, b.pad.b},
			childGap = b.gap,
			childAlignment = {x = clay.LayoutAlignmentX(b.ax), y = clay.LayoutAlignmentY(b.ay)},
			layoutDirection = b.dir == .Row ? .LeftToRight : .TopToBottom,
		},
		backgroundColor = cc(b.bg),
		clip = {horizontal = b.clip_x, vertical = b.clip_y, childOffset = b.child_offset},
	}
	if b.float.to != .None {
		d.floating = {
			attachTo = b.float.to == .Parent ? .Parent : .Root,
			zIndex = b.float.z,
			offset = b.float.offset,
			attachment = {element = attach_pt(b.float.elem), parent = attach_pt(b.float.at)},
			pointerCaptureMode = b.float.passthrough ? .Passthrough : .Capture,
		}
	}
	if b.paint.kind != .None {d.custom.customData = paint_add(b.paint)}
	return d
}

// Container; children go in the calling scope: `if box(id, Box{...}) { ... }`. ID_ANON = auto id.
@(deferred_in = box_end)
box :: proc(i: Id, b: Box) -> bool {
	box_open(i, b)
	return true
}

box_end :: proc(_: Id, _: Box) {
	clay._CloseElement()
}

// Open without the scope; pair with `box_close` (scroll_view).
box_open :: proc(i: Id, b: Box) {
	if i.id == 0 {
		clay._OpenElement()
	} else {
		clay._OpenElementWithId(i)
		when HARNESS {harness_note_id(i)}
	}
	clay.ConfigureOpenElement(declaration(b))
}

box_close :: proc() {clay._CloseElement()}

// Text in a box fixed to our own text_w, so Clay's per-word rounding can't change widths.
label :: proc(s: string, c: Color, f := Face.Text) {
	if s == "" {return}
	if box(ID_ANON, {w = sz_fixed(text_w(f, s)), h = sz_fixed(LINE_H)}) {
		clay.TextDynamic(s, {textColor = cc(c), fontId = u16(f), fontSize = u16(LINE_H), wrapMode = .None})
	}
}

// Empty box, `w` x `h` units (0 = grow).
spacer :: proc(w, h: i32) {
	if box(ID_ANON, {w = w > 0 ? sz_fixed(w) : sz_grow(), h = h > 0 ? sz_fixed(h) : sz_grow()}) {}
}
