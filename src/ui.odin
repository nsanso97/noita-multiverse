package main

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import fp "filepicker"
import rl "vendor:raylib"

// Layout is in pixel units (see render.odin): 1 unit = one pixel of Noita's UI art.
// One spacing scale: SP1 2, SP2 4, SP3 6, SP4 8, SP5 12.
SP1 :: 2 // between rows, tight pairs
SP2 :: 4 // inside controls, icon to text
SP3 :: 6 // window margin, gaps between panels
SP4 :: 8 // inside panels, between detail blocks
SP5 :: 12 // dialog padding, between dialog groups
DETAIL_MIN_W :: 150
LIST_MIN_W :: 170
M :: SP3
G :: SP3
PAD :: SP4

// Derived from the active font's line height (set_metrics).
ROW_H: i32 = 19
BTN_H: i32 = 17
HDR_H: i32 = 29
TXT_H: i32 = 15 // one line of body text in the detail pane

ui_modal: bool // main window ignores input while a dialog is open

Source :: enum {
	Stored,
	Recent,
}

Row_Kind :: enum {
	Header,
	Item,
	Hint,
}

Row :: struct {
	kind:  Row_Kind,
	id:    string, // header: section id
	title: string, // header title, hint text
	count: int,
	open:  bool,
	e:     ^Entry,
	src:   Source,
	gap:   bool, // space above a header
}

// ---- text helpers ----

tw :: proc(s: string) -> i32 {return text_w(.Text, s)}

fit :: proc(s: string, w: i32) -> string {
	if tw(s) <= w {return s}
	n := len(s)
	for n > 0 {
		n -= 1
		for n > 0 && (s[n] & 0xC0) == 0x80 {n -= 1}
		t := strings.concatenate({s[:n], "..."}, context.temp_allocator)
		if tw(t) <= w {return t}
	}
	return ""
}

// ---- time ----

parse_created :: proc(s: string) -> (t: time.Time, ok: bool) {
	if len(s) < 19 {return}
	n :: proc(s: string) -> int {v, _ := strconv.parse_int(s); return v}
	return time.components_to_time(n(s[0:4]), n(s[5:7]), n(s[8:10]), n(s[11:13]), n(s[14:16]), n(s[17:19]))
}

rel_time :: proc(created: string) -> string {
	t, ok := parse_created(created)
	if !ok {return ""}
	now := time.time_add(time.now(), local_offset)
	when HARNESS {if f, ok := harness_now(); ok {now = f}}
	secs := int(time.duration_seconds(time.diff(t, now)))
	switch {
	case secs < 60: return "now"
	case secs < 3600: return fmt.tprintf("%dm ago", secs / 60)
	case secs < 86400: return fmt.tprintf("%dh ago", secs / 3600)
	case secs < 30 * 86400: return fmt.tprintf("%dd ago", secs / 86400)
	}
	return created[:10]
}

// "21:41" today, "12-05 21:41" otherwise.
short_time :: proc(created: string) -> string {
	if len(created) < 16 {return created}
	if created[:10] == now_str()[:10] {return created[11:16]}
	return fmt.tprintf("%s %s", created[5:10], created[11:16])
}

display_name :: proc(e: ^Entry, src: Source) -> string {
	if src == .Stored {return e.name}
	return short_time(e.meta.created)
}

load_action :: proc(e: ^Entry, src: Source) -> Action {
	a := Action{type = .Load, entry = e^}
	switch src {
	case .Stored:
	case .Recent: a.entry.name = fmt.tprintf("backup %s", e.meta.created)
	}
	return a
}

// ---- tooltips (Noita's info box: icon, dim label, right-aligned value) ----

Tip_Kind :: enum {
	Title,
	Stat,
	Text,
	Gap,
}

Tip_Line :: struct {
	kind:         Tip_Kind,
	text, value:  string,
	col, vcol:    Color,
	icon:         string, // data.wak png path
	b:            Bmp,
	use_b:        bool,
}

tip_lines: [dynamic]Tip_Line

tip_anchor: Rect // when w > 0 the tip sits beside this rect instead of at the cursor

tip_begin :: proc(anchor := Rect{}) {
	tip_lines = make([dynamic]Tip_Line, context.temp_allocator)
	tip_anchor = anchor
}
tip_title :: proc(s: string, icon := "", c := COL_WHITE) {append(&tip_lines, Tip_Line{kind = .Title, text = s, col = c, icon = icon})}
tip_text :: proc(s: string, c := COL_TEXT) {append(&tip_lines, Tip_Line{kind = .Text, text = s, col = c})}
tip_gap :: proc() {append(&tip_lines, Tip_Line{kind = .Gap})}
tip_stat :: proc(label, value: string, icon := "", vc := COL_WHITE) {
	append(&tip_lines, Tip_Line{kind = .Stat, text = label, value = value, col = COL_DIM, vcol = vc, icon = icon})
}

TIP_PAD :: SP3

// ---- widgets ----

Btn :: enum {
	Normal,
	Primary,
	Danger,
	Default, // a dialog's default button
}

btn_w :: proc(label: string) -> i32 {return tw(label) + 2 * SP4}

btn_style :: proc(style: Btn, hover, down, enabled: bool) -> (fill, line, text: Color) {
	fill, line, text = COL_BOX_FILL, COL_GRAY_LINE, COL_TEXT
	switch style {
	case .Normal:
		if hover {line, text = COL_GRAY_HOT, COL_WHITE}
	case .Primary:
		line, text = COL_GOLD_LINE, COL_GOLD
		if hover {line, text = COL_GOLD, COL_WHITE}
	case .Danger:
		line, text = {166, 70, 56, 255}, COL_RED
		if hover {line, text = COL_RED, COL_WHITE}
	case .Default:
		line, text = COL_GRAY_HOT, COL_WHITE
		if hover {line = COL_WHITE}
	}
	if down {fill = COL_GOLD_FILL}
	if !enabled {fill, line, text = COL_BOX_FILL, {59, 54, 47, 255}, COL_DISABLED}
	return
}

INPUT_PAD :: SP3 // horizontal inner padding of every text input

// ---- main layout ----

section_open :: proc(app: ^App, id: string, def: bool) -> bool {
	v, ok := app.open_sections[id]
	return ok ? v : def
}

lower :: proc(s: string) -> string {return strings.to_lower(s, context.temp_allocator)}

add_section :: proc(app: ^App, rows: ^[dynamic]Row, f, id, title: string, src: Source, es: []^Entry, def_open: bool, hint := "", first := false) {
	shown := make([dynamic]^Entry, context.temp_allocator)
	for e in es {
		if f == "" || strings.contains(lower(display_name(e, src)), f) || strings.contains(lower(e.meta.created), f) || strings.contains(lower(e.meta.note), f) || strings.contains(lower(e.meta.run), f) {
			append(&shown, e)
		}
	}
	if len(shown) == 0 && (f != "" || hint == "") {return}
	open := f != "" || section_open(app, id, def_open)
	append(rows, Row{kind = .Header, id = id, title = title, count = len(shown), open = open, gap = !first})
	if !open {return}
	if len(shown) == 0 {append(rows, Row{kind = .Hint, title = hint})}
	for e in shown {append(rows, Row{kind = .Item, e = e, src = src})}
}

build_rows :: proc(app: ^App) -> []Row {
	rows := make([dynamic]Row, context.temp_allocator)
	f := lower(field_str(&app.filter))
	collect :: proc(es: []Entry) -> []^Entry {
		out := make([dynamic]^Entry, context.temp_allocator)
		for &e in es {append(&out, &e)}
		return out[:]
	}
	add_section(app, &rows, f, "recent", "Recent", .Recent, collect(app.lists.recent[:]), true, first = true)
	add_section(app, &rows, f, "stored", "Saves", .Stored, collect(app.lists.named[:]), true, "Empty")
	return rows[:]
}

ui :: proc(app: ^App) -> (act: Action) {
	busy := app.job != nil
	ui_modal = app.confirm != nil || app.more_open || fp.is_open(&picker)
	more.valid = false
	typing := gui.focus != 0
	if ui_modal && gui.focus != eid("confirm.name").id {gui.focus = 0}
	tip_begin()

	is_kind := app.tab == .Runs
	rows: []Row
	if is_kind {rows = build_rows(app)}

	if box(eid("main"), {w = sz_fixed(gui.w), h = sz_fixed(gui.h), dir = .Column, pad = pad_all(M), gap = G}) {
		if a := header(app, busy); a.type != .None {act = a}
		tabs_row(app, is_kind)
		if is_kind {
			bw := gui.w - 2 * M
			lw := clamp(bw * 2 / 5, 170, 260)
			if box(ID_ANON, {w = sz_grow(), h = sz_grow(), gap = G}) {
				if a := list_pane(app, lw, rows, typing); a.type != .None {act = a}
				if a := detail_pane(app, bw - lw - G, rows); a.type != .None {act = a}
			}
		} else {
			settings_tab(app)
		}
		log_strip(app)
	}
	if ui_modal {act = {}}
	return
}

// Smallest window (units) that fits every screen with the active font: header, tabs, list plus
// detail, settings rows and the confirm dialog, from the same constants and text metrics as the layout.
min_ui_size :: proc() -> (w, h: i32) {
	pill :: proc(s: string) -> i32 {return 5 + 6 + tw(s) + SP5}
	hdr := 2 * PAD + 2 * SP1 + pill("Noita") + pill("Proxy") + btn_w("Play") + SP2 + btn_w("Play EW") + G + tw("Saving...")
	tabs: i32 = 120 + SP2 // filter
	for t in Tab {tabs += tw(TAB_LABELS[t]) + 2 * SP4 + 2 + SP2}
	detail := 2 * PAD + btn_w("Load") + btn_w("Restore progress") + 2 * (BTN_H + SP2) + 2 * SP2
	detail = max(detail, DETAIL_MIN_W)
	panes := LIST_MIN_W + G + detail
	LW :: 90
	settings := 2 * PAD + SB_W + SP2 + LW + SP1 + max(110, 70 + SP1 + SP3 + tw("0 = auto (0.00)"))
	w = 2 * M + max(hdr, tabs, panes, settings, 200)
	// dialog: title, 3 warning rows, name field or check, buttons
	dlg := 2 * DLG_PAD + TXT_H + SP3 + 3 * (max(LINE_H, 18) + SP2) + SP2 + BTN_H + SP3 + SP3 + BTN_H
	// main column: header, tabs, panes (name row plus five rows), log strip
	main := HDR_H + BTN_H + (PAD * 2 + BTN_H + SP4 + 5 * ROW_H) + BTN_H + 3 * G
	h = 2 * M + max(dlg, main)
	return
}

// Pill: 5x5 dot and name, `SP5` after.
status :: proc(text: string, on: bool) {
	if box(ID_ANON, {h = sz_fixed(BTN_H), ay = .Center}) {
		if box(ID_ANON, {w = sz_fixed(5), h = sz_fixed(5), bg = on ? COL_GREEN : COL_DISABLED}) {}
		spacer(6, 1)
		label(text, on ? COL_TEXT : COL_DIM)
		spacer(SP5, 1)
	}
}

header :: proc(app: ^App, busy: bool) -> (act: Action) {
	hdr := Box{w = sz_grow(), h = sz_fixed(HDR_H), pad = {PAD, PAD, 0, 0}, ay = .Center, paint = {kind = .Shape, shape = .Panel_Gray, c0 = COL_WHITE}}
	if box(eid("hdr"), hdr) {
		spacer(SP1, 1)
		status("Noita", app.running.noita)
		if app.settings.proxy_exe != "" || app.running.proxy {status("Proxy", app.running.proxy)}
		spacer(0, 1)
		if busy {
			label(fmt.tprintf("%s...", app.job.label), COL_GOLD)
			spacer(G, 1)
		}
		starting := launch_cooling(app, rl.GetTime())
		idle := !app.running.noita && !busy && app.confirm == nil && !starting
		why := play_block(app)
		if starting {why = "Starting..."}
		if button_el("Play", "Play", btn_w("Play"), .Normal, idle && why == "") {act = {type = .Play}}
		if why != "" && hover_el(eid("Play")) {tip_begin(); tip_text(why)}
		spacer(SP2, 1)
		why = starting ? "Starting..." : play_ew_block(app)
		if button_el("Play EW", "Play EW", btn_w("Play EW"), .Normal, idle && why == "" && !app.running.proxy) {act = {type = .Play, ew = true}}
		if why != "" && hover_el(eid("Play EW")) {tip_begin(); tip_text(why)}
	}
	return
}

tabs_row :: proc(app: ^App, is_kind: bool) {
	if box(ID_ANON, {w = sz_grow(), h = sz_fixed(BTN_H), gap = SP2}) {
		for t in Tab {
			text := TAB_LABELS[t]
			e := eid(fmt.tprintf("tab.%s", text))
			it := interact(e)
			active := app.tab == t
			line := active ? COL_GRAY_SEL : it.hot ? COL_GRAY_HOT : COL_GRAY_LINE
			fill := active ? COL_BOX_FILL : Color{0, 0, 0, 153}
			if box(e, {w = sz_fixed(tw(text) + 2 * SP4 + 2), h = sz_fixed(BTN_H), ax = .Center, ay = .Center, paint = {kind = .Boxed, shape = .Box, c0 = fill, c1 = line}}) {
				label(text, active ? COL_GOLD : it.hot ? COL_WHITE : COL_DIM)
			}
			if it.clicked && !active {
				app.tab = t
				app.selected = ""
			}
		}
		if is_kind {
			spacer(0, 1)
			if box(ID_ANON, {w = sz_fixed(120), h = sz_fixed(BTN_H)}) {text_field("filter", &app.filter, "Filter")}
		}
	}
}

log_strip :: proc(app: ^App) {
	if app.log_open {
		if box(ID_ANON, {w = sz_grow(), h = sz_fixed(90), pad = pad_all(PAD), paint = {kind = .Shape, shape = .Panel_Gray, c0 = COL_WHITE}}) {
			if scroll_view("log", {w = sz_grow(), gap = SP1}) {
				for l in app.log {
					if box(ID_ANON, {w = sz_grow(), h = sz_fixed(LINE_H + SP1)}) {label(l, strings.contains(l, "Error") ? COL_RED : COL_DIM)}
				}
			}
		}
		if app.log_seen != len(app.log) {
			app.log_seen = len(app.log)
			scroll_bottom("log")
		}
	}
	e := eid("logstrip")
	it := interact(e)
	last := len(app.log) > 0 ? app.log[len(app.log) - 1] : ""
	bad := strings.contains(last, "Error")
	if box(e, {w = sz_grow(), h = sz_fixed(BTN_H), pad = {PAD, PAD, 0, 0}, ay = .Center}) {
		label(fit(last, gui.w - 2 * M - 2 * PAD - 12), bad ? COL_RED : it.hot ? COL_TEXT : COL_DIM)
		spacer(0, 1)
		bmp_el(app.log_open ? .Arrow_D : .Arrow_R, it.hot ? COL_WHITE : COL_DIM, 7, BTN_H)
	}
	if it.clicked {
		app.log_open = !app.log_open
		app.log_seen = -1
	}
}

// Section header: arrow, title, dim count right-aligned.
section_el :: proc(id, title: string, count: int, open: bool) -> bool {
	e := eid(fmt.tprintf("sec.%s", id))
	it := interact(e)
	c := it.hot ? COL_WHITE : COL_GOLD
	if box(e, {w = sz_grow(), h = sz_fixed(ROW_H), ay = .Center}) {
		bmp_el(open ? .Arrow_D : .Arrow_R, c, 7, ROW_H)
		spacer(5, 1)
		label(title, c)
		spacer(0, 1)
		label(fmt.tprintf("%d", count), COL_DIM)
	}
	return it.clicked
}

list_pane :: proc(app: ^App, lw: i32, rows: []Row, typing: bool) -> (act: Action) {
	_, have_live := live(app)
	pane := Box{w = sz_fixed(lw), h = sz_grow(), dir = .Column, pad = pad_all(PAD), gap = SP4, paint = {kind = .Shape, shape = .Panel_Gray, c0 = COL_WHITE}}
	if box(eid("list"), pane) {
		// Rows stop PAD short of the scrollbar.
		view, cont, found := scroll_extent("rows")
		rw := lw - 2 * PAD - (found && cont > view ? SB_W + PAD : 0)
		// keyboard
		sel_i := -1
		for r, i in rows {if r.kind == .Item && r.e.path == app.selected {sel_i = i}}
		if !typing && !ui_modal {
			step := 0
			if key_pressed_repeat(.DOWN) {step = 1} else if key_pressed_repeat(.UP) {step = -1}
			if step != 0 {
				i := sel_i
				for {
					i += step
					if i < 0 || i >= len(rows) {break}
					if rows[i].kind == .Item {
						delete(app.selected, heap)
						app.selected = strings.clone(rows[i].e.path, heap)
						app.scroll_to_sel = true
						sel_i = i
						break
					}
				}
				if sel_i < 0 {
					for r in rows {if r.kind == .Item {
						app.selected = strings.clone(r.e.path, heap)
						app.scroll_to_sel = true
						break
					}}
				}
			}
			if key_pressed(.ENTER) && sel_i >= 0 && app.job == nil {act = load_action(rows[sel_i].e, rows[sel_i].src)}
		}
		if app.scroll_to_sel { // from last frame's rect, before the view reads its offset
			for r in rows {
				if r.kind == .Item && r.e.path == app.selected {
					if rr, ok := element_rect(eid(r.e.path)); ok {
						scroll_reveal("rows", rr)
						app.scroll_to_sel = false
					}
				}
			}
		}
		if scroll_view("rows", {w = sz_grow(), gap = SP1}, PAD) {
			for r in rows {
				switch r.kind {
				case .Header:
					if r.gap {spacer(1, SP3)}
					if section_el(r.id, r.title, r.count, r.open) {app.open_sections[strings.clone(r.id, heap)] = !r.open}
				case .Hint:
					if box(ID_ANON, {w = sz_grow(), h = sz_fixed(ROW_H), pad = {12, 0, 0, 0}, ay = .Center}) {label(r.title, COL_DIM)}
				case .Item:
					id := eid(r.e.path)
					if item_row(app, id, rw, r) {
						now := rl.GetTime()
						if app.click_path == r.e.path && now - app.click_time < 0.5 && app.job == nil {
							act = load_action(r.e, r.src)
							app.click_path = ""
						} else {
							delete(app.click_path, heap)
							app.click_path = strings.clone(r.e.path, heap)
							app.click_time = now
						}
						delete(app.selected, heap)
						app.selected = strings.clone(r.e.path, heap)
					}
				}
			}
		}
	}
	return
}

EW_W :: 11 // the EW icon

// EW icon after a name: gold with `save_state/`, else gray. Hover says which.
ew_icon :: proc(name: string, e: ^Entry, h: i32) {
	has := e.meta.state_hash != ""
	id := eid(name)
	if box(id, {w = sz_fixed(SP3 + EW_W), h = sz_fixed(h), pad = {SP3, 0, 0, 0}, ay = .Center}) {
		bmp_el(.EW, has ? COL_GOLD : COL_GRAY_LINE)
	}
	if hover_el(id) {tip_begin(); tip_text(has ? "Entangled Worlds: world saved" : "Entangled Worlds: no world saved yet")}
}

// One list row, styled like Noita's save banners: flat fill, shade strip, 1px hover outline.
item_row :: proc(app: ^App, id: Id, rw: i32, row: Row) -> bool {
	e := row.e
	selected := app.selected == e.path
	it := interact(id)
	line := selected ? COL_GOLD_LINE : it.hot ? COL_ROW_HOT : Color{}
	rel := rel_time(e.meta.created)
	name := fit(display_name(e, row.src), rw - 3 * SP4 - tw(rel) - (e.meta.ew ? EW_W + SP3 : 0))
	if box(id, {w = sz_grow(), h = sz_fixed(ROW_H), dir = .Column, paint = {kind = .Row, c0 = COL_ROW, c1 = COL_ROW_SHADE, c2 = line}}) {
		if box(ID_ANON, {w = sz_grow(), h = sz_fixed(ROW_H - 2), pad = {SP4, SP4, 0, 0}, ay = .Center}) {
			label(name, selected || it.hot ? COL_WHITE : COL_TEXT)
			if e.meta.ew {ew_icon(fmt.tprintf("%s.ew", e.path), e, ROW_H - 2)}
			spacer(0, 1)
			label(rel, COL_DIM)
		}
	}
	return it.clicked
}

// ---- detail pane ----

BLEED :: 3 // the scroll view reaches this far past the content: room for the slot hover frame

detail_pane :: proc(app: ^App, w: i32, rows: []Row) -> (act: Action) {
	var_row: ^Row
	for &r in rows {if r.kind == .Item && r.e.path == app.selected {var_row = &r}}
	pane := Box{w = sz_grow(), h = sz_grow(), dir = .Column, paint = {kind = .Shape, shape = .Panel_Gray, c0 = COL_WHITE}}
	if box(eid("detail"), pane) {
		if var_row == nil {
			if box(ID_ANON, {w = sz_grow(), h = sz_grow(), ax = .Center, ay = .Center}) {label("Select a save", COL_DIM)}
			return
		}
		e := var_row.e
		src := var_row.src
		iw := w - 2 * PAD
		spacer(1, PAD)
		// title: name left; clock + age right
		rel := rel_time(e.meta.created)
		agew := 12 + tw(rel)
		if box(ID_ANON, {w = sz_grow(), h = sz_fixed(TXT_H), pad = {PAD, PAD, 0, 0}, ay = .Center}) {
			label(fit(display_name(e, src), iw - agew - SP4 - (e.meta.ew ? EW_W + SP3 : 0)), COL_WHITE)
			if e.meta.ew {ew_icon("detail.ew", e, TXT_H)}
			spacer(0, 1)
			age := eid("detail.age")
			if box(age, {h = sz_fixed(TXT_H), ay = .Center}) {
				bmp_el(.Clock, COL_DIM, 7, TXT_H)
				spacer(5, 1)
				label(rel, COL_DIM)
			}
			if hover_el(age) {
				tip_begin()
				tip_text(e.meta.created[:min(16, len(e.meta.created))])
				if e.meta.note != "" {tip_text(e.meta.note, COL_DIM)}
			}
		}
		if e.meta.run != "" && e.meta.run != "unknown" {
			if box(ID_ANON, {w = sz_grow(), h = sz_fixed(LINE_H), pad = {PAD, PAD, 0, 0}}) {
				spacer(0, 1)
				label(e.meta.run, COL_DISABLED)
			}
		}
		{
			spacer(1, SP4 - BLEED)
			if box(ID_ANON, {w = sz_grow(), h = sz_grow(), pad = {PAD - BLEED, PAD, 0, 0}}) {
				// Fixed content width: the bar's room is always reserved.
				cw := iw - BLEED - SB_W - SP2
				if scroll_view("details", {w = sz_fixed(cw + 2 * BLEED), pad = pad_all(BLEED), gap = SP1}) {
					draw_run_details(app, e, cw)
					draw_mods(app, e, cw)
					draw_progress(app, e, cw)
				}
			}
			spacer(1, SP4 - BLEED)
		}
		// actions
		_, have_live := live(app)
		ok := have_live && app.job == nil && can_load(app)
		if box(ID_ANON, {w = sz_grow(), h = sz_fixed(BTN_H), pad = {PAD, PAD, 0, 0}, gap = SP2}) {
			if button_el("Load", "Load", btn_w("Load"), .Primary, ok) {act = load_action(e, src)}
			if !can_load(app) && hover_el(eid("Load")) {tip_begin(); tip_text(load_block_reason(app.running))}
			if src == .Stored {
				if icon_el("Rename", .Pencil, .Normal, app.job == nil) {act = {type = .Rename, entry = e^}}
			} else {
				if icon_el("Save", .Save, .Normal, app.job == nil) {act = {type = .Save, entry = e^}}
			}
			spacer(0, 1)
			if has_progress(e^) {
				if button_el("Restore progress", "Restore progress", btn_w("Restore progress"), .Normal, ok) {
					act = load_action(e, src)
					act.progress = true
				}
				if !can_load(app) && hover_el(eid("Restore progress")) {tip_begin(); tip_text(load_block_reason(app.running))}
			}
			if icon_el("More", .Dots, .Normal, app.job == nil) {app.more_open = true}
		}
		spacer(1, PAD)
		if mr, found := element_rect(eid("More")); found {
			more.valid, more.anchor = true, mr
			more.act = {type = .Delete, entry = e^, stored = src == .Stored}
		}
		if app.more_open {tip_begin()}
	}
	return
}

// ---- settings ----

ui_scale_edit: Field

settings_tab :: proc(app: ^App) {
	LW :: 90
	fw := gui.w - 2 * M - 2 * PAD - LW - SP4 - SB_W - SP2 // the bar's room is reserved
	if box(eid("settings.panel"), {w = sz_grow(), h = sz_grow(), dir = .Column, pad = pad_all(PAD), gap = SP4, paint = {kind = .Shape, shape = .Panel_Gray, c0 = COL_WHITE}}) {
		if scroll_view("settings", {w = sz_grow(), gap = SP1}) {
			name :: proc(s: string) {
				if box(ID_ANON, {w = sz_fixed(LW), h = sz_fixed(BTN_H), pad = {SP2, 0, 0, 0}, ay = .Center}) {label(s, COL_TEXT)}
			}
			// `hint` replaces the "auto: ..." placeholder; `browse` adds a Browse button (returns its click).
			row :: proc(id, s: string, f: ^Field, auto: string, fw: i32, hint := "", browse := false) -> (clicked: bool) {
				if box(ID_ANON, {h = sz_fixed(BTN_H), gap = SP1}) {
					name(s)
					bw := browse ? btn_w("Browse") : 0
					if box(ID_ANON, {w = sz_fixed(fw - (browse ? bw + SP1 : 0)), h = sz_fixed(BTN_H)}) {
						h := hint != "" ? hint : auto == "" ? "auto: none" : fmt.tprintf("auto: %s", auto)
						text_field(id, f, h)
					}
					if browse {clicked = button_el(fmt.tprintf("%s.browse", id), "Browse", bw)}
				}
				return
			}
			// Folder row; Browse starts at the typed path, else the auto value.
			dir_row :: proc(id, s: string, f: ^Field, auto: string, fw: i32, title: string) {
				if row(id, s, f, auto, fw, browse = true) {picker_open(f, {mode = .Open_Dir, title = title, start = field_str(f) != "" ? field_str(f) : auto})}
			}
			dir_row("set.data", "App data", &app.f_data, default_app_dir(), fw, "App data folder")
			dir_row("set.root", "Saves", &app.f_root, detect_save_root_cached(), fw, "Noita save folder (Nolla_Games_Noita)")
			dir_row("set.install", "Noita", &app.f_install, app.install_dir, fw, "Noita install folder")
			spacer(1, SP2)
			dir_row("set.ew", "EW states", &app.f_ew, default_ew_state(field_str(&app.f_proxy)), fw, "Entangled Worlds save_state folder")
			if row("set.proxy", "EW proxy", &app.f_proxy, "", fw, hint = "not set", browse = true) {
				picker_open(&app.f_proxy, {title = "Entangled Worlds proxy" })
			}
			spacer(1, SP2)
			launch_rows(app, fw)
			spacer(1, SP2)
			if box(ID_ANON, {h = sz_fixed(BTN_H), gap = SP1}) {
				name("UI scale")
				number_field("set.scale", &app.f_scale, 70, 0.05, &ui_scale_edit)
				if box(ID_ANON, {h = sz_fixed(BTN_H), pad = {SP3, 0, 0, 0}, ay = .Center}) {label(fmt.tprintf("0 = auto (%v)", resolve_scale(0, os_scale)), COL_DIM)}
			}
			if box(ID_ANON, {h = sz_fixed(BTN_H), gap = SP1}) {
				name("Font")
				if button_el("set.font", FONT_DEFS[app.f_font].label, 170) {app.f_font = font_next(app.f_font, app.install_dir != "")}
				if hover_el(eid("set.font")) {tip_begin(); tip_text("Click to cycle")}
			}
			app.f_scale = clamp(app.f_scale, 0, 4)
		}
		if button_el("Apply", "Apply", btn_w("Apply"), .Primary) {form_apply(app)}
	}
}

// Greedy wrap to `w` units: at spaces, else inside a long word.
wrap_lines :: proc(s: string, w: i32) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	rest := s
	for len(rest) > 0 {
		n, last_sp := 0, -1
		for n < len(rest) {
			m := n + 1
			for m < len(rest) && (rest[m] & 0xC0) == 0x80 {m += 1}
			if tw(rest[:m]) > w && n > 0 {break}
			if rest[n] == ' ' {last_sp = n}
			n = m
		}
		cut := n
		if n < len(rest) && last_sp > 0 {cut = last_sp}
		append(&out, rest[:cut])
		rest = rest[cut:]
		for len(rest) > 0 && rest[0] == ' ' {rest = rest[1:]}
	}
	return out[:]
}

// The proxy splits --launch-cmd with POSIX rules on every OS.
when ODIN_OS == .Windows {
	EW_CMD_TIP :: "parsed by the proxy with POSIX quoting: use / or quote backslashes"
} else {
	EW_CMD_TIP :: ""
}

// Radio groups for the Play and Play EW commands. `fw` is the width right of the name column.
launch_rows :: proc(app: ^App, fw: i32) {
	LW :: 90
	name :: proc(s: string) {
		if box(ID_ANON, {w = sz_fixed(LW), h = sz_fixed(BTN_H), pad = {SP2, 0, 0, 0}, ay = .Center}) {label(s, COL_TEXT)}
	}
	blank :: proc() {spacer(LW, 1)}
	// Radio plus a text field after it; true when the radio was clicked.
	custom :: proc(id, text: string, on: bool, f: ^Field, fw: i32, tip := "") -> (clicked: bool) {
		rw := radio_w(text)
		clicked = radio_el(id, text, on)
		spacer(SP3, 1)
		if box(ID_ANON, {w = sz_fixed(fw - rw - SP3 - 2 * SP1), h = sz_fixed(BTN_H)}) {text_field(fmt.tprintf("%s.cmd", id), f, "command line", enabled = on)}
		if tip != "" && hover_el(eid(fmt.tprintf("%s.cmd", id))) {tip_begin(); tip_text(tip)}
		return
	}
	if box(ID_ANON, {h = sz_fixed(BTN_H), gap = SP1}) {
		name("Play")
		if radio_el("set.noita.steam", "Launch through Steam", app.f_noita_mode == .Steam) {app.f_noita_mode = .Steam}
	}
	if box(ID_ANON, {h = sz_fixed(BTN_H), gap = SP1}) {
		blank()
		if custom("set.noita.custom", "Custom", app.f_noita_mode == .Custom, &app.f_noita_cmd, fw) {app.f_noita_mode = .Custom}
	}
	spacer(1, SP2)
	if box(ID_ANON, {h = sz_fixed(BTN_H), gap = SP1}) {
		name("Play EW")
		if radio_el("set.ew.default", "Default", app.f_ew_mode == .Default) {app.f_ew_mode = .Default}
	}
	if box(ID_ANON, {h = sz_fixed(BTN_H), gap = SP1}) {
		blank()
		if radio_el("set.ew.steam", "Match Steam's command", app.f_ew_mode == .Steam) {app.f_ew_mode = .Steam}
	}
	if app.f_ew_mode == .Steam {
		cmd, err, ready := steam_cmd_cached()
		text, col := ready ? cmd : "Reading Steam's command...", COL_DIM
		if e, bad := err.?; bad {text, col = e, COL_RED}
		ind := i32(9 + SP4)
		if box(ID_ANON, {dir = .Column, pad = {u16(LW + SP1 + ind), 0, u16(SP1), u16(SP1)}}) {
			for l in wrap_lines(text, fw - ind) {
				if box(ID_ANON, {h = sz_fixed(LINE_H + SP1)}) {label(l, col)}
			}
		}
	}
	if box(ID_ANON, {h = sz_fixed(BTN_H), gap = SP1}) {
		blank()
		if custom("set.ew.custom", "Custom", app.f_ew_mode == .Custom, &app.f_ew_cmd, fw, EW_CMD_TIP) {
			app.f_ew_mode = .Custom
			if field_str(&app.f_ew_cmd) == "" { // start from what Steam would run
				if cmd, err := steam_cmd(app.install_dir); err == nil {
					if !field_set(&app.f_ew_cmd, cmd) {
						app_log(app, fmt.tprintf("Error: Steam command too long for the Custom field (%d bytes, max %d)", len(cmd), len(app.f_ew_cmd.buf)))
					}
				}
			}
		}
	}
}

// Steam's command is built from several files, so a worker reads them on each poll tick (when the
// header or settings need it) and the UI only reads the cache. Apply invalidates it.
Steam_Cmd_Job :: struct {
	thread:   ^thread.Thread,
	install:  string, // heap copy
	gen:      int, // cache generation when started
	cmd, err: string, // heap, written by the worker
	done:     bool,
}

steam_cmd_cache: struct {
	have:     bool,
	gen:      int, // bumped by invalidate; results of older generations are dropped
	cmd, err: string, // heap, main thread only
	job:      ^Steam_Cmd_Job,
}

steam_cmd_invalidate :: proc() {
	steam_cmd_cache.gen += 1
	steam_cmd_cache.have = false
}

// Joins a finished worker and takes its result; main thread, each frame.
steam_cmd_poll :: proc() {
	c := &steam_cmd_cache
	j := c.job
	if j == nil || !sync.atomic_load(&j.done) {return}
	thread.join(j.thread)
	thread.destroy(j.thread)
	if j.gen == c.gen {
		delete(c.cmd, heap)
		delete(c.err, heap)
		c.cmd, c.err, c.have = j.cmd, j.err, true
	} else {
		delete(j.cmd, heap)
		delete(j.err, heap)
	}
	delete(j.install, heap)
	free(j, heap)
	c.job = nil
}

// Starts a refresh when the command is wanted and none runs; main thread, each poll tick.
steam_cmd_tick :: proc(app: ^App) {
	c := &steam_cmd_cache
	if c.job != nil || (ew_launch(app.settings) != .Steam && app.f_ew_mode != .Steam) {return}
	j := new(Steam_Cmd_Job, heap)
	j.install = strings.clone(app.install_dir, heap)
	j.gen = c.gen
	j.thread = thread.create_and_start_with_poly_data(j, proc(j: ^Steam_Cmd_Job) {
		context.allocator = heap
		cm, e := steam_cmd(j.install)
		j.cmd = strings.clone(cm, heap)
		if m, bad := e.?; bad {j.err = strings.clone(m, heap)}
		sync.atomic_store(&j.done, true)
	})
	c.job = j
}

// The cached command and error; `ready` is false until the first read finished.
steam_cmd_cached :: proc() -> (cmd: string, err: Err, ready: bool) {
	c := &steam_cmd_cache
	if !c.have {return "", nil, false}
	if c.err != "" {return c.cmd, c.err, true}
	return c.cmd, nil, true
}

// Why Play can't start (settings), "" if it can.
play_block :: proc(app: ^App) -> string {
	if noita_launch(app.settings) == .Custom && strings.trim_space(app.settings.noita_cmd) == "" {return "Noita command is empty: set it in Settings"}
	return ""
}

play_ew_block :: proc(app: ^App) -> string {
	if app.settings.proxy_exe == "" {return "EW proxy path not set: set it in Settings"}
	switch ew_launch(app.settings) {
	case .Default:
	case .Steam:
		_, e, _ := steam_cmd_cached()
		if m, bad := e.?; bad {return m}
	case .Custom: if strings.trim_space(app.settings.ew_cmd) == "" {return "EW launch command is empty: set it in Settings"}
	}
	return ""
}

// Detection scans Steam libraries; do it once per second at most.
detect_cache: struct {
	at:    f64,
	value: string,
}

detect_save_root_cached :: proc() -> string {
	now := rl.GetTime()
	if detect_cache.at == 0 || now - detect_cache.at > 1 {
		delete(detect_cache.value, heap)
		detect_cache.value = strings.clone(detect_save_root(), heap)
		detect_cache.at = now
	}
	return detect_cache.value
}
