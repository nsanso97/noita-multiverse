package main

import fp "filepicker"
import clay "clay:."
import rl "vendor:raylib"

// The file picker (package filepicker) with Noita's looks: the Style table carries Paint
// entries, so the picker draws through paint.odin like every other element.

Z_PICKER :: 950

picker: fp.State
picker_into: ^Field // gets the picked path

picker_open :: proc(into: ^Field, opt: fp.Options) {
	opt := opt
	opt.utc_offset = local_offset
	if opt.start == "" {opt.start = field_str(into)}
	fp.open(&picker, opt)
	picker_into = into
	gui.focus = 0
}

picker_ui :: proc() {
	if !fp.is_open(&picker) {return}
	st := picker_style()
	switch r in fp.layout(&picker, picker_input(), &st) {
	case fp.Picked:
		field_set(picker_into, r.path)
	case fp.Cancelled:
	}
}

picker_input :: proc() -> (i: fp.Input) {
	i.pointer = {f32(gin.pointer.x), f32(gin.pointer.y)}
	i.down, i.pressed, i.released, i.wheel = gin.down, gin.pressed, gin.released, gin.wheel
	i.time = rl.GetTime()
	i.text = gin_string()
	@(static) gk := [?]struct {
		g: Gkey,
		k: fp.Key,
	}{{.Backspace, .Backspace}, {.Delete, .Delete}, {.Left, .Left}, {.Right, .Right}, {.Home, .Home}, {.End, .End}, {.Enter, .Enter}, {.Escape, .Escape}}
	for m in gk {if m.g in gin.keys {i.keys += {m.k}}}
	@(static) rk := [?]struct {
		r: rl.KeyboardKey,
		k: fp.Key,
	}{{.UP, .Up}, {.DOWN, .Down}, {.PAGE_UP, .Page_Up}, {.PAGE_DOWN, .Page_Down}, {.TAB, .Tab}}
	for m in rk {if key_pressed_repeat(m.r) {i.keys += {m.k}}}
	return
}

// The default style re-dressed part by part (every part is overridden; the default is the base).
picker_style :: proc() -> (st: fp.Style) {
	st = fp.default_style(clay_measure, nil, u16(Face.Text), u16(LINE_H))
	fixed :: proc(v: i32) -> clay.SizingAxis {return clay.SizingFixed(f32(v))}
	paint :: proc(p: Paint) -> clay.CustomElementConfig {return {customData = paint_add(p)}}
	text :: proc(c: Color) -> clay.TextElementConfig {return {textColor = cc(c), fontId = u16(Face.Text), fontSize = u16(LINE_H), wrapMode = .None}}
	btn :: proc(st: ^fp.Style, part: fp.Part, fill, line, tc: Color) {
		st.decl[part] = {
			layout = {sizing = {height = fixed(BTN_H)}, padding = {SP4, SP4, 0, 0}, childAlignment = {.Center, .Center}},
			custom = paint({kind = .Boxed, shape = .Box, c0 = fill, c1 = line}),
		}
		st.text[part] = text(tc)
	}

	// Window: whole units from the backdrop's centring (same parity as the screen).
	ww := min(gui.w - 2 * M, 560)
	wh := min(gui.h - 2 * M, 380)
	ww -= (gui.w - ww) % 2
	wh -= (gui.h - wh) % 2
	st.decl[.Backdrop] = {
		layout = {childAlignment = {.Center, .Center}},
		backgroundColor = cc({0, 0, 0, 245}),
		floating = {zIndex = Z_PICKER},
	}
	st.decl[.Window] = {
		layout = {sizing = {fixed(ww), fixed(wh)}, padding = {DLG_PAD, DLG_PAD, DLG_PAD, DLG_PAD}, childGap = SP3},
		custom = paint({kind = .Shape, shape = .Panel, c0 = COL_WHITE}),
	}
	st.decl[.Title] = {layout = {sizing = {height = fixed(TXT_H)}, childAlignment = {y = .Center}}}
	st.text[.Title] = text(COL_GOLD)
	st.decl[.Bar] = {layout = {sizing = {height = fixed(BTN_H)}, childGap = SP2}}
	st.decl[.Field] = {
		layout = {sizing = {height = fixed(BTN_H)}, padding = {INPUT_PAD, INPUT_PAD, 0, 0}, childAlignment = {y = .Center}},
		custom = paint({kind = .Boxed, shape = .Box, c0 = {0, 0, 0, 153}, c1 = COL_GOLD_LINE}),
	}
	st.text[.Field_Text] = text(COL_TEXT)
	st.decl[.Caret] = {layout = {sizing = {fixed(1), fixed(LINE_H)}}, backgroundColor = cc(COL_TEXT)}
	st.decl[.Body] = {layout = {childGap = SP1}}
	st.decl[.List] = {backgroundColor = cc({0, 0, 0, 120})}

	row :: proc(st: ^fp.Style, part: fp.Part, line: Color) {
		st.decl[part] = {
			layout = {sizing = {height = fixed(ROW_H)}, padding = {SP2, SP2, 0, 2}, childGap = SP2, childAlignment = {y = .Center}},
			custom = paint({kind = .Row, c0 = COL_ROW, c1 = COL_ROW_SHADE, c2 = line}),
		}
	}
	row(&st, .Row, {})
	row(&st, .Row_Hot, COL_ROW_HOT)
	row(&st, .Row_Selected, COL_GOLD_LINE)
	icon :: proc(st: ^fp.Style, part: fp.Part, b: Bmp, c: Color) {
		st.decl[part] = {layout = {sizing = {fixed(9), fixed(LINE_H)}}, custom = paint({kind = .Bmp, bmp = b, c0 = c})}
	}
	icon(&st, .Icon_Dir, .Folder, COL_GOLD)
	icon(&st, .Icon_Drive, .Drive, COL_GOLD)
	icon(&st, .Icon_File, .File, COL_TEXT)
	st.text[.Name] = text(COL_TEXT)
	st.text[.Name_Selected] = text(COL_WHITE)
	st.decl[.Size] = {layout = {sizing = {width = fixed(tw("999 MB"))}, childAlignment = {x = .Right}}}
	st.text[.Size] = text(COL_DIM)
	st.decl[.Date] = {layout = {sizing = {width = fixed(tw("2026-12-06 00:00"))}, childAlignment = {x = .Right}}}
	st.text[.Date] = text(COL_DIM)
	st.decl[.Empty] = {layout = {padding = {SP4, SP4, SP3, SP3}}}
	st.text[.Empty] = text(COL_DIM)
	st.decl[.Scrollbar] = {layout = {sizing = {width = fixed(SB_W)}}, backgroundColor = cc({0, 0, 0, 120})}
	st.decl[.Scroll_Thumb] = {layout = {sizing = {height = clay.SizingFit({min = SB_MIN})}}, backgroundColor = cc(COL_SCROLL)}
	st.decl[.Footer] = {layout = {sizing = {height = fixed(BTN_H)}, childGap = SP3, childAlignment = {y = .Center}}}
	st.decl[.Status] = {layout = {padding = {SP2, 0, 0, 0}}}
	st.text[.Status] = text(COL_DIM)
	st.text[.Status_Error] = text(COL_RED)

	f, l, t := btn_style(.Normal, false, false, true)
	btn(&st, .Button, f, l, t)
	f, l, t = btn_style(.Normal, true, false, true)
	btn(&st, .Button_Hot, f, l, t)
	f, l, t = btn_style(.Normal, true, true, true)
	btn(&st, .Button_Down, f, l, t)
	btn(&st, .Button_On, COL_GOLD_FILL, COL_GOLD_LINE, COL_GOLD)
	f, l, t = btn_style(.Normal, false, false, false)
	btn(&st, .Button_Disabled, f, l, t)
	return
}
