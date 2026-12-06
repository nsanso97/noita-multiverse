package filepicker

import "base:runtime"
import "core:strings"
import "core:testing"
import clay "clay:."

// In-memory tree: paths ending in "/" are folders.
@(private = "file")
Fake :: struct {
	paths: []string,
}

@(private = "file")
fake_fs :: proc(f: ^Fake) -> Fs {
	return {
		data = f,
		list = proc(data: rawptr, dir: string, out: ^[dynamic]Entry, allocator: runtime.Allocator) -> bool {
			f := (^Fake)(data)
			if fake_kind(f, dir) != .Dir {return false}
			pre := join(dir, "")
			for p in f.paths {
				if !strings.has_prefix(p, pre) || p == pre {continue}
				rest := p[len(pre):]
				is_dir := strings.has_suffix(rest, "/")
				name := strings.trim_suffix(rest, "/")
				if strings.contains(name, "/") {continue}
				append(out, Entry{name = strings.clone(name, allocator), kind = is_dir ? .Dir : .File, size = 10})
			}
			return true
		},
		kind = proc(data: rawptr, path: string) -> Kind {return fake_kind((^Fake)(data), path)},
		roots = proc(_: rawptr, out: ^[dynamic]string, allocator: runtime.Allocator) {append(out, strings.clone("/", allocator))},
		home = proc(_: rawptr, allocator: runtime.Allocator) -> string {return strings.clone("/home/u", allocator)},
	}
}

@(private = "file")
fake_kind :: proc(f: ^Fake, path: string) -> Kind {
	if path == "/" {return .Dir}
	for p in f.paths {
		if p == path {return .File}
		if p == join(path, "") {return .Dir}
	}
	return .None
}

@(private = "file")
TREE := []string {
	"/home/",
	"/home/u/",
	"/home/u/.cache/",
	"/home/u/Games/",
	"/home/u/Games/noita_proxy-linux/",
	"/home/u/Games/noita_proxy-linux/noita_proxy.x86_64",
	"/home/u/Games/noita_proxy-linux/libsteam_api.so",
	"/home/u/Games/notes.txt",
	"/home/u/Downloads/",
	"/home/u/b.txt",
	"/home/u/A.txt",
}

@(private = "file")
names :: proc(s: ^State) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i, n in s.visible {
		if n > 0 {strings.write_byte(&b, ' ')}
		strings.write_string(&b, s.entries[i].name)
	}
	return strings.to_string(b)
}

@(private = "file")
type :: proc(s: ^State, text: string, keys: bit_set[Key] = {}) {
	if field_edit(&s.field, text, keys) {field_changed(s)}
}

@(test)
opens_home_sorted_folders_first_hidden_off :: proc(t: ^testing.T) {
	f := Fake{TREE}
	s: State
	defer destroy(&s)
	open(&s, {}, fake_fs(&f))
	testing.expect_value(t, s.dir, "/home/u")
	testing.expect_value(t, names(&s), "Downloads Games A.txt b.txt")
	testing.expect_value(t, field_str(&s.field), "/home/u/")
	toggle_hidden(&s)
	testing.expect_value(t, names(&s), ".cache Downloads Games A.txt b.txt")
}

@(test)
start_file_is_selected :: proc(t: ^testing.T) {
	f := Fake{TREE}
	s: State
	defer destroy(&s)
	open(&s, {start = "/home/u/Games/notes.txt"}, fake_fs(&f))
	testing.expect_value(t, s.dir, "/home/u/Games")
	e, ok := cursor_entry(&s)
	testing.expect(t, ok && e.name == "notes.txt")
	testing.expect_value(t, field_str(&s.field), "/home/u/Games/notes.txt")
}

@(test)
missing_start_falls_back_to_its_folder_then_home :: proc(t: ^testing.T) {
	f := Fake{TREE}
	s: State
	defer destroy(&s)
	open(&s, {start = "/home/u/Games/gone.bin"}, fake_fs(&f))
	testing.expect_value(t, s.dir, "/home/u/Games")
	open(&s, {start = "/nope/x"}, fake_fs(&f))
	testing.expect_value(t, s.dir, "/home/u")
}

@(test)
patterns_filter_files_not_folders :: proc(t: ^testing.T) {
	f := Fake{TREE}
	s: State
	defer destroy(&s)
	open(&s, {start = "/home/u/Games/noita_proxy-linux", patterns = {"noita_proxy*"}}, fake_fs(&f))
	testing.expect_value(t, names(&s), "noita_proxy.x86_64")
	go_up(&s)
	testing.expect_value(t, names(&s), "noita_proxy-linux")
	e, ok := cursor_entry(&s)
	testing.expect(t, ok && e.name == "noita_proxy-linux") // came from there
}

@(test)
typing_filters_and_enters_folders :: proc(t: ^testing.T) {
	f := Fake{TREE}
	s: State
	defer destroy(&s)
	open(&s, {}, fake_fs(&f))
	type(&s, "g") // filter ignores case
	testing.expect_value(t, names(&s), "Games")
	testing.expect_value(t, s.cursor, 0)
	type(&s, "", {.Backspace})
	type(&s, "Games/")
	testing.expect_value(t, s.dir, "/home/u/Games")
	testing.expect_value(t, names(&s), "noita_proxy-linux notes.txt")
	type(&s, "", {.Backspace}) // "/home/u/Games": back in /home/u, filtered to Games
	testing.expect_value(t, s.dir, "/home/u")
	testing.expect_value(t, names(&s), "Games")
}

@(test)
tab_completes :: proc(t: ^testing.T) {
	f := Fake{TREE}
	s: State
	defer destroy(&s)
	open(&s, {}, fake_fs(&f))
	type(&s, "Ga")
	complete(&s)
	testing.expect_value(t, field_str(&s.field), "/home/u/Games/")
	testing.expect_value(t, s.dir, "/home/u/Games")
	type(&s, "no")
	complete(&s) // noita_proxy-linux and notes.txt share "no"
	testing.expect_value(t, field_str(&s.field), "/home/u/Games/no")
	type(&s, "i")
	complete(&s)
	testing.expect_value(t, field_str(&s.field), "/home/u/Games/noita_proxy-linux/")
}

@(test)
enter_picks_files_and_enters_folders :: proc(t: ^testing.T) {
	f := Fake{TREE}
	s: State
	defer destroy(&s)
	open(&s, {}, fake_fs(&f))
	field_set(&s.field, "Games/noita_proxy-linux")
	field_changed(&s)
	testing.expect(t, submit(&s) == nil)
	testing.expect_value(t, s.dir, "/home/u/Games/noita_proxy-linux")
	type(&s, "noi")
	r := submit(&s) // not a file: takes the first match
	p, ok := r.(Picked)
	testing.expect(t, ok)
	testing.expect_value(t, p.path, "/home/u/Games/noita_proxy-linux/noita_proxy.x86_64")
	testing.expect(t, !s.is_open)
}

@(test)
unknown_name_is_not_found :: proc(t: ^testing.T) {
	f := Fake{TREE}
	s: State
	defer destroy(&s)
	open(&s, {}, fake_fs(&f))
	type(&s, "zzz")
	testing.expect(t, submit(&s) == nil)
	testing.expect_value(t, s.err, Error.Not_Found)
}

@(test)
open_dir_mode :: proc(t: ^testing.T) {
	f := Fake{TREE}
	s: State
	defer destroy(&s)
	open(&s, {mode = .Open_Dir}, fake_fs(&f))
	testing.expect_value(t, names(&s), "Downloads Games")
	move_cursor(&s, 1)
	move_cursor(&s, 1)
	testing.expect_value(t, field_str(&s.field), "/home/u/Games")
	p, _ := ok(&s).(Picked) // OK takes the selected folder without entering it
	testing.expect_value(t, p.path, "/home/u/Games")
	open(&s, {mode = .Open_Dir}, fake_fs(&f))
	move_cursor(&s, 1)
	move_cursor(&s, 1)
	testing.expect(t, submit(&s) == nil) // Enter goes in
	testing.expect_value(t, s.dir, "/home/u/Games")
	p, _ = submit(&s).(Picked) // and again picks it
	testing.expect_value(t, p.path, "/home/u/Games")
}

@(test)
paths :: proc(t: ^testing.T) {
	testing.expect_value(t, parent("/home/u"), "/home")
	testing.expect_value(t, parent("/home"), "/")
	testing.expect_value(t, parent("/"), "/")
	testing.expect_value(t, clean("/a/b//"), "/a/b")
	testing.expect_value(t, clean("/"), "/")
	testing.expect_value(t, join("/", "a"), "/a")
	testing.expect(t, glob("noita_proxy*", "Noita_Proxy.exe"))
	testing.expect(t, glob("*.x86_64", "noita_proxy.x86_64"))
	testing.expect(t, !glob("*.exe", "noita_proxy.x86_64"))
	testing.expect(t, glob("a?c", "abc"))
}

@(test)
field_editing :: proc(t: ^testing.T) {
	f: Field
	field_set(&f, "/ab")
	field_edit(&f, "", {.Left})
	field_edit(&f, "é", {})
	testing.expect_value(t, field_str(&f), "/aéb")
	field_edit(&f, "", {.Backspace})
	testing.expect_value(t, field_str(&f), "/ab")
	field_edit(&f, "", {.Home})
	field_edit(&f, "", {.Delete})
	testing.expect_value(t, field_str(&f), "ab")
}

// ---- through Clay, with the default style ----

@(private = "file")
mono :: proc "c" (text: clay.StringSlice, _: ^clay.TextElementConfig, _: rawptr) -> clay.Dimensions {
	return {f32(text.length) * 8, 16}
}

@(private = "file")
frame :: proc(s: ^State, st: ^Style, inp: Input) -> (r: Result, texts: [dynamic]string, cmds: []clay.RenderCommand) {
	clay.SetLayoutDimensions({800, 600})
	clay.SetPointerState(inp.pointer, inp.down)
	clay.BeginLayout()
	r = layout(s, inp, st)
	arr := clay.EndLayout(0.016)
	cmds = arr.internalArray[:arr.length]
	texts = make([dynamic]string, context.temp_allocator)
	for &c in cmds {
		if c.commandType != .Text {continue}
		d := c.renderData.text
		testing_expect_visible(d.textColor)
		append(&texts, string(([^]u8)(d.stringContents.chars)[:d.stringContents.length]))
	}
	return
}

@(private = "file")
visible_ok: bool
@(private = "file")
testing_expect_visible :: proc(c: clay.Color) {if c[3] == 0 {visible_ok = false}}

@(private = "file")
has :: proc(list: []string, s: string) -> bool {
	for x in list {if x == s {return true}}
	return false
}

@(test)
default_style_renders_through_clay :: proc(t: ^testing.T) {
	mem := make([]u8, clay.MinMemorySize())
	defer delete(mem)
	arena := clay.CreateArenaWithCapacityAndMemory(uint(len(mem)), raw_data(mem))
	clay.Initialize(arena, {800, 600}, {})
	clay.SetMeasureTextFunction(mono, nil)
	f := Fake{TREE}
	s: State
	defer destroy(&s)
	st := default_style(mono)
	open(&s, {title = "Pick"}, fake_fs(&f))
	visible_ok = true
	frame(&s, &st, {})
	_, texts, cmds := frame(&s, &st, {})
	testing.expect(t, visible_ok) // every text has a colour
	for want in ([]string{"Pick", "Up", "Downloads", "Games", "A.txt", "Cancel", "Open", "2 folders, 2 files"}) {
		testing.expectf(t, has(texts[:], want), "missing %q in %v", want, texts)
	}
	// backdrop covers the layout
	full := false
	for &c in cmds {
		if part_of(c.userData) == .Backdrop && c.boundingBox.width == 800 && c.boundingBox.height == 600 {full = true}
	}
	testing.expect(t, full)

	// keyboard through layout: type into Games, Down, Enter enters the first folder
	frame(&s, &st, {text = "Games/"})
	testing.expect_value(t, s.dir, "/home/u/Games")
	frame(&s, &st, {keys = {.Down}})
	frame(&s, &st, {keys = {.Enter}})
	testing.expect_value(t, s.dir, "/home/u/Games/noita_proxy-linux")
	r, _, _ := frame(&s, &st, {keys = {.Down}})
	testing.expect(t, r == nil)
	r, _, _ = frame(&s, &st, {keys = {.Enter}})
	p, ok := r.(Picked)
	testing.expect(t, ok)
	testing.expect_value(t, p.path, "/home/u/Games/noita_proxy-linux/libsteam_api.so")

	// close from outside: no result, nothing laid out
	open(&s, {}, fake_fs(&f))
	frame(&s, &st, {})
	close(&s)
	r, texts, _ = frame(&s, &st, {keys = {.Escape}})
	testing.expect(t, r == nil && len(texts) == 0 && !is_open(&s))
}
