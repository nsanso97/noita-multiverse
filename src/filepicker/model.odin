package filepicker

import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:time"

// Picker state and behaviour, independent of Clay (filepicker_test.odin drives it directly).

Error :: enum u8 {
	None,
	Unreadable,
	Not_Found,
}

Row_Data :: struct {
	using entry: Entry,
	size_text:   string,
	date_text:   string,
}

Pending_Kind :: enum u8 {
	None,
	Up,
	Select,
	Activate,
	Ok,
	Cancel,
	Toggle_Hidden,
	Caret,
}

// A pointer action seen while emitting the layout, applied at the start of the next frame
// (applying it at once would change strings the emitted elements still point to).
Pending :: struct {
	kind: Pending_Kind,
	i:    int,
	x:    f32,
}

State :: struct {
	is_open:      bool,
	opt:          Options,
	fs:           Fs,
	keep:         virtual.Arena, // options, folders, result; freed by open/destroy
	list_mem:     virtual.Arena, // entries and their texts; freed on each folder change
	dir:          string, // clean; "" = drive list
	entries:      [dynamic]Row_Data, // sorted: folders first, then by name
	visible:      [dynamic]int, // entries shown (hidden, mode, patterns and filter applied)
	cursor:       int, // into visible; -1 = none
	filter:       string, // name prefix typed after the folder in the field
	filter_buf:   [256]u8,
	show_hidden:  bool,
	field:        Field,
	field_kind:   Kind, // what the field's path names
	err:          Error,
	result:       string,
	// view, from the last layout
	scroll:       f32,
	row_h:        f32,
	view_h:       f32,
	content_h:    f32,
	first_row:    int,
	field_scroll: f32,
	follow:       bool, // scroll the cursor into view
	pend:         Pending,
	active:       u32, // pressed button
	last_i:       int,
	last_t:       f64,
	drag:         bool,
	drag_y0:      f32,
	drag_s0:      f32,
	status_buf:   [128]u8,
}

DOUBLE_CLICK :: 0.4

open :: proc(s: ^State, opt: Options, fs := OS_FS) {
	destroy(s)
	s.fs = fs
	s.is_open = true
	s.cursor, s.last_i = -1, -1
	ka := virtual.arena_allocator(&s.keep)
	s.opt = opt
	s.opt.title = strings.clone(opt.title, ka)
	s.opt.start = strings.clone(opt.start, ka)
	pats := make([]string, len(opt.patterns), ka)
	for p, i in opt.patterns {pats[i] = strings.clone(p, ka)}
	s.opt.patterns = pats

	start := opt.start
	if start != "" && !is_abs(start) {start = ""}
	if start != "" {
		c := clean(start)
		switch s.fs.kind(s.fs.data, c) {
		case .Dir:
			if enter(s, c) {return}
		case .File:
			d, name := split_last(c)
			if enter(s, clean(d)) {
				select_name(s, name)
				return
			}
		case .None: // a path that is gone: try its folder
			d, _ := split_last(c)
			if d != "" && s.fs.kind(s.fs.data, clean(d)) == .Dir && enter(s, clean(d)) {return}
		}
	}
	if s.fs.home != nil {
		if h := s.fs.home(s.fs.data, context.temp_allocator); h != "" && enter(s, clean(h)) {return}
	}
	roots := make([dynamic]string, context.temp_allocator)
	s.fs.roots(s.fs.data, &roots, context.temp_allocator)
	if len(roots) > 0 && enter(s, roots[0]) {return}
	enter(s, "")
}

destroy :: proc(s: ^State) {
	virtual.arena_destroy(&s.keep)
	virtual.arena_destroy(&s.list_mem)
	s^ = {}
}

is_open :: proc(s: ^State) -> bool {return s.is_open}

// Hides the picker without a Result. Memory stays until the next open or destroy.
close :: proc(s: ^State) {
	s.is_open = false
	s.pend = {}
	s.active = 0
	s.drag = false
}

// Lists `dir` and makes it current; false (and Unreadable) when it can't be read.
go :: proc(s: ^State, dir: string) -> bool {
	tmp := make([dynamic]Entry, context.temp_allocator)
	if dir == "" {
		roots := make([dynamic]string, context.temp_allocator)
		s.fs.roots(s.fs.data, &roots, context.temp_allocator)
		for r in roots {append(&tmp, Entry{name = r, kind = .Dir})}
	} else if !s.fs.list(s.fs.data, dir, &tmp, context.temp_allocator) {
		s.err = .Unreadable
		return false
	}
	s.dir = strings.clone(dir, virtual.arena_allocator(&s.keep))
	virtual.arena_free_all(&s.list_mem)
	la := virtual.arena_allocator(&s.list_mem)
	s.entries = make([dynamic]Row_Data, 0, len(tmp), la)
	s.visible = make([dynamic]int, 0, len(tmp), la)
	for e in tmp {
		r := Row_Data{entry = e}
		r.name = strings.clone(e.name, la)
		if e.kind == .File {r.size_text = size_text(e.size, la)}
		if e.mtime != {} {r.date_text = date_text(time.time_add(e.mtime, s.opt.utc_offset), la)}
		append(&s.entries, r)
	}
	slice.sort_by(s.entries[:], proc(a, b: Row_Data) -> bool {
		if a.kind != b.kind {return a.kind == .Dir}
		la, lb := lower(a.name), lower(b.name)
		return la != lb ? la < lb : a.name < b.name
	})
	s.filter = ""
	s.cursor = -1
	s.scroll = 0
	s.err = .None
	refilter(s)
	return true
}

// Enters `dir` with the field set to it plus a separator, ready to type a name.
enter :: proc(s: ^State, dir: string) -> bool {
	if !go(s, dir) {return false}
	field_set(&s.field, join(dir, ""))
	s.field_kind = dir == "" ? .None : .Dir
	return true
}

go_up :: proc(s: ^State) {
	if !can_up(s) {return}
	from := s.dir
	if enter(s, parent(s.dir)) {
		_, name := split_last(from)
		if s.dir == "" {name = from}
		select_name(s, name, set_field = false)
	}
}

can_up :: proc(s: ^State) -> bool {return s.dir != "" && parent(s.dir) != s.dir}

shown :: proc(s: ^State, e: Row_Data) -> bool {
	if !s.show_hidden && strings.has_prefix(e.name, ".") {return false}
	if s.filter != "" && !has_prefix_fold(e.name, s.filter) {return false}
	if e.kind == .Dir {return true}
	if s.opt.mode == .Open_Dir {return false}
	if len(s.opt.patterns) == 0 {return true}
	for p in s.opt.patterns {if glob(p, e.name) {return true}}
	return false
}

// Rebuilds `visible`, keeping the cursor's entry; with a filter the first match is current.
refilter :: proc(s: ^State) {
	was := s.cursor >= 0 && s.cursor < len(s.visible) ? s.visible[s.cursor] : -1
	clear(&s.visible)
	s.cursor = -1
	for e, i in s.entries {
		if !shown(s, e) {continue}
		if i == was {s.cursor = len(s.visible)}
		append(&s.visible, i)
	}
	if s.cursor < 0 && s.filter != "" && len(s.visible) > 0 {s.cursor = 0}
	s.follow = true
}

cursor_entry :: proc(s: ^State) -> (^Row_Data, bool) {
	if s.cursor < 0 || s.cursor >= len(s.visible) {return nil, false}
	return &s.entries[s.visible[s.cursor]], true
}

entry_path :: proc(s: ^State, e: ^Row_Data) -> string {return join(s.dir, e.name)}

// Makes visible row `vi` current and puts its path in the field.
select :: proc(s: ^State, vi: int, set_field := true) {
	if vi < 0 || vi >= len(s.visible) {return}
	s.cursor = vi
	s.follow = true
	if set_field {
		e := &s.entries[s.visible[vi]]
		field_set(&s.field, entry_path(s, e))
		s.field_kind = e.kind
	}
}

select_name :: proc(s: ^State, name: string, set_field := true) {
	for i, vi in s.visible {
		if s.entries[i].name == name {
			select(s, vi, set_field)
			return
		}
	}
}

move_cursor :: proc(s: ^State, delta: int) {
	n := len(s.visible)
	if n == 0 {return}
	i := s.cursor < 0 ? (delta > 0 ? 0 : n - 1) : clamp(s.cursor + delta, 0, n - 1)
	select(s, i)
}

// Double click or Enter on a row: enter a folder, pick a file.
activate :: proc(s: ^State, vi: int) -> Result {
	if vi < 0 || vi >= len(s.visible) {return nil}
	e := &s.entries[s.visible[vi]]
	if e.kind == .Dir {
		enter(s, clean(entry_path(s, e)))
		return nil
	}
	if s.opt.mode == .Open_File {return pick(s, entry_path(s, e))}
	return nil
}

pick :: proc(s: ^State, path: string) -> Result {
	s.result = strings.clone(path, virtual.arena_allocator(&s.keep))
	s.is_open = false
	return Picked{s.result}
}

cancel :: proc(s: ^State) -> Result {
	s.is_open = false
	return Cancelled{}
}

// The field's text as an absolute path: `~` is home, relative names are inside the folder.
field_path :: proc(s: ^State) -> string {
	t := field_str(&s.field)
	if t == "~" || (len(t) > 1 && t[0] == '~' && is_sep(t[1])) {
		if s.fs.home != nil {
			if h := s.fs.home(s.fs.data, context.temp_allocator); h != "" {return join(h, t[min(2, len(t)):])}
		}
	}
	if is_abs(t) || s.dir == "" {return t}
	return join(s.dir, t)
}

// After typing: a path into another existing folder goes there; the name after the last
// separator filters the list.
field_changed :: proc(s: ^State) {
	full := field_path(s)
	s.err = .None
	d, name := split_last(full)
	if d != "" {
		dd := clean(d)
		if dd != s.dir && s.fs.kind(s.fs.data, dd) == .Dir {go(s, dd)}
		if dd != s.dir {name = ""}
	}
	s.filter = string(s.filter_buf[:copy(s.filter_buf[:], name)])
	refilter(s)
	s.field_kind = full == "" ? .None : s.fs.kind(s.fs.data, clean(full))
}

// Enter: a folder is entered, a file picked; a name that doesn't exist takes the current row.
// Open_Dir picks the folder the field shows once it is the current one.
submit :: proc(s: ^State) -> Result {
	t := clean(field_path(s))
	k := t == "" ? Kind.None : s.fs.kind(s.fs.data, t)
	switch {
	case k == .File && s.opt.mode == .Open_File:
		return pick(s, t)
	case k == .Dir && t == s.dir && s.opt.mode == .Open_Dir:
		return pick(s, t)
	case k == .Dir && t != s.dir:
		enter(s, t)
		return nil
	case s.cursor >= 0 && (k == .None || t == s.dir):
		return activate(s, s.cursor)
	case k == .None && t != "":
		s.err = .Not_Found
	}
	return nil
}

// OK button. Open_File: like Enter. Open_Dir: the folder named in the field, else the current one.
ok :: proc(s: ^State) -> Result {
	if s.opt.mode == .Open_File {return submit(s)}
	t := clean(field_path(s))
	if t != "" && s.fs.kind(s.fs.data, t) == .Dir {return pick(s, t)}
	if s.dir != "" {return pick(s, s.dir)}
	return nil
}

ok_enabled :: proc(s: ^State) -> bool {
	if s.opt.mode == .Open_Dir {return s.field_kind == .Dir || s.dir != ""}
	return s.field_kind != .None || s.cursor >= 0
}

// Tab: extends the typed name to the longest prefix all matches share; one folder match is entered.
complete :: proc(s: ^State) {
	if len(s.visible) == 0 {return}
	first := s.entries[s.visible[0]].name
	n := len(first)
	for i in s.visible[1:] {
		name := s.entries[i].name
		m := 0
		for m < n && m < len(name) && lower(first[m:m + 1]) == lower(name[m:m + 1]) {m += 1}
		n = m
	}
	for n > 0 && n < len(first) && (first[n] & 0xC0) == 0x80 {n -= 1}
	if len(s.visible) == 1 {
		e := &s.entries[s.visible[0]]
		p := entry_path(s, e)
		if e.kind == .Dir {p = join(p, "")}
		field_set(&s.field, p)
	} else if n > len(s.filter) {
		field_set(&s.field, join(s.dir, first[:n]))
	} else {
		return
	}
	field_changed(s)
}

toggle_hidden :: proc(s: ^State) {
	s.show_hidden = !s.show_hidden
	refilter(s)
}

status_text :: proc(s: ^State) -> string {
	if s.dir == "" {return ""}
	dirs, files := 0, 0
	for i in s.visible {if s.entries[i].kind == .Dir {dirs += 1} else {files += 1}}
	plural :: proc(n: int, one, many: string) -> string {return n == 1 ? one : many}
	if s.opt.mode == .Open_Dir {return fmt.bprintf(s.status_buf[:], "%d %s", dirs, plural(dirs, "folder", "folders"))}
	return fmt.bprintf(s.status_buf[:], "%d %s, %d %s", dirs, plural(dirs, "folder", "folders"), files, plural(files, "file", "files"))
}

size_text :: proc(n: i64, allocator := context.allocator) -> string {
	if n < 1024 {return fmt.aprintf("%d B", n, allocator = allocator)}
	units := [?]string{"KB", "MB", "GB", "TB"}
	v := f64(n) / 1024
	u := 0
	for v >= 1024 && u < len(units) - 1 {
		v /= 1024
		u += 1
	}
	return fmt.aprintf(v < 10 ? "%.1f %s" : "%.0f %s", v, units[u], allocator = allocator)
}

date_text :: proc(t: time.Time, allocator := context.allocator) -> string {
	y, mo, d := time.date(t)
	h, mi, _ := time.clock(t)
	return fmt.aprintf("%04d-%02d-%02d %02d:%02d", y, int(mo), d, h, mi, allocator = allocator)
}
