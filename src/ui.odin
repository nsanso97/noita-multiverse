package main

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"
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
	Autosave,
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

short_kind :: proc(k: Kind) -> string {
	switch k {
	case .Run: return "run"
	case .Unlocks: return "unlocks"
	case .Ew: return "EW save"
	}
	return ""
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
	a := Action{type = .Load, kind = e.meta.kind, entry = e^}
	switch src {
	case .Stored:
	case .Autosave: a.entry.name = fmt.tprintf("autosave %s", e.meta.created)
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
		if f == "" || strings.contains(lower(display_name(e, src)), f) || strings.contains(lower(e.meta.created), f) || strings.contains(lower(e.meta.note), f) {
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

build_rows :: proc(app: ^App, kind: Kind) -> []Row {
	rows := make([dynamic]Row, context.temp_allocator)
	f := lower(field_str(&app.filter))
	collect :: proc(es: []Entry, kind: Kind) -> []^Entry {
		out := make([dynamic]^Entry, context.temp_allocator)
		for &e in es {if e.meta.kind == kind {append(&out, &e)}}
		return out[:]
	}
	add_section(app, &rows, f, "stored", "Saves", .Stored, collect(app.lists.named[kind][:], kind), true, "Empty", first = true)
	if kind != .Unlocks {
		cur := -1
		for g, i in app.lists.autosave {if g.run == app.live_run {cur = i}}
		if cur < 0 && len(app.lists.autosave) > 0 {cur = 0}
		if cur >= 0 {
			add_section(app, &rows, f, "auto", "Autosaves", .Autosave, collect(app.lists.autosave[cur].entries[:], kind), true)
		}
		for g, i in app.lists.autosave {
			if i == cur {continue}
			add_section(app, &rows, f, fmt.tprintf("run:%s", g.run), fmt.tprintf("Run %s", run_label(g.run)), .Autosave, collect(g.entries[:], kind), false)
		}
	}
	add_section(app, &rows, f, "recent", "Recent", .Recent, collect(app.lists.recent[kind][:], kind), true)
	return rows[:]
}

run_label :: proc(run: string) -> string {
	s := pretty_run_id(run)
	return len(s) >= 16 ? s[5:16] : s
}

newest :: proc(rows: []Row) -> ^Row {
	best: ^Row
	for &r in rows {
		if r.kind == .Item && (best == nil || r.e.meta.created > best.e.meta.created) {best = &r}
	}
	return best
}

ui :: proc(app: ^App) -> (act: Action) {
	busy := app.job != nil
	ui_modal = app.confirm != nil || app.more_open
	more.valid = false
	typing := gui.focus != 0
	if ui_modal && gui.focus != eid("confirm.name").id {gui.focus = 0}
	tip_begin()

	kind, is_kind := tab_kind(app.tab)
	rows: []Row
	if is_kind {rows = build_rows(app, kind)}

	if box(eid("main"), {w = sz_fixed(gui.w), h = sz_fixed(gui.h), dir = .Column, pad = pad_all(M), gap = G}) {
		if a := header(app, rows, is_kind, busy); a.type != .None {act = a}
		tabs_row(app, is_kind)
		if is_kind {
			bw := gui.w - 2 * M
			lw := clamp(bw * 2 / 5, 170, 260)
			if box(ID_ANON, {w = sz_grow(), h = sz_grow(), gap = G}) {
				if a := list_pane(app, kind, lw, rows, typing); a.type != .None {act = a}
				if a := detail_pane(app, kind, bw - lw - G, rows); a.type != .None {act = a}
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
	hdr := 2 * PAD + 2 * SP1 + pill("Noita") + pill("Proxy") + btn_w("Play") + SP2 + btn_w("Play EW") + G + tw("Autosaving...") + G + btn_w("Latest")
	tabs: i32 = 120 + SP2 // filter
	for t in Tab {tabs += tw(TAB_LABELS[t]) + 2 * SP4 + 2 + SP2}
	detail := 2 * PAD + btn_w("Load") + 4 * (BTN_H + SP2) + SP2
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

header :: proc(app: ^App, rows: []Row, is_kind, busy: bool) -> (act: Action) {
	hdr := Box{w = sz_grow(), h = sz_fixed(HDR_H), pad = {PAD, PAD, 0, 0}, ay = .Center, paint = {kind = .Shape, shape = .Panel, c0 = COL_WHITE}}
	if box(eid("hdr"), hdr) {
		spacer(SP1, 1)
		status("Noita", app.running.noita)
		if app.settings.proxy_exe != "" || app.running.proxy {status("Proxy", app.running.proxy)}
		spacer(SP1, 1)
		idle := !app.running.noita && !busy && app.confirm == nil
		if button_el("Play", "Play", btn_w("Play"), .Normal, idle) {act = {type = .Play}}
		spacer(SP2, 1)
		if button_el("Play EW", "Play EW", btn_w("Play EW"), .Normal, idle && app.settings.proxy_exe != "" && !app.running.proxy) {act = {type = .Play, ew = true}}
		spacer(0, 1)
		if busy {label(fmt.tprintf("%s...", app.job.label), COL_GOLD)}
		if is_kind {
			spacer(G, 1)
			latest := newest(rows)
			_, have_live := live(app)
			if button_el("Latest", "Latest", btn_w("Latest"), .Normal, latest != nil && have_live && !busy) {act = load_action(latest.e, latest.src)}
			if hover_el(eid("Latest")) {tip_begin(); tip_text("Load newest")}
		}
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

list_pane :: proc(app: ^App, kind: Kind, lw: i32, rows: []Row, typing: bool) -> (act: Action) {
	ew_missing := kind == .Ew && app.resolved_ew == ""
	_, have_live := live(app)
	pane := Box{w = sz_fixed(lw), h = sz_grow(), dir = .Column, pad = pad_all(PAD), gap = SP4, paint = {kind = .Shape, shape = .Panel_Gray, c0 = COL_WHITE}}
	if box(eid("list"), pane) {
		if box(ID_ANON, {w = sz_grow(), h = sz_fixed(BTN_H), gap = SP2}) {
			text_field("name", &app.name, "Name")
			name := string(app.name.buf[:app.name.len])
			can_save := app.job == nil && valid_name(name) && have_live && !ew_missing
			if button_el("Save", "Save", btn_w("Save"), .Primary, can_save) {act = {type = .Save, kind = kind, name = name}}
		}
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
			if ew_missing {
				if box(ID_ANON, {w = sz_grow(), h = sz_fixed(2 * ROW_H), pad = {SP2, 0, SP2, 0}}) {
					label(fit("Set the EW save_state folder in Settings", rw), COL_DIM)
				}
			}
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

// One list row, styled like Noita's save banners: flat fill, shade strip, 1px hover outline.
item_row :: proc(app: ^App, id: Id, rw: i32, row: Row) -> bool {
	e := row.e
	selected := app.selected == e.path
	it := interact(id)
	line := selected ? COL_GOLD_LINE : it.hot ? COL_ROW_HOT : Color{}
	rel := rel_time(e.meta.created)
	pin: i32 = e.meta.pinned ? 5 + SP3 : 0
	name := fit(display_name(e, row.src), rw - 3 * SP4 - pin - tw(rel))
	if box(id, {w = sz_grow(), h = sz_fixed(ROW_H), dir = .Column, paint = {kind = .Row, c0 = COL_ROW, c1 = COL_ROW_SHADE, c2 = line}}) {
		if box(ID_ANON, {w = sz_grow(), h = sz_fixed(ROW_H - 2), pad = {SP4, SP4, 0, 0}, ay = .Center}) {
			if e.meta.pinned {
				bmp_el(.Pin, COL_GOLD, 5, ROW_H - 2)
				spacer(SP3, 1)
			}
			label(name, selected || it.hot ? COL_WHITE : COL_TEXT)
			spacer(0, 1)
			label(rel, COL_DIM)
		}
	}
	return it.clicked
}

// ---- detail pane ----

BLEED :: 3 // the scroll view reaches this far past the content: room for the slot hover frame

detail_pane :: proc(app: ^App, kind: Kind, w: i32, rows: []Row) -> (act: Action) {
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
			label(fit(display_name(e, src), iw - agew - SP4), COL_WHITE)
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
		if e.meta.kind != .Unlocks {
			spacer(1, SP4 - BLEED)
			if box(ID_ANON, {w = sz_grow(), h = sz_grow(), pad = {PAD - BLEED, PAD, 0, 0}}) {
				// Fixed content width: the bar's room is always reserved.
				cw := iw - BLEED - SB_W - SP2
				if scroll_view("details", {w = sz_fixed(cw + 2 * BLEED), pad = pad_all(BLEED), gap = SP1}) {
					draw_run_details(app, e, cw)
				}
			}
			spacer(1, SP4 - BLEED)
		} else {
			spacer(0, 0)
		}
		// actions
		_, have_live := live(app)
		ok := have_live && app.job == nil
		if box(ID_ANON, {w = sz_grow(), h = sz_fixed(BTN_H), pad = {PAD, PAD, 0, 0}, gap = SP2}) {
			if button_el("Load", "Load", btn_w("Load"), .Primary, ok) {act = load_action(e, src)}
			if src == .Stored {
				if icon_el("Rename", .Pencil, .Normal, app.job == nil) {act = {type = .Rename, kind = e.meta.kind, entry = e^}}
			} else {
				if icon_el(e.meta.pinned ? "Unpin" : "Pin", .Pin, .Normal, app.job == nil, e.meta.pinned) {act = {type = .Pin, entry = e^, pin = !e.meta.pinned}}
			}
			spacer(0, 1)
			if icon_el("More", .Dots, .Normal, app.job == nil) {app.more_open = true}
		}
		spacer(1, PAD)
		if mr, found := element_rect(eid("More")); found {
			more.valid, more.anchor = true, mr
			more.act = {type = .Delete, kind = e.meta.kind, entry = e^, stored = src == .Stored}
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
			row :: proc(id, s: string, f: ^Field, auto: string, fw: i32) {
				if box(ID_ANON, {h = sz_fixed(BTN_H), gap = SP1}) {
					name(s)
					if box(ID_ANON, {w = sz_fixed(fw), h = sz_fixed(BTN_H)}) {
						text_field(id, f, auto == "" ? "auto: none" : fmt.tprintf("auto: %s", auto))
					}
				}
			}
			row("set.data", "App data", &app.f_data, default_app_dir(), fw)
			row("set.root", "Saves", &app.f_root, detect_save_root_cached(), fw)
			row("set.install", "Noita", &app.f_install, app.install_dir, fw)
			spacer(1, SP2)
			row("set.ew", "EW states", &app.f_ew, default_ew_state(), fw)
			row("set.proxy", "EW proxy", &app.f_proxy, "", fw)
			spacer(1, SP2)
			if box(ID_ANON, {h = sz_fixed(BTN_H), gap = SP1}) {
				name("Autosave")
				e, hot := check_el("autosave", "On", &app.f_autosave, "Off")
				if hot {
					a, _ := element_rect(e)
					tip_begin(a)
					tip_text("Copy after each of Noita's autosaves and on exit")
				}
			}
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
