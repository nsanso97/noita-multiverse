package main

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"
import mu "vendor:microui"
import rl "vendor:raylib"

// Layout is in pixel units (see render.odin): 1 unit = one pixel of Noita's UI art.
// One spacing scale: SP1 2, SP2 4, SP3 6, SP4 8, SP5 12.
SP1 :: 2 // between rows, tight pairs
SP2 :: 4 // inside controls, icon to text
SP3 :: 6 // window margin, gaps between panels
SP4 :: 8 // inside panels, between detail blocks
SP5 :: 12 // dialog padding, between dialog groups
MIN_W :: 380
MIN_H :: 280
DEF_W :: 660
DEF_H :: 460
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

draw_str :: proc(ctx: ^mu.Context, s: string, x, y: i32, c: mu.Color, f := Face.Text) {
	mu.draw_text(ctx, mu_font(f), s, {x, y}, c)
}

mid_y :: proc(r: mu.Rect) -> i32 {return r.y + (r.h - LINE_H) / 2}

draw_mid :: proc(ctx: ^mu.Context, s: string, x: i32, r: mu.Rect, c: mu.Color) {
	draw_str(ctx, s, x, mid_y(r), c)
}

draw_right :: proc(ctx: ^mu.Context, s: string, right: i32, r: mu.Rect, c: mu.Color) {
	draw_str(ctx, s, right - tw(s), mid_y(r), c)
}

draw_center :: proc(ctx: ^mu.Context, s: string, r: mu.Rect, c: mu.Color) {
	draw_str(ctx, s, r.x + (r.w - tw(s)) / 2, mid_y(r), c)
}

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

next_row :: proc(ctx: ^mu.Context, h: i32) -> mu.Rect {
	mu.layout_row(ctx, {-1}, h)
	return mu.layout_next(ctx)
}

gap :: proc(ctx: ^mu.Context, h: i32) {next_row(ctx, h)}

// ---- time ----

parse_created :: proc(s: string) -> (t: time.Time, ok: bool) {
	if len(s) < 19 {return}
	n :: proc(s: string) -> int {v, _ := strconv.parse_int(s); return v}
	return time.components_to_time(n(s[0:4]), n(s[5:7]), n(s[8:10]), n(s[11:13]), n(s[14:16]), n(s[17:19]))
}

rel_time :: proc(created: string) -> string {
	t, ok := parse_created(created)
	if !ok {return ""}
	secs := int(time.duration_seconds(time.diff(t, time.time_add(time.now(), local_offset))))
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
	col, vcol:    mu.Color,
	icon:         string, // data.wak png path
	b:            Bmp,
	use_b:        bool,
}

tip_lines: [dynamic]Tip_Line

tip_anchor: mu.Rect // when w > 0 the tip sits beside this rect instead of at the cursor

tip_begin :: proc(anchor := mu.Rect{}) {
	tip_lines = make([dynamic]Tip_Line, context.temp_allocator)
	tip_anchor = anchor
}
tip_title :: proc(s: string, icon := "", c := COL_WHITE) {append(&tip_lines, Tip_Line{kind = .Title, text = s, col = c, icon = icon})}
tip_text :: proc(s: string, c := COL_TEXT) {append(&tip_lines, Tip_Line{kind = .Text, text = s, col = c})}
tip_gap :: proc() {append(&tip_lines, Tip_Line{kind = .Gap})}
tip_stat :: proc(label, value: string, icon := "", vc := COL_WHITE) {
	append(&tip_lines, Tip_Line{kind = .Stat, text = label, value = value, col = COL_DIM, vcol = vc, icon = icon})
}

// Hover test that respects dialogs and the scroll clip.
hover_in :: proc(ctx: ^mu.Context, r: mu.Rect) -> bool {
	return !ui_modal && mu.rect_overlaps_vec2(r, ctx.mouse_pos) && mu.rect_overlaps_vec2(mu.get_clip_rect(ctx), ctx.mouse_pos)
}

// One-line tooltip while the cursor is over r.
tip_on :: proc(ctx: ^mu.Context, r: mu.Rect, s: string) {
	if s != "" && hover_in(ctx, r) {tip_begin(); tip_text(s)}
}

TIP_PAD :: SP3

draw_tip :: proc(ctx: ^mu.Context) {
	if len(tip_lines) == 0 {return}
	w, h := ui_size()
	title_w, lab_w, val_w, total_h: i32
	icol: i32 // indent of stat labels, when any has an icon
	for l in tip_lines {if l.kind == .Stat && sprite_idx(l.icon) >= 0 {icol = 12}}
	row_h :: proc(l: Tip_Line) -> i32 {
		switch l.kind {
		case .Title:
			if i := sprite_idx(l.icon); i >= 0 {_, ih := sprite_size(i); return max(ih, LINE_H) + SP1}
			return LINE_H + SP1
		case .Stat, .Text: return LINE_H + SP1
		case .Gap: return SP2
		}
		return 0
	}
	for l in tip_lines {
		total_h += row_h(l)
		switch l.kind {
		case .Title:
			iw: i32
			if i := sprite_idx(l.icon); i >= 0 {iw, _ = sprite_size(i); iw += SP2}
			title_w = max(title_w, iw + tw(l.text))
		case .Stat:
			lab_w = max(lab_w, icol + tw(l.text))
			val_w = max(val_w, tw(l.value))
		case .Text: title_w = max(title_w, tw(l.text))
		case .Gap:
		}
	}
	inner := max(title_w, lab_w + SP5 + val_w)
	bw, bh := inner + 2 * TIP_PAD + 2, total_h - SP1 + 2 * TIP_PAD + 2
	mx, my := ctx.mouse_pos.x, ctx.mouse_pos.y
	x, y := mx + 10, my + 14
	if a := tip_anchor; a.w > 0 {
		x, y = a.x + a.w + SP3, a.y + (a.h - bh) / 2
		if x + bw > w - M {x = a.x - bw - SP3}
	} else {
		if x + bw > w - M {x = mx - bw - 4}
		if y + bh > h - M {y = my - bh - 4}
	}
	x, y = max(x, M), max(y, M)
	r := mu.Rect{x, y, bw, bh}
	if cnt := mu.get_container(ctx, "tip"); cnt != nil {
		cnt.rect = r
		cnt.open = true
		mu.bring_to_front(ctx, cnt)
	}
	if !mu.begin_window(ctx, "tip", r, {.NO_TITLE, .NO_RESIZE, .NO_SCROLL, .NO_CLOSE, .NO_INTERACT, .NO_FRAME}) {return}
	defer mu.end_window(ctx)
	shape(ctx, .Info, r)
	cx, cy := x + 1 + TIP_PAD, y + 1 + TIP_PAD
	for l in tip_lines {
		rh := row_h(l)
		switch l.kind {
		case .Title:
			tx := cx
			ih: i32 = LINE_H
			if i := sprite_idx(l.icon); i >= 0 {
				iw: i32
				iw, ih = sprite_size(i)
				sprite(ctx, l.icon, cx, cy + (rh - SP1 - ih) / 2)
				tx += iw + SP2
			}
			draw_str(ctx, l.text, tx, cy + (rh - SP1 - LINE_H) / 2, l.col)
		case .Stat:
			lx := cx
			if sprite_idx(l.icon) >= 0 {
				sprite(ctx, l.icon, cx, cy + (LINE_H - 8) / 2, COL_TEXT)
			}
			lx += icol
			draw_str(ctx, l.text, lx, cy, l.col)
			draw_str(ctx, l.value, cx + inner - tw(l.value), cy, l.vcol)
		case .Text: draw_str(ctx, l.text, cx, cy, l.col)
		case .Gap:
		}
		cy += rh
	}
}

// ---- widgets ----

ctl :: proc(ctx: ^mu.Context, id: mu.Id, r: mu.Rect, enabled := true) -> (hover, clicked: bool) {
	live := enabled && !ui_modal
	mu.update_control(ctx, id, r, live ? {} : {.NO_INTERACT})
	hover = live && ctx.hover_id == id
	clicked = live && ctx.mouse_pressed_bits == {.LEFT} && ctx.focus_id == id
	return
}

Btn :: enum {
	Normal,
	Primary,
	Danger,
	Default, // a dialog's default button
}

btn_w :: proc(label: string) -> i32 {return tw(label) + 2 * SP4}

btn_style :: proc(style: Btn, hover, down, enabled: bool) -> (fill, line, text: mu.Color) {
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

button :: proc(ctx: ^mu.Context, r: mu.Rect, label: string, style := Btn.Normal, enabled := true) -> bool {
	id := mu.get_id(ctx, label)
	hover, clicked := ctl(ctx, id, r, enabled)
	down := enabled && ctx.focus_id == id && !ui_modal
	fill, line, text := btn_style(style, hover, down, enabled)
	boxed(ctx, .Box, r, fill, line)
	draw_center(ctx, label, r, text)
	return clicked
}

// Square icon button; `name` is its id, its harness name and its tooltip.
icon_button :: proc(ctx: ^mu.Context, r: mu.Rect, b: Bmp, name: string, style := Btn.Normal, enabled := true, on := false) -> bool {
	id := mu.get_id(ctx, name)
	hover, clicked := ctl(ctx, id, r, enabled)
	down := enabled && ctx.focus_id == id && !ui_modal
	fill, line, text := btn_style(style, hover, down, enabled)
	if on && enabled {line, text = COL_GOLD_LINE, COL_GOLD}
	boxed(ctx, .Box, r, fill, line)
	bmp(ctx, b, r, text)
	hname(name, r)
	if hover {tip_begin(); tip_text(name)}
	return clicked
}

// `off_label` set: the label follows the state ("On" / "Off").
check_box :: proc(ctx: ^mu.Context, r: mu.Rect, label: string, v: ^bool, tip := "", off_label := "") {
	id := mu.get_id(ctx, label)
	label := label
	if off_label != "" && !v^ {label = off_label}
	r := r
	r.w = min(r.w, 11 + SP4 + tw(label))
	hover, clicked := ctl(ctx, id, r)
	box := mu.Rect{r.x, r.y + (r.h - 11) / 2, 11, 11}
	boxed(ctx, .Box, box, {0, 0, 0, 153}, hover ? COL_GRAY_HOT : COL_GRAY_LINE)
	if v^ {bmp(ctx, .Check, box, COL_GOLD)}
	draw_mid(ctx, label, r.x + 11 + SP4, r, hover ? COL_WHITE : COL_TEXT)
	if clicked {v^ = !v^}
	if hover && tip != "" {tip_begin(r); tip_text(tip)}
}

// Section header: arrow, title, dim count. open < 0: no arrow.
section_header :: proc(ctx: ^mu.Context, r: mu.Rect, title: string, count: int, open: int, id: mu.Id) -> bool {
	hover, clicked := ctl(ctx, id, r, open >= 0)
	c := hover ? COL_WHITE : COL_GOLD
	x := r.x
	if open >= 0 {
		bmp(ctx, open == 1 ? .Arrow_D : .Arrow_R, {x, r.y, 7, r.h}, c)
		x += 12
	}
	draw_mid(ctx, title, x, r, c)
	if count >= 0 {draw_right(ctx, fmt.tprintf("%d", count), r.x + r.w, r, COL_DIM)}
	return clicked
}

INPUT_PAD :: SP3 // horizontal inner padding of every text input

// The one text input: frame, padding, placeholder (dimmed, while empty). `focus` grabs focus once.
text_input :: proc(ctx: ^mu.Context, r: mu.Rect, f: ^Field, hint: string, focus := false) {
	mu.push_id(ctx, uintptr(f))
	defer mu.pop_id(ctx)
	if focus {mu.set_focus(ctx, mu.get_id(ctx, uintptr(&f.buf[0])))}
	saved := ctx.style.padding
	ctx.style.padding = INPUT_PAD
	mu.layout_set_next(ctx, r, false)
	mu.textbox(ctx, f.buf[:], &f.len)
	ctx.style.padding = saved
	if f.len == 0 {draw_mid(ctx, fit(hint, r.w - 2 * INPUT_PAD), r.x + INPUT_PAD, r, COL_DISABLED)}
}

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

ui :: proc(ctx: ^mu.Context, app: ^App) -> (act: Action) {
	w, h := ui_size()
	if cnt := mu.get_container(ctx, "main"); cnt != nil {cnt.rect = {0, 0, w, h}}
	if !mu.begin_window(ctx, "main", {0, 0, w, h}, {.NO_TITLE, .NO_RESIZE, .NO_CLOSE, .NO_SCROLL}) {return}
	defer mu.end_window(ctx)
	busy := app.job != nil
	ui_modal = app.confirm != nil
	typing := ctx.focus_id != 0
	if ui_modal && !(app.confirm.?.input) {mu.set_focus(ctx, 0)}
	tip_begin()

	kind, is_kind := tab_kind(app.tab)
	rows: []Row
	if is_kind {rows = build_rows(app, kind)}

	// header strip
	hdr := mu.Rect{M, M, w - 2 * M, HDR_H}
	panel(ctx, .Panel, hdr)
	{
		x := hdr.x + PAD
		by := hdr.y + (hdr.h - BTN_H) / 2
		row := mu.Rect{0, by, 0, BTN_H}
		running := app.running.noita
		status :: proc(ctx: ^mu.Context, x: i32, row: mu.Rect, label: string, on: bool) -> i32 {
			mu.draw_rect(ctx, {x, row.y + (row.h - 5) / 2, 5, 5}, on ? COL_GREEN : COL_DISABLED)
			draw_mid(ctx, label, x + 11, row, on ? COL_TEXT : COL_DIM)
			return 11 + tw(label) + SP5
		}
		x += SP1
		x += status(ctx, x, row, "Noita", running)
		if app.settings.proxy_exe != "" || app.running.proxy {x += status(ctx, x, row, "Proxy", app.running.proxy)}
		x += SP1
		idle := !app.running.noita && !busy && !ui_modal
		if button(ctx, {x, by, btn_w("Play"), BTN_H}, "Play", .Normal, idle) {act = {type = .Play}}
		x += btn_w("Play") + SP2
		if button(ctx, {x, by, btn_w("Play EW"), BTN_H}, "Play EW", .Normal, idle && app.settings.proxy_exe != "" && !app.running.proxy) {act = {type = .Play, ew = true}}

		right := hdr.x + hdr.w - PAD
		if is_kind {
			lw := btn_w("Latest")
			latest := newest(rows)
			_, have_live := live(app)
			lr := mu.Rect{right - lw, by, lw, BTN_H}
			if button(ctx, lr, "Latest", .Normal, latest != nil && have_live && !busy) {act = load_action(latest.e, latest.src)}
			tip_on(ctx, lr, "Load newest")
			right -= lw + G
		}
		if busy {draw_right(ctx, fmt.tprintf("%s...", app.job.label), right, row, COL_GOLD)}
	}

	// tabs
	ty := hdr.y + hdr.h + G
	tx := i32(M)
	for t in Tab {
		label := TAB_LABELS[t]
		tr := mu.Rect{tx, ty, tw(label) + 2 * SP4 + 2, BTN_H}
		hover, clicked := ctl(ctx, mu.get_id(ctx, label), tr)
		active := app.tab == t
		line := active ? COL_GRAY_SEL : hover ? COL_GRAY_HOT : COL_GRAY_LINE
		boxed(ctx, .Box, tr, active ? COL_BOX_FILL : {0, 0, 0, 153}, line)
		draw_center(ctx, label, tr, active ? COL_GOLD : hover ? COL_WHITE : COL_DIM)
		if clicked && !active {
			app.tab = t
			app.selected = ""
		}
		tx += tr.w + SP2
	}
	if is_kind {
		fr := mu.Rect{w - M - 120, ty, 120, BTN_H}
		text_input(ctx, fr, &app.filter, "Filter")
	}

	// log strip
	log_h := BTN_H
	hist_h: i32 = app.log_open ? 90 : 0
	log_r := mu.Rect{M, h - M - log_h, w - 2 * M, log_h}
	body_y := ty + BTN_H + G
	body := mu.Rect{M, body_y, w - 2 * M, log_r.y - hist_h - (app.log_open ? G : 0) - G - body_y}

	if is_kind {
		lw := clamp(body.w * 2 / 5, 170, 260)
		L := mu.Rect{body.x, body.y, lw, body.h}
		R := mu.Rect{body.x + lw + G, body.y, body.w - lw - G, body.h}
		if a := list_pane(ctx, app, kind, L, rows, typing); a.type != .None {act = a}
		if a := detail_pane(ctx, app, kind, R, rows); a.type != .None {act = a}
	} else {
		panel(ctx, .Panel_Gray, body)
		settings_tab(ctx, app, body)
	}
	log_strip(ctx, app, log_r, hist_h)

	if app.confirm != nil {mu.draw_rect(ctx, {0, 0, w, h}, {0, 0, 0, 150})}
	if ui_modal {act = {}}
	return
}

log_strip :: proc(ctx: ^mu.Context, app: ^App, r: mu.Rect, hist_h: i32) {
	if app.log_open {
		hr := mu.Rect{r.x, r.y - hist_h - G, r.w, hist_h}
		panel(ctx, .Panel_Gray, hr)
		mu.layout_set_next(ctx, {hr.x + PAD, hr.y + PAD, hr.w - 2 * PAD, hr.h - 2 * PAD}, false)
		saved_pad := ctx.style.padding
		ctx.style.padding = 0
		mu.begin_panel(ctx, "log", {.NO_FRAME})
		ctx.style.padding = saved_pad
		cnt := mu.get_current_container(ctx)
		mu.layout_row(ctx, {-1}, LINE_H + SP1)
		for l in app.log {
			lr := mu.layout_next(ctx)
			draw_str(ctx, l, lr.x, lr.y, strings.contains(l, "Error") ? COL_RED : COL_DIM)
		}
		mu.end_panel(ctx)
		if app.log_seen != len(app.log) {
			app.log_seen = len(app.log)
			cnt.scroll.y = cnt.content_size.y
		}
	}
	hover, clicked := ctl(ctx, mu.get_id(ctx, "logstrip"), r)
	last := len(app.log) > 0 ? app.log[len(app.log) - 1] : ""
	bad := strings.contains(last, "Error")
	draw_mid(ctx, fit(last, r.w - 2 * PAD - 12), r.x + PAD, r, bad ? COL_RED : hover ? COL_TEXT : COL_DIM)
	bmp(ctx, app.log_open ? .Arrow_D : .Arrow_R, {r.x + r.w - PAD - 7, r.y, 7, r.h}, hover ? COL_WHITE : COL_DIM)
	if clicked {
		app.log_open = !app.log_open
		app.log_seen = -1
	}
}

list_pane :: proc(ctx: ^mu.Context, app: ^App, kind: Kind, L: mu.Rect, rows: []Row, typing: bool) -> (act: Action) {
	panel(ctx, .Panel_Gray, L)
	in_ := mu.Rect{L.x + PAD, L.y + PAD, L.w - 2 * PAD, L.h - 2 * PAD}
	// save row
	ew_missing := kind == .Ew && app.resolved_ew == ""
	_, have_live := live(app)
	bw := btn_w("Save")
	sr := mu.Rect{in_.x, in_.y, in_.w - bw - SP2, BTN_H}
	text_input(ctx, sr, &app.name, "Name")
	name := string(app.name.buf[:app.name.len])
	can_save := app.job == nil && valid_name(name) && have_live && !ew_missing
	if button(ctx, {sr.x + sr.w + SP2, sr.y, bw, BTN_H}, "Save", .Primary, can_save) {act = {type = .Save, kind = kind, name = name}}

	// list
	pr := mu.Rect{in_.x, sr.y + sr.h + SP4, in_.w, in_.h - BTN_H - SP4}
	mu.layout_set_next(ctx, pr, false)
	saved_pad, saved_sp := ctx.style.padding, ctx.style.spacing
	ctx.style.padding, ctx.style.spacing = 0, SP1
	mu.begin_panel(ctx, "list", {.NO_FRAME})
	ctx.style.padding = saved_pad
	cnt := mu.get_current_container(ctx)
	// With a scrollbar, rows stop PAD short of it: the same gap as scrollbar to panel edge.
	rw: i32 = cnt.body.w < pr.w ? cnt.body.w - PAD : -1
	lrow := proc(ctx: ^mu.Context, h: i32, rw: i32) -> mu.Rect {
		mu.layout_row(ctx, {rw}, h)
		return mu.layout_next(ctx)
	}
	if ew_missing {
		r := lrow(ctx, 2 * ROW_H, rw)
		draw_str(ctx, fit("Set the EW save_state folder in Settings", r.w), r.x + SP2, r.y + SP2, COL_DIM)
	}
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
				for r, i in rows {if r.kind == .Item {
					app.selected = strings.clone(r.e.path, heap)
					app.scroll_to_sel = true
					break
				}}
			}
		}
		if key_pressed(.ENTER) && sel_i >= 0 && app.job == nil {act = load_action(rows[sel_i].e, rows[sel_i].src)}
	}
	for r in rows {
		switch r.kind {
		case .Header:
			if r.gap {gap(ctx, SP3)}
			rr := lrow(ctx, ROW_H, rw)
			if section_header(ctx, rr, r.title, r.count, r.open ? 1 : 0, mu.get_id(ctx, r.id)) {
				app.open_sections[strings.clone(r.id, heap)] = !r.open
			}
		case .Hint:
			rr := lrow(ctx, ROW_H, rw)
			draw_mid(ctx, r.title, rr.x + 12, rr, COL_DIM)
		case .Item:
			rr := lrow(ctx, ROW_H, rw)
			if item_row(ctx, app, rr, r) {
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
			if app.scroll_to_sel && app.selected == r.e.path {
				b := cnt.body
				if rr.y < b.y {cnt.scroll.y -= b.y - rr.y} else if rr.y + rr.h > b.y + b.h {cnt.scroll.y += rr.y + rr.h - b.y - b.h}
				app.scroll_to_sel = false
			}
		}
	}
	mu.end_panel(ctx)
	ctx.style.spacing = saved_sp
	return
}

// One list row, styled like Noita's save banners: flat fill, shade strip, 1px hover outline.
item_row :: proc(ctx: ^mu.Context, app: ^App, r: mu.Rect, row: Row) -> bool {
	e := row.e
	selected := app.selected == e.path
	hover, clicked := ctl(ctx, mu.get_id(ctx, e.path), r)
	mu.draw_rect(ctx, r, COL_ROW)
	mu.draw_rect(ctx, {r.x, r.y + r.h - 2, r.w, 2}, COL_ROW_SHADE)
	if selected {outline(ctx, r, COL_GOLD_LINE)} else if hover {outline(ctx, r, COL_ROW_HOT)}
	x := r.x + SP4
	right := r.x + r.w - SP4
	if e.meta.pinned {
		bmp(ctx, .Pin, {x, r.y, 5, r.h - 2}, COL_GOLD)
		x += 5 + SP3
	}
	rel := rel_time(e.meta.created)
	draw_mid(ctx, rel, right - tw(rel), {r.x, r.y, r.w, r.h - 2}, COL_DIM)
	name := display_name(e, row.src)
	draw_mid(ctx, fit(name, right - tw(rel) - SP4 - x), x, {r.x, r.y, r.w, r.h - 2}, selected || hover ? COL_WHITE : COL_TEXT)
	return clicked
}

// ---- detail pane ----

detail_pane :: proc(ctx: ^mu.Context, app: ^App, kind: Kind, R: mu.Rect, rows: []Row) -> (act: Action) {
	panel(ctx, .Panel_Gray, R)
	var_row: ^Row
	for &r in rows {if r.kind == .Item && r.e.path == app.selected {var_row = &r}}
	x, iw := R.x + PAD, R.w - 2 * PAD
	if var_row == nil {
		draw_center(ctx, "Select a save", R, COL_DIM)
		return
	}
	e := var_row.e
	src := var_row.src
	y := R.y + PAD
	// header: name left; clock + age right on the same line
	rel := rel_time(e.meta.created)
	agew := 12 + tw(rel)
	ar := mu.Rect{x + iw - agew, y, agew, TXT_H}
	draw_mid(ctx, fit(display_name(e, src), iw - agew - SP4), x, {x, y, iw, TXT_H}, COL_WHITE)
	bmp(ctx, .Clock, {ar.x, y, 7, TXT_H}, COL_DIM)
	draw_mid(ctx, rel, ar.x + 12, ar, COL_DIM)
	if hover_in(ctx, ar) {
		tip_begin()
		tip_text(e.meta.created[:min(16, len(e.meta.created))])
		if e.meta.note != "" {tip_text(e.meta.note, COL_DIM)}
	}
	y += TXT_H + SP4

	// actions
	ay := R.y + R.h - PAD - BTN_H
	_, have_live := live(app)
	ok := have_live && app.job == nil
	ax := x
	if button(ctx, {ax, ay, btn_w("Load"), BTN_H}, "Load", .Primary, ok) {act = load_action(e, src)}
	ax += btn_w("Load") + SP2
	if src == .Stored {
		if icon_button(ctx, {ax, ay, BTN_H, BTN_H}, .Pencil, "Rename", .Normal, app.job == nil) {act = {type = .Rename, kind = e.meta.kind, entry = e^}}
	} else {
		if icon_button(ctx, {ax, ay, BTN_H, BTN_H}, .Pin, e.meta.pinned ? "Unpin" : "Pin", .Normal, app.job == nil, e.meta.pinned) {act = {type = .Pin, entry = e^, pin = !e.meta.pinned}}
	}
	more := mu.Rect{R.x + R.w - PAD - BTN_H, ay, BTN_H, BTN_H}
	if icon_button(ctx, more, .Dots, "More", .Normal, app.job == nil) {mu.open_popup(ctx, "more")}
	if pc := mu.get_container(ctx, "more", {.CLOSED}); pc != nil && pc.open {
		pw: i32 = btn_w("Delete") + 2 * SP3
		ph: i32 = BTN_H + 2 * SP3
		pc.rect = {more.x + more.w - pw, more.y - ph - SP2, pw, ph}
		saved_pad := ctx.style.padding
		ctx.style.padding = 0
		if mu.begin_window(ctx, "more", pc.rect, {.POPUP, .NO_RESIZE, .NO_SCROLL, .NO_TITLE}) {
			ui_modal = false
			if button(ctx, {pc.rect.x + SP3, pc.rect.y + SP3, pw - 2 * SP3, BTN_H}, "Delete", .Danger) {
				act = {type = .Delete, kind = e.meta.kind, entry = e^, stored = src == .Stored}
				pc.open = false
			}
			ui_modal = app.confirm != nil
			mu.end_window(ctx)
		}
		ctx.style.padding = saved_pad
		if pc.open {tip_begin()}
	}

	// scrolling body: run details
	if e.meta.kind != .Unlocks {
		// Padding leaves room for the slot hover frame (3 units) so the clip doesn't cut it.
		BLEED :: 3
		dr := mu.Rect{x - BLEED, y - BLEED, iw + BLEED, ay - SP4 - y + 2 * BLEED}
		mu.layout_set_next(ctx, dr, false)
		pad0 := ctx.style.padding
		ctx.style.padding = BLEED
		mu.begin_panel(ctx, "details", {.NO_FRAME})
		ctx.style.padding = pad0
		draw_run_details(ctx, app, e, dr.w - 2 * BLEED - ctx.style.scrollbar_size - SP2)
		mu.end_panel(ctx)
	}
	return
}

// ---- settings ----

settings_tab :: proc(ctx: ^mu.Context, app: ^App, body: mu.Rect) {
	foot: i32 = BTN_H + SP4
	mu.layout_set_next(ctx, {body.x + PAD, body.y + PAD, body.w - 2 * PAD, body.h - 2 * PAD - foot}, false)
	saved_pad := ctx.style.padding
	ctx.style.padding = 0
	mu.begin_panel(ctx, "settings", {.NO_FRAME})
	ctx.style.padding = saved_pad
	LW :: 90
	fw := body.w - 2 * PAD - LW - SP4 - ctx.style.scrollbar_size - SP2
	label :: proc(ctx: ^mu.Context, s: string) {
		r := mu.layout_next(ctx)
		draw_mid(ctx, s, r.x + SP2, r, COL_TEXT)
	}
	row :: proc(ctx: ^mu.Context, s: string, f: ^Field, auto: string, fw: i32) {
		mu.layout_row(ctx, {LW, fw}, BTN_H)
		label(ctx, s)
		text_input(ctx, mu.layout_next(ctx), f, auto == "" ? "auto: none" : fmt.tprintf("auto: %s", auto))
	}
	row(ctx, "App data", &app.f_data, default_app_dir(), fw)
	row(ctx, "Saves", &app.f_root, detect_save_root_cached(), fw)
	row(ctx, "Noita", &app.f_install, app.install_dir, fw)
	gap(ctx, SP2)
	row(ctx, "EW states", &app.f_ew, default_ew_state(), fw)
	row(ctx, "EW proxy", &app.f_proxy, "", fw)
	gap(ctx, SP2)
	mu.layout_row(ctx, {LW, fw}, BTN_H)
	label(ctx, "Autosave")
	check_box(ctx, mu.layout_next(ctx), "On", &app.f_autosave, "Copy after each of Noita's autosaves and on exit", "Off")
	mu.layout_row(ctx, {LW, 70}, BTN_H)
	label(ctx, "Keep recent")
	mu.number(ctx, &app.f_limit, 1, "%.0f")
	mu.layout_row(ctx, {LW, 70, -1}, BTN_H)
	label(ctx, "UI scale")
	mu.number(ctx, &app.f_scale, 0.05, "%.2f")
	rr := mu.layout_next(ctx)
	draw_mid(ctx, fmt.tprintf("0 = auto (%.2f)", os_scale), rr.x + SP3, rr, COL_DIM)
	mu.layout_row(ctx, {LW, 170}, BTN_H)
	label(ctx, "Font")
	fr := mu.layout_next(ctx)
	have := app.install_dir != ""
	if button(ctx, fr, FONT_DEFS[app.f_font].label, .Normal) {app.f_font = font_next(app.f_font, have)}
	tip_on(ctx, fr, "Click to cycle")
	app.f_limit = clamp(app.f_limit, 1, 1000)
	app.f_scale = clamp(app.f_scale, 0, 4)
	mu.end_panel(ctx)
	br := mu.Rect{body.x + PAD, body.y + body.h - PAD - BTN_H, body.w - 2 * PAD, BTN_H}
	if button(ctx, {br.x, br.y, btn_w("Apply"), BTN_H}, "Apply", .Primary) {form_apply(app)}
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

// ---- dialogs ----

DLG_PAD :: SP5

confirm_window :: proc(ctx: ^mu.Context, app: ^App) -> (act: Action) {
	ui_modal = false
	c, ok := &app.confirm.?
	if !ok {return}
	w, h := ui_size()
	warns := c.warn == "" ? []string{} : strings.split(c.warn, "\n", context.temp_allocator)
	warn_icon := "data/ui_gfx/inventory/icon_warning.png"
	has_icon := sprite_idx(warn_icon) >= 0
	WH: i32 = has_icon ? 18 : max(LINE_H, 11) // warning row height
	cancel_label := c.notice ? "Don't show again" : "Cancel"
	cw_btn := btn_w(cancel_label) + 2 + max(btn_w(c.ok), 40)
	cw := max(tw(c.title), cw_btn)
	for l in warns {cw = max(cw, tw(l) + (has_icon ? 18 + SP3 : 7 + SP3 + SP2))}
	if c.check_label != "" {cw = max(cw, 11 + SP4 + tw(c.check_label))}
	cw = clamp(cw + 2 * DLG_PAD, 200, w - 2 * M)
	iw := cw - 2 * DLG_PAD
	ch := 2 * DLG_PAD + TXT_H + SP3 + i32(len(warns)) * (WH + SP2) + SP3 + BTN_H
	if c.check_label != "" {ch += BTN_H + SP3}
	if c.input {ch += BTN_H + SP4}
	rect := mu.Rect{(w - cw) / 2, (h - ch) / 2, cw, ch}
	if cnt := mu.get_container(ctx, "confirm"); cnt != nil {
		cnt.rect = rect
		cnt.open = true
		mu.bring_to_front(ctx, cnt)
	}
	close, submit := false, false
	saved_pad := ctx.style.padding
	ctx.style.padding = 0
	if mu.begin_window(ctx, "confirm", rect, {.NO_CLOSE, .NO_RESIZE, .NO_TITLE, .NO_SCROLL}) {
		x, y := rect.x + DLG_PAD, rect.y + DLG_PAD
		draw_mid(ctx, fit(c.title, iw), x, {x, y, iw, TXT_H}, c.danger ? COL_RED : COL_GOLD)
		y += TXT_H + SP3
		for l in warns {
			wr := mu.Rect{x, y, iw, WH}
			tx := x
			if has_icon {
				sprite(ctx, warn_icon, x, y + (WH - 16) / 2)
				tx += 16 + SP3
			} else {
				bmp(ctx, .Warn, {x, y, 7, WH}, COL_GOLD)
				tx += 7 + SP3 + SP2
			}
			draw_mid(ctx, l, tx, wr, COL_TEXT)
			if c.warn_tip != "" && hover_in(ctx, {x, y, tx - x + tw(l), WH}) {tip_begin({x, y, tx - x + tw(l), WH}); tip_text(c.warn_tip)}
			y += WH + SP2
		}
		if c.input {
			y += SP2
			ir := mu.Rect{x, y, iw, BTN_H}
			text_input(ctx, ir, &app.rename, "", app.fresh_dialog)
			app.fresh_dialog = false
			y += BTN_H + SP2
		}
		if c.check_label != "" {
			y += SP2
			check_box(ctx, {x, y, iw, BTN_H}, c.check_label, &c.check, c.check_tip)
			y += BTN_H
		}
		y += SP3
		valid := !c.input || valid_name(field_str(&app.rename))
		okw := max(btn_w(c.ok), 40)
		cwid := btn_w(cancel_label)
		by := rect.y + rect.h - DLG_PAD - BTN_H
		right := rect.x + rect.w - DLG_PAD
		if button(ctx, {right - okw, by, okw, BTN_H}, c.ok, c.danger ? .Danger : .Primary, valid) {submit = true}
		if button(ctx, {right - okw - SP3 - cwid, by, cwid, BTN_H}, cancel_label, .Default) {
			if c.notice {
				app.settings.cloud_warned = true
				persist_settings(app)
			}
			close = true
		}
		mu.end_window(ctx)
	}
	ctx.style.padding = saved_pad
	if submit {
		act = c.action
		act.reset = c.check
		if c.input {act.name = strings.clone(field_str(&app.rename), context.temp_allocator)}
		close = true
	}
	// Cancel is the default.
	if key_pressed(.ESCAPE) {close = true}
	if key_pressed(.ENTER) && !app.fresh_dialog {
		if c.input && valid_name(field_str(&app.rename)) {
			act = c.action
			act.name = strings.clone(field_str(&app.rename), context.temp_allocator)
		}
		close = true
	}
	if close {app.confirm = nil}
	return
}
