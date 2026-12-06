// File picker laid out with Clay. It draws nothing and loads nothing: every element carries its
// `Part` in `userData`, its declaration comes from a `Style` table (colours, padding, sizes,
// custom data for your renderer), and icons are empty boxes the renderer fills by part. Depends
// on Clay and Odin's core library only.
//
//	fp: filepicker.State
//	filepicker.open(&fp, {mode = .Open_File, title = "Proxy", start = path})
//	// each frame, between clay.BeginLayout and clay.EndLayout:
//	switch r in filepicker.layout(&fp, input, &style) {
//	case filepicker.Picked:    use(r.path)
//	case filepicker.Cancelled:
//	}
//
// It closes itself on a pick or cancel; `close` hides it from outside. `default_style` gives a
// plain dark look to start from. Clay comes in as a collection: -collection:clay=<clay-odin dir>.
//
// Element ids start with "fp."; one picker is shown at a time.
package filepicker

import "core:time"
import "core:unicode/utf8"
import clay "clay:."

Mode :: enum u8 {
	Open_File,
	Open_Dir,
}

Options :: struct {
	mode:       Mode,
	title:      string,
	start:      string, // folder, or a file to preselect; else home
	patterns:   []string, // file name globs (* ?), case-insensitive; empty = all files
	utc_offset: time.Duration, // local time for the date column
}

Picked :: struct {
	path: string, // valid until the next open or destroy
}
Cancelled :: struct {}
Result :: union {
	Picked,
	Cancelled,
}

Key :: enum u8 {
	Up,
	Down,
	Page_Up,
	Page_Down,
	Left,
	Right,
	Home,
	End,
	Backspace,
	Delete,
	Enter,
	Escape,
	Tab,
}

// This frame's input, filled by the app from its backend. Keys include repeats.
Input :: struct {
	pointer:  [2]f32, // layout coordinates, as given to clay.SetPointerState
	down:     bool,
	pressed:  bool, // went down this frame
	released: bool,
	wheel:    f32, // lines, + = up
	time:     f64, // seconds, for double clicks
	text:     string, // typed UTF-8
	keys:     bit_set[Key],
}

Part :: enum u8 {
	None, // not a picker element
	Backdrop, // full-window float on Root (sized by the picker), captures the pointer
	Window, // column: size it
	Title, // box + text
	Bar, // row: Up button, path field
	Field, // path input frame (clipped)
	Field_Text, // text
	Caret, // box: size it
	Body, // row: list, scrollbar
	List, // clipped column (child gap forced to 0)
	Row,
	Row_Hot,
	Row_Selected,
	Icon_Dir, // empty boxes: size them, draw by part
	Icon_File,
	Icon_Drive,
	Name, // cell (grows, clipped) + text
	Name_Selected, // text of the selected row's name
	Size, // cell + text; fixed widths make columns
	Date,
	Empty, // box + text when nothing is listed
	Scrollbar, // track (column), shown when the list overflows: give it a width
	Scroll_Thumb, // give it a minimum height
	Footer, // row: hidden toggle, status, Cancel, OK
	Status, // box + text
	Status_Error, // text
	Button,
	Button_Hot,
	Button_Down,
	Button_On, // toggle that is on
	Button_Disabled,
}

Labels :: struct {
	up, open, select, cancel, hidden, empty, unreadable, not_found: string,
}

DEFAULT_LABELS :: Labels {
	up         = "Up",
	open       = "Open",
	select     = "Select",
	cancel     = "Cancel",
	hidden     = "Hidden",
	empty      = "Nothing here",
	unreadable = "Can't open this folder",
	not_found  = "Not found",
}

Measure_Proc :: proc "c" (text: clay.StringSlice, config: ^clay.TextElementConfig, user: rawptr) -> clay.Dimensions

// Looks, per part. The picker sets only what its behaviour needs (direction, clipping, scroll
// offsets, the floating root, growing cells); everything else is taken as given.
Style :: struct {
	decl:         [Part]clay.ElementDeclaration,
	text:         [Part]clay.TextElementConfig,
	labels:       Labels, // empty ones fall back to DEFAULT_LABELS
	measure:      Measure_Proc, // the function given to Clay (caret placement)
	measure_data: rawptr,
}

// Part of a render command (`cmd.userData`); .None for elements that aren't the picker's.
part_of :: proc(user_data: rawptr) -> Part {
	v := uintptr(user_data)
	return v <= uintptr(max(Part)) ? Part(v) : .None
}

// Handles input against last frame's layout and declares this frame's. nil while open.
layout :: proc(s: ^State, inp: Input, st: ^Style) -> Result {
	if !s.is_open {return nil}
	read_view(s, st)
	if r := frame_input(s, inp, st); r != nil {return r}
	emit(s, inp, st)
	if inp.released {s.active = 0}
	if !inp.down {s.drag = false}
	return nil
}

// ---- input ----

ID :: clay.ID

@(private)
read_view :: proc(s: ^State, st: ^Style) {
	if d := clay.GetElementData(ID("fp.row", u32(s.first_row))); d.found && d.boundingBox.height > 0 {
		s.row_h = d.boundingBox.height
	}
	if d := clay.GetElementData(ID("fp.list")); d.found {s.view_h = d.boundingBox.height}
	p := st.decl[.List].layout.padding
	s.content_h = f32(p.top) + f32(p.bottom) + f32(len(s.visible)) * s.row_h
}

@(private)
frame_input :: proc(s: ^State, inp: Input, st: ^Style) -> (r: Result) {
	pend := s.pend
	s.pend = {}
	switch pend.kind {
	case .None:
	case .Up: go_up(s)
	case .Select: select(s, pend.i)
	case .Activate: r = activate(s, pend.i)
	case .Ok: r = ok(s)
	case .Cancel: r = cancel(s)
	case .Toggle_Hidden: toggle_hidden(s)
	case .Caret: s.field.caret = caret_at(s, st, pend.x)
	}
	if r != nil {return}

	k := inp.keys
	if .Escape in k {return cancel(s)}
	if .Enter in k {
		if r = submit(s); r != nil {return}
	}
	if .Tab in k {complete(s)}
	page := max(1, int(s.view_h / max(s.row_h, 1)) - 1)
	if .Up in k {move_cursor(s, -1)}
	if .Down in k {move_cursor(s, 1)}
	if .Page_Up in k {move_cursor(s, -page)}
	if .Page_Down in k {move_cursor(s, page)}
	if field_edit(&s.field, inp.text, k & {.Left, .Right, .Home, .End, .Backspace, .Delete}) {field_changed(s)}

	rh := s.row_h > 0 ? s.row_h : 16
	if inp.wheel != 0 && clay.PointerOver(ID("fp.body")) {s.scroll -= inp.wheel * 3 * rh}
	if s.follow && s.row_h > 0 && s.cursor >= 0 {
		pad := st.decl[.List].layout.padding
		top := f32(pad.top) + f32(s.cursor) * s.row_h
		if top - f32(pad.top) < s.scroll {s.scroll = top - f32(pad.top)}
		if top + s.row_h + f32(pad.bottom) > s.scroll + s.view_h {s.scroll = top + s.row_h + f32(pad.bottom) - s.view_h}
	}
	s.follow = false
	s.scroll = clamp(s.scroll, 0, max(s.content_h - s.view_h, 0))
	field_follow(s, st)
	return
}

@(private)
text_w :: proc(st: ^Style, part: Part, s: string) -> f32 {
	if st.measure == nil || s == "" {return 0}
	c := st.text[part]
	return st.measure({length = i32(len(s)), chars = raw_data(s), baseChars = raw_data(s)}, &c, st.measure_data).width
}

@(private)
caret_w :: proc(st: ^Style) -> f32 {
	sz := st.decl[.Caret].layout.sizing.width
	return sz.type == .Fixed ? sz.constraints.sizeMinMax.min : 1
}

// Keeps the caret inside the field.
@(private)
field_follow :: proc(s: ^State, st: ^Style) {
	d := clay.GetElementData(ID("fp.field"))
	if !d.found {return}
	p := st.decl[.Field].layout.padding
	inner := d.boundingBox.width - f32(p.left) - f32(p.right)
	t := field_str(&s.field)
	pre := text_w(st, .Field_Text, t[:s.field.caret])
	cw := caret_w(st)
	if pre + cw - s.field_scroll > inner {s.field_scroll = pre + cw - inner}
	if pre < s.field_scroll {s.field_scroll = pre}
	full := text_w(st, .Field_Text, t) + cw
	if full - s.field_scroll < inner {s.field_scroll = max(full - inner, 0)}
	s.field_scroll = max(s.field_scroll, 0)
}

// Caret offset nearest to the pointer x.
@(private)
caret_at :: proc(s: ^State, st: ^Style, x: f32) -> int {
	d := clay.GetElementData(ID("fp.field"))
	t := field_str(&s.field)
	if !d.found {return len(t)}
	rel := x - d.boundingBox.x - f32(st.decl[.Field].layout.padding.left) + s.field_scroll
	best, best_d := 0, abs(rel)
	for i := 0; i < len(t); {
		_, w := utf8.decode_rune_in_string(t[i:])
		i += w
		if dd := abs(text_w(st, .Field_Text, t[:i]) - rel); dd < best_d {best, best_d = i, dd}
	}
	return best
}

// ---- layout ----

@(private)
close_el :: proc() {clay._CloseElement()}

@(private, deferred_none = close_el)
el :: proc(id: clay.ElementId, part: Part, d: clay.ElementDeclaration) -> bool {
	if id.id == 0 {clay._OpenElement()} else {clay._OpenElementWithId(id)}
	d := d
	d.userData = rawptr(uintptr(part))
	clay.ConfigureOpenElement(d)
	return true
}

@(private)
txt :: proc(st: ^Style, part: Part, s: string) {
	if s == "" {return}
	c := st.text[part]
	c.userData = rawptr(uintptr(part))
	clay.TextDynamic(s, c)
}

@(private)
spacer_h :: proc(h: f32) {
	if h <= 0 {return}
	clay._OpenElement()
	clay.ConfigureOpenElement({layout = {sizing = {clay.SizingGrow(), clay.SizingFixed(h)}}})
	clay._CloseElement()
}

@(private)
GROW :: clay.SizingAxis{type = .Grow}

@(private)
label_or :: proc(a, b: string) -> string {return a != "" ? a : b}

@(private)
button :: proc(s: ^State, st: ^Style, inp: Input, name, label: string, enabled := true, on := false) -> (clicked: bool) {
	id := ID(name)
	hot := enabled && !s.drag && clay.PointerOver(id)
	if hot && inp.pressed {s.active = id.id}
	held := s.active == id.id && inp.down
	if s.active == id.id && inp.released {clicked = hot && enabled}
	part: Part = !enabled ? .Button_Disabled : held && hot ? .Button_Down : hot ? .Button_Hot : on ? .Button_On : .Button
	if el(id, part, st.decl[part]) {txt(st, part, label)}
	return
}

@(private)
emit :: proc(s: ^State, inp: Input, st: ^Style) {
	lb := st.labels
	bd := st.decl[.Backdrop]
	bd.floating.attachTo = .Root
	bd.layout.sizing = {GROW, GROW} // a growing root float takes the whole layout
	bd.floating.pointerCaptureMode = .Capture
	if el(ID("fp.backdrop"), .Backdrop, bd) {
		w := st.decl[.Window]
		w.layout.layoutDirection = .TopToBottom
		if el(ID("fp.window"), .Window, w) {
			if s.opt.title != "" {
				if el({}, .Title, st.decl[.Title]) {txt(st, .Title, s.opt.title)}
			}
			bar := st.decl[.Bar]
			bar.layout.layoutDirection = .LeftToRight
			bar.layout.sizing.width = GROW
			if el(ID("fp.bar"), .Bar, bar) {
				if button(s, st, inp, "fp.up", label_or(lb.up, DEFAULT_LABELS.up), can_up(s)) {s.pend = {kind = .Up}}
				field_el(s, st, inp)
			}
			body := st.decl[.Body]
			body.layout.layoutDirection = .LeftToRight
			body.layout.sizing = {GROW, GROW}
			if el(ID("fp.body"), .Body, body) {
				list_el(s, st, inp)
				scrollbar_el(s, st, inp)
			}
			foot := st.decl[.Footer]
			foot.layout.layoutDirection = .LeftToRight
			foot.layout.sizing.width = GROW
			if el(ID("fp.footer"), .Footer, foot) {
				when !WINDOWS {
					if button(s, st, inp, "fp.hidden", label_or(lb.hidden, DEFAULT_LABELS.hidden), on = s.show_hidden) {s.pend = {kind = .Toggle_Hidden}}
				}
				sd := st.decl[.Status]
				sd.layout.sizing.width = GROW
				sd.clip.horizontal = true
				if el(ID("fp.status"), .Status, sd) {
					switch s.err {
					case .None: txt(st, .Status, status_text(s))
					case .Unreadable: txt(st, .Status_Error, label_or(lb.unreadable, DEFAULT_LABELS.unreadable))
					case .Not_Found: txt(st, .Status_Error, label_or(lb.not_found, DEFAULT_LABELS.not_found))
					}
				}
				if button(s, st, inp, "fp.cancel", label_or(lb.cancel, DEFAULT_LABELS.cancel)) {s.pend = {kind = .Cancel}}
				oklabel := s.opt.mode == .Open_Dir ? label_or(lb.select, DEFAULT_LABELS.select) : label_or(lb.open, DEFAULT_LABELS.open)
				if button(s, st, inp, "fp.ok", oklabel, ok_enabled(s)) {s.pend = {kind = .Ok}}
			}
		}
	}
}

@(private)
field_el :: proc(s: ^State, st: ^Style, inp: Input) {
	id := ID("fp.field")
	d := st.decl[.Field]
	d.layout.layoutDirection = .LeftToRight
	d.layout.sizing.width = GROW
	d.layout.childGap = 0
	d.clip = {horizontal = true, childOffset = {-s.field_scroll, 0}}
	if inp.pressed && !s.drag && clay.PointerOver(id) {s.pend = {kind = .Caret, x = inp.pointer.x}}
	t := field_str(&s.field)
	if el(id, .Field, d) {
		txt(st, .Field_Text, t[:s.field.caret])
		if el({}, .Caret, st.decl[.Caret]) {}
		txt(st, .Field_Text, t[s.field.caret:])
	}
}

@(private)
list_el :: proc(s: ^State, st: ^Style, inp: Input) {
	d := st.decl[.List]
	d.layout.layoutDirection = .TopToBottom
	d.layout.childGap = 0
	d.layout.sizing = {GROW, GROW}
	d.clip = {horizontal = true, vertical = true, childOffset = {0, -s.scroll}}
	n := len(s.visible)
	first, last := 0, min(n, 64) // until a row was measured
	if s.row_h > 0 {
		first = clamp(int(s.scroll / s.row_h), 0, n)
		last = clamp(first + int(s.view_h / s.row_h) + 2, 0, n)
	}
	s.first_row = first
	if el(ID("fp.list"), .List, d) {
		spacer_h(f32(first) * s.row_h)
		for vi in first ..< last {row_el(s, st, inp, vi)}
		spacer_h(f32(n - last) * s.row_h)
		if n == 0 {
			lb := st.labels
			msg := s.err == .Unreadable ? label_or(lb.unreadable, DEFAULT_LABELS.unreadable) : label_or(lb.empty, DEFAULT_LABELS.empty)
			if el({}, .Empty, st.decl[.Empty]) {txt(st, .Empty, msg)}
		}
	}
}

@(private)
row_el :: proc(s: ^State, st: ^Style, inp: Input, vi: int) {
	e := &s.entries[s.visible[vi]]
	id := ID("fp.row", u32(vi))
	hot := !s.drag && clay.PointerOver(id)
	if hot && inp.pressed {
		if s.last_i == vi && inp.time - s.last_t < DOUBLE_CLICK {
			s.pend = {kind = .Activate, i = vi}
			s.last_i = -1
		} else {
			s.pend = {kind = .Select, i = vi}
			s.last_i, s.last_t = vi, inp.time
		}
	}
	sel := vi == s.cursor
	part: Part = sel ? .Row_Selected : hot ? .Row_Hot : .Row
	d := st.decl[part]
	d.layout.layoutDirection = .LeftToRight
	d.layout.sizing.width = GROW
	if el(id, part, d) {
		icon: Part = e.kind == .File ? .Icon_File : s.dir == "" ? .Icon_Drive : .Icon_Dir
		if el({}, icon, st.decl[icon]) {}
		nd := st.decl[.Name]
		nd.layout.sizing.width = GROW
		nd.clip.horizontal = true
		if el({}, .Name, nd) {txt(st, sel ? .Name_Selected : .Name, e.name)}
		if el({}, .Size, st.decl[.Size]) {txt(st, .Size, e.size_text)}
		if el({}, .Date, st.decl[.Date]) {txt(st, .Date, e.date_text)}
	}
}

@(private)
scrollbar_el :: proc(s: ^State, st: ^Style, inp: Input) {
	view, content := s.view_h, s.content_h
	if view <= 0 || content <= view {return}
	tid, thid := ID("fp.track"), ID("fp.thumb")
	track_h := view
	if d := clay.GetElementData(tid); d.found {track_h = d.boundingBox.height}
	tmin := st.decl[.Scroll_Thumb].layout.sizing.height.constraints.sizeMinMax.min
	th := clamp(view * track_h / content, max(tmin, 4), track_h)
	room := max(track_h - th, 1)
	maxs := content - view
	if inp.pressed && clay.PointerOver(thid) {
		s.drag, s.drag_y0, s.drag_s0 = true, inp.pointer.y, s.scroll
	} else if inp.pressed && clay.PointerOver(tid) {
		if d := clay.GetElementData(thid); d.found {s.scroll += inp.pointer.y < d.boundingBox.y ? -view : view}
	}
	if s.drag && inp.down {s.scroll = s.drag_s0 + (inp.pointer.y - s.drag_y0) * maxs / room}
	td := st.decl[.Scrollbar]
	td.layout.layoutDirection = .TopToBottom
	td.layout.sizing.height = GROW
	td.layout.childGap = 0
	if el(tid, .Scrollbar, td) {
		spacer_h(clamp(s.scroll, 0, maxs) / maxs * room)
		thumb := st.decl[.Scroll_Thumb]
		thumb.layout.sizing = {GROW, clay.SizingFixed(th)}
		if el(thid, .Scroll_Thumb, thumb) {}
	}
}

