package filepicker

import clay "clay:."

// A plain dark look, sized from the font: works with any renderer that draws Clay's
// rectangles, borders and text (icons are coloured boxes). Start here and override parts:
//
//	st := filepicker.default_style(my_measure, nil, font_id = 0, font_size = 16)
//	st.decl[.Row_Selected].backgroundColor = {90, 60, 20, 255}
default_style :: proc(measure: Measure_Proc, measure_data: rawptr = nil, font_id: u16 = 0, font_size: u16 = 16) -> (st: Style) {
	st.measure, st.measure_data = measure, measure_data
	f := f32(font_size)
	pad := u16(f / 2)
	row_h := f * 1.5
	btn_h := f * 1.75

	TEXT :: clay.Color{220, 220, 225, 255}
	DIM :: clay.Color{140, 140, 150, 255}
	WHITE :: clay.Color{255, 255, 255, 255}
	LINE :: clay.Color{80, 80, 90, 255}
	ACCENT :: clay.Color{90, 140, 220, 255}
	SELECT :: clay.Color{50, 80, 130, 255}

	text :: proc(st: ^Style, part: Part, c: clay.Color, id, size: u16) {
		st.text[part] = {textColor = c, fontId = id, fontSize = size, wrapMode = .None}
	}
	border :: proc(c: clay.Color) -> clay.BorderElementConfig {return {color = c, width = {1, 1, 1, 1, 0}}}
	fixed :: clay.SizingFixed

	st.decl[.Backdrop] = {layout = {childAlignment = {.Center, .Center}}, backgroundColor = {0, 0, 0, 160}}
	st.decl[.Window] = {
		layout          = {sizing = {clay.SizingPercent(0.8), clay.SizingPercent(0.8)}, padding = clay.PaddingAll(pad * 2), childGap = pad},
		backgroundColor = {32, 32, 36, 255},
		border          = border(LINE),
	}
	text(&st, .Title, WHITE, font_id, font_size)
	st.decl[.Bar] = {layout = {sizing = {height = fixed(btn_h)}, childGap = pad}}
	st.decl[.Field] = {
		layout          = {sizing = {height = fixed(btn_h)}, padding = {pad, pad, 0, 0}, childAlignment = {y = .Center}},
		backgroundColor = {18, 18, 20, 255},
		border          = border(ACCENT),
	}
	text(&st, .Field_Text, TEXT, font_id, font_size)
	st.decl[.Caret] = {layout = {sizing = {fixed(max(1, f / 16)), fixed(f)}}, backgroundColor = TEXT}
	st.decl[.Body] = {layout = {childGap = 2}}
	st.decl[.List] = {backgroundColor = {24, 24, 28, 255}}

	row := clay.ElementDeclaration {
		layout = {sizing = {height = fixed(row_h)}, padding = {pad, pad, 0, 0}, childGap = pad, childAlignment = {y = .Center}},
	}
	st.decl[.Row] = row
	st.decl[.Row_Hot] = row
	st.decl[.Row_Hot].backgroundColor = {44, 44, 52, 255}
	st.decl[.Row_Selected] = row
	st.decl[.Row_Selected].backgroundColor = SELECT

	icon :: proc(st: ^Style, part: Part, f: f32, c: clay.Color) {
		st.decl[part] = {layout = {sizing = {fixed(f * 0.75), fixed(f * 0.6)}}, backgroundColor = c}
	}
	icon(&st, .Icon_Dir, f, {220, 180, 80, 255})
	icon(&st, .Icon_File, f, {150, 150, 160, 255})
	icon(&st, .Icon_Drive, f, {120, 170, 220, 255})
	text(&st, .Name, TEXT, font_id, font_size)
	text(&st, .Name_Selected, WHITE, font_id, font_size)
	st.decl[.Size] = {layout = {sizing = {width = fixed(f * 4)}, childAlignment = {x = .Right}}}
	text(&st, .Size, DIM, font_id, font_size)
	st.decl[.Date] = {layout = {sizing = {width = fixed(f * 8.5)}, childAlignment = {x = .Right}}}
	text(&st, .Date, DIM, font_id, font_size)
	st.decl[.Empty] = {layout = {padding = clay.PaddingAll(pad)}}
	text(&st, .Empty, DIM, font_id, font_size)
	st.decl[.Scrollbar] = {layout = {sizing = {width = fixed(max(4, f / 3))}}, backgroundColor = {20, 20, 24, 255}}
	st.decl[.Scroll_Thumb] = {layout = {sizing = {height = clay.SizingFit({min = f * 1.5})}}, backgroundColor = {90, 90, 100, 255}}
	st.decl[.Footer] = {layout = {sizing = {height = fixed(btn_h)}, childGap = pad, childAlignment = {y = .Center}}}
	st.decl[.Status] = {layout = {padding = {pad, 0, 0, 0}}}
	text(&st, .Status, DIM, font_id, font_size)
	text(&st, .Status_Error, {230, 90, 90, 255}, font_id, font_size)

	button :: proc(st: ^Style, part: Part, h, f: f32, bg, line, tc: clay.Color, id, size: u16) {
		st.decl[part] = {
			layout          = {sizing = {height = fixed(h)}, padding = {u16(f * 0.75), u16(f * 0.75), 0, 0}, childAlignment = {.Center, .Center}},
			backgroundColor = bg,
			border          = border(line),
		}
		text(st, part, tc, id, size)
	}
	button(&st, .Button, btn_h, f, {50, 50, 58, 255}, LINE, TEXT, font_id, font_size)
	button(&st, .Button_Hot, btn_h, f, {64, 64, 74, 255}, {120, 120, 130, 255}, WHITE, font_id, font_size)
	button(&st, .Button_Down, btn_h, f, {40, 40, 46, 255}, {120, 120, 130, 255}, WHITE, font_id, font_size)
	button(&st, .Button_On, btn_h, f, SELECT, ACCENT, WHITE, font_id, font_size)
	button(&st, .Button_Disabled, btn_h, f, {38, 38, 42, 255}, {55, 55, 60, 255}, {110, 110, 115, 255}, font_id, font_size)
	return
}
