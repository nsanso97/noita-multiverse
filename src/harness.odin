package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import clay "../vendor/clay-odin"
import mu "vendor:microui"
import rl "vendor:raylib"

// Test harness, compiled in only with -define:HARNESS=true. See harness.sh.
HARNESS :: #config(HARNESS, false)

key_pressed :: proc(k: rl.KeyboardKey) -> bool {
	when HARNESS {return hs.raw_key == k} else {return rl.IsKeyPressed(k)}
}

key_pressed_repeat :: proc(k: rl.KeyboardKey) -> bool {
	when HARNESS {return hs.raw_key == k} else {return rl.IsKeyPressed(k) || rl.IsKeyPressedRepeat(k)}
}

// Names an icon-only widget so the harness can click it (no-op in normal builds).
hname :: proc(name: string, r: Rect) {
	when HARNESS {append(&hs.names, Shown{name, r, {}})}
}

when HARNESS {

Step_Kind :: enum {
	Idle,
	Move,
	Down,
	Up,
	Text,
	Key_Down,
	Key_Up,
	Raw_Key,
	Scroll,
}

Step :: struct {
	kind: Step_Kind,
	x, y: i32,
	text: string,
	key:  mu.Key,
	raw:  rl.KeyboardKey,
}

Shown :: struct {
	text:  string,
	rect:  Rect,
	color: Color,
}

// Protocol: harness.sh writes <dir>/cmd ("id N" + one command per line); the app runs the lines in order,
// one per frame plus the frames their input needs, then writes <dir>/out ("id N" + results).
hs: struct {
	dir:        string,
	frame:      virtual.Arena, // texts of the last rendered frame
	batch:      virtual.Arena, // current command batch
	texts:      [dynamic]Shown,
	names:      [dynamic]Shown, // icon-only widgets, filled during ui()
	ids:        [dynamic]string, // Clay element ids of the last layout
	ids_arena:  virtual.Arena,
	steps:      [dynamic]Step,
	lines:      [dynamic]string,
	id:         string,
	out:        strings.Builder,
	active:     bool,
	wait_until: f64,
	wait_idle:  bool,
	shot:       string,
	cur:        Step,
	raw_key:    rl.KeyboardKey,
	mx, my:     i32,
}

harness_init :: proc() {
	hs.dir = os.lookup_env("NMV_HARNESS_DIR", heap) or_else ".tmp/harness"
	if e, bad := mkdir_all(hs.dir).?; bad {fmt.eprintln("harness:", e)}
	os.remove(join(hs.dir, "cmd"))
	os.remove(join(hs.dir, "out"))
	_ = virtual.arena_init_growing(&hs.frame)
	_ = virtual.arena_init_growing(&hs.batch)
	_ = virtual.arena_init_growing(&hs.ids_arena)
	hs.ids = make([dynamic]string, heap)
	hs.texts = make([dynamic]Shown, heap)
	hs.names = make([dynamic]Shown, heap)
	hs.steps = make([dynamic]Step, heap)
	hs.lines = make([dynamic]string, heap)
	fmt.eprintln("harness: listening in", hs.dir)
}

// Called once per frame before input. Returns true to quit.
harness_frame :: proc(app: ^App) -> bool {
	hs.cur = {}
	hs.raw_key = .KEY_NULL
	if len(hs.steps) > 0 {
		hs.cur = pop_front(&hs.steps)
		if hs.cur.kind == .Raw_Key {hs.raw_key = hs.cur.raw}
		return false
	}
	now := rl.GetTime()
	if hs.wait_idle {
		if app.job == nil {
			hs.wait_idle = false
			hs.wait_until = 0
			out("idle: ok")
			step({kind = .Idle}) // let the result render before the next dump
		} else if now >= hs.wait_until {
			hs.wait_idle = false
			out(fmt.tprintf("idle: timeout, job %q still running", app.job.label))
		}
		return false
	}
	if now < hs.wait_until || hs.shot != "" {return false}
	if hs.active {
		if len(hs.lines) == 0 {
			finish()
			return false
		}
		return exec(app, pop_front(&hs.lines))
	}
	poll_cmd()
	return false
}

harness_after_render :: proc() {
	if hs.shot == "" {return}
	screenshot(hs.shot)
	out(fmt.tprintf("shot: %s", hs.shot))
	hs.shot = ""
}

harness_input :: proc(ctx: ^mu.Context) {
	clear(&hs.names)
	c := hs.cur
	if c.kind == .Move {hs.mx, hs.my = c.x, c.y}
	mu.input_mouse_move(ctx, hs.mx, hs.my)
	gin.pointer = {hs.mx, hs.my}
	#partial switch c.kind {
	case .Down:
		mu.input_mouse_down(ctx, hs.mx, hs.my, .LEFT)
		gin.down, gin.pressed = true, true
	case .Up:
		mu.input_mouse_up(ctx, hs.mx, hs.my, .LEFT)
		gin.down, gin.released = false, true
	case .Text:
		mu.input_text(ctx, c.text)
		gin_text(c.text)
	case .Key_Down:
		mu.input_key_down(ctx, c.key)
		#partial switch c.key {
		case .BACKSPACE: gin.keys += {.Backspace}
		case .DELETE: gin.keys += {.Delete}
		case .LEFT: gin.keys += {.Left}
		case .RIGHT: gin.keys += {.Right}
		case .HOME: gin.keys += {.Home}
		case .END: gin.keys += {.End}
		}
	case .Key_Up: mu.input_key_up(ctx, c.key)
	case .Raw_Key:
		#partial switch c.raw {
		case .ENTER: gin.keys += {.Enter}
		case .ESCAPE: gin.keys += {.Escape}
		}
	case .Scroll:
		mu.input_scroll(ctx, 0, c.y)
		gin.wheel = f32(c.y) / -12
	}
}

harness_begin_ids :: proc() {
	clear(&hs.ids)
	virtual.arena_free_all(&hs.ids_arena)
}

harness_note_id :: proc(e: clay.ElementId) {
	if e.stringId.length > 0 {
		s := string(([^]u8)(e.stringId.chars)[:e.stringId.length])
		append(&hs.ids, strings.clone(s, virtual.arena_allocator(&hs.ids_arena)))
	}
}

harness_begin_render :: proc() {
	clear(&hs.texts)
	virtual.arena_free_all(&hs.frame)
}

harness_text_at :: proc(text: string, r: Rect, c: Color) {
	append(&hs.texts, Shown{strings.clone(text, virtual.arena_allocator(&hs.frame)), r, c})
}

@(private = "file")
poll_cmd :: proc() {
	path := join(hs.dir, "cmd")
	if !os.exists(path) {return}
	virtual.arena_free_all(&hs.batch)
	ba := virtual.arena_allocator(&hs.batch)
	data, e := os.read_entire_file(path, ba)
	os.remove(path)
	if e != nil {return}
	clear(&hs.lines)
	hs.out = strings.builder_make(ba)
	hs.id = ""
	for line in strings.split_lines(string(data), ba) {
		l := strings.trim_space(line)
		if l == "" {continue}
		if strings.has_prefix(l, "id ") {hs.id = l[3:]; continue}
		append(&hs.lines, l)
	}
	hs.active = true
}

@(private = "file")
finish :: proc() {
	hs.active = false
	tmp := join(hs.dir, "out.tmp")
	body := fmt.tprintf("id %s\n%s", hs.id, strings.to_string(hs.out))
	if e := os.write_entire_file(tmp, transmute([]u8)body); e == nil {
		os.rename(tmp, join(hs.dir, "out"))
	}
}

@(private = "file")
out :: proc(s: string) {
	strings.write_string(&hs.out, s)
	strings.write_byte(&hs.out, '\n')
}

@(private = "file")
step :: proc(s: Step) {append(&hs.steps, s)}

@(private = "file")
cut :: proc(s: string) -> (head, rest: string) {
	i := strings.index_byte(s, ' ')
	if i < 0 {return s, ""}
	return s[:i], strings.trim_left_space(s[i + 1:])
}

@(private = "file")
find_text :: proc(text: string, nth: int) -> (Shown, bool) {
	n := 0
	for t in hs.texts {
		if t.text == text {
			n += 1
			if n == nth {return t, true}
		}
	}
	for t in hs.names {
		if t.text == text {
			n += 1
			if n == nth {return t, true}
		}
	}
	return {}, false
}

@(private = "file")
click_at :: proc(x, y: i32) {
	step({kind = .Move, x = x, y = y})
	step({kind = .Idle}) // microui needs a hover frame before the press
	step({kind = .Down})
	step({kind = .Up})
	step({kind = .Idle})
}

@(private = "file")
key_by_name :: proc(name: string) -> (mu.Key, bool) {
	switch name {
	case "backspace": return .BACKSPACE, true
	case "delete": return .DELETE, true
	case "enter": return .RETURN, true
	case "left": return .LEFT, true
	case "right": return .RIGHT, true
	case "home": return .HOME, true
	case "end": return .END, true
	}
	return {}, false
}

@(private = "file")
to_int :: proc(s: string) -> int {
	n, _ := strconv.parse_int(s)
	return n
}

// Commands:
//   click TEXT (drawn text, an icon button name: Rename Pin Unpin More, or #ELEMENT_ID of a Clay element, listed by dump) | dblclick TEXT | shiftclick TEXT (edits number fields) | clicknth N TEXT | clickoff DX DY TEXT | clickat X Y   (microui units) | hover TEXT | hoverat X Y
//   type TEXT | key NAME [COUNT] (up down backspace delete enter escape left right home end) | scroll DY
//   wait SECS | idle [TIMEOUT]   (until no background job) | dump | shot FILE.png | quit
@(private = "file")
exec :: proc(app: ^App, line: string) -> bool {
	cmd, rest := cut(line)
	ba := virtual.arena_allocator(&hs.batch)
	switch cmd {
	case "click", "clicknth", "clickoff", "shiftclick", "dblclick":
		nth := 1
		dx, dy: int
		text := rest
		if cmd == "clicknth" {
			a: string
			a, text = cut(rest)
			nth = to_int(a)
		} else if cmd == "clickoff" {
			a, b: string
			a, text = cut(rest)
			b, text = cut(text)
			dx, dy = to_int(a), to_int(b)
		}
		t, ok := find_text(text, nth)
		if text != "" && text[0] == '#' { // Clay element id
			d := clay.GetElementData(clay.ID(text[1:]))
			if d.found {t, ok = Shown{text, rect_units(d.boundingBox), {}}, true}
		}
		if !ok {
			out(fmt.tprintf("error: no text %q (#%d) on screen", text, nth))
			return false
		}
		if cmd == "shiftclick" {step({kind = .Key_Down, key = .SHIFT})}
		click_at(t.rect.x + t.rect.w / 2 + i32(dx), t.rect.y + t.rect.h / 2 + i32(dy))
		if cmd == "dblclick" {
			step({kind = .Down})
			step({kind = .Up})
			step({kind = .Idle})
		}
		if cmd == "shiftclick" {step({kind = .Key_Up, key = .SHIFT})}
		out(fmt.tprintf("%s: %q", cmd, text))
	case "hover", "hoverat":
		x, y: i32
		if cmd == "hover" {
			t, ok := find_text(rest, 1)
			if !ok {
				out(fmt.tprintf("error: no text %q on screen", rest))
				return false
			}
			x, y = t.rect.x + t.rect.w / 2, t.rect.y + t.rect.h / 2
		} else {
			a, b := cut(rest)
			x, y = i32(to_int(a)), i32(to_int(b))
		}
		step({kind = .Move, x = x, y = y})
		step({kind = .Idle})
		step({kind = .Idle})
		out(fmt.tprintf("%s: %d %d", cmd, x, y))
	case "clickat":
		a, b := cut(rest)
		click_at(i32(to_int(a)), i32(to_int(b)))
		out(fmt.tprintf("clickat: %s", rest))
	case "type":
		step({kind = .Text, text = strings.clone(rest, ba)})
		step({kind = .Idle})
		out(fmt.tprintf("type: %q", rest))
	case "key":
		name, cnt := cut(rest)
		n := cnt == "" ? 1 : to_int(cnt)
		for _ in 0 ..< n {
			switch name {
			case "escape":
				step({kind = .Raw_Key, raw = .ESCAPE})
			case "up", "down":
				step({kind = .Raw_Key, raw = name == "up" ? .UP : .DOWN})
			case "enter":
				step({kind = .Raw_Key, raw = .ENTER})
				fallthrough
			case:
				k, ok := key_by_name(name)
				if !ok {
					out(fmt.tprintf("error: unknown key %q", name))
					return false
				}
				step({kind = .Key_Down, key = k})
				step({kind = .Key_Up, key = k})
			}
		}
		step({kind = .Idle})
		out(fmt.tprintf("key: %s x%d", name, n))
	case "scroll":
		step({kind = .Scroll, y = i32(to_int(rest))})
		step({kind = .Idle})
		out(fmt.tprintf("scroll: %s", rest))
	case "wait":
		secs, _ := strconv.parse_f64(rest)
		hs.wait_until = rl.GetTime() + secs
		out(fmt.tprintf("wait: %ss", rest))
	case "idle":
		secs := 120.0
		if rest != "" {secs, _ = strconv.parse_f64(rest)}
		hs.wait_idle = true
		hs.wait_until = rl.GetTime() + secs
	case "size": // size W H, in units
		w, _, h := strings.partition(rest, " ")
		rl.SetWindowSize(i32(f32(to_int(w)) * k), i32(f32(to_int(h)) * k))
		out(fmt.tprintf("size: %s", rest))
	case "dump":
		dump(app)
	case "shot":
		hs.shot = strings.clone(rest, ba)
	case "quit":
		out("quit")
		finish()
		return true
	case:
		out(fmt.tprintf("error: unknown command %q", cmd))
	}
	return false
}

@(private = "file")
dump :: proc(app: ^App) {
	job := app.job == nil ? "none" : app.job.label
	out(fmt.tprintf("tab: %v  noita: %v  proxy: %v  job: %s  scale: %.2f", app.tab, app.running.noita, app.running.proxy, job, ui_scale))
	out(fmt.tprintf("window: screen %dx%d render %dx%d os %.2f k %.3f", rl.GetScreenWidth(), rl.GetScreenHeight(), rl.GetRenderWidth(), rl.GetRenderHeight(), os_scale, k))
	out(fmt.tprintf("selected: %q", app.selected))
	if c, ok := app.confirm.?; ok {
		out(fmt.tprintf("confirm: %q [%s]", c.title, c.ok))
		for l in strings.split_lines(c.warn, context.temp_allocator) {out(fmt.tprintf("  | %s", l))}
		if c.check_label != "" {out(fmt.tprintf("  [ ] %s (%v)", c.check_label, c.check))}
	} else {
		out("confirm: none")
	}
	out("element ids (x y w h):")
	for id in hs.ids {
		r, _ := element_rect(clay.ID(id))
		out(fmt.tprintf("  %4d %4d %4d %3d   #%s", r.x, r.y, r.w, r.h, id))
	}
	out("icon buttons (x y w h):")
	for t in hs.names {out(fmt.tprintf("  %4d %4d %4d %3d   %q", t.rect.x, t.rect.y, t.rect.w, t.rect.h, t.text))}
	out("screen (x y w h, * = dimmed/disabled):")
	for t in hs.texts {
		mark := t.color == COL_DIM || t.color == COL_DISABLED ? "*" : " "
		out(fmt.tprintf("  %4d %4d %4d %3d %s %q", t.rect.x, t.rect.y, t.rect.w, t.rect.h, mark, t.text))
	}
}

}
