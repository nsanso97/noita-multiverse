package main

import "base:runtime"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sync"

WORKSHOP_APP :: "881100"
MOD_DESC_MAX :: 60 // tooltip text doesn't wrap

// An enabled mod of a run, in load order.
Mod_Info :: struct {
	name:      string, // display name (mod.xml), else the folder name
	desc:      string, // shortened, "" if none
	installed: bool,
}

// Enabled mods of `<dir>/mod_config.xml`, in order. Pure; the lookup does the cache.
read_mods :: proc(dir: string, lookup: proc(name, id: string, user: rawptr) -> Mod_Info, user: rawptr, a := context.allocator) -> []Mod_Info {
	scratch: virtual.Arena
	if virtual.arena_init_growing(&scratch) != nil {return nil}
	defer virtual.arena_destroy(&scratch)
	context.allocator = virtual.arena_allocator(&scratch)
	context.temp_allocator = context.allocator
	data, err := os.read_entire_file(join(dir, "mod_config.xml"), context.allocator)
	if err != nil {return nil}
	root := xml_parse(string(data))
	if root == nil || root.name != "Mods" {return nil}
	out := make([dynamic]Mod_Info, a)
	for k in root.kids {
		if k.name != "Mod" || xa(k, "enabled") != "1" || xa(k, "name") == "" {continue}
		m := lookup(xa(k, "name"), xa(k, "workshop_item_id"), user)
		append(&out, Mod_Info{strings.clone(m.name, a), strings.clone(m.desc, a), m.installed})
	}
	return out[:]
}

// Looks for mods/<name>/mod.xml in the install, or the workshop folder of every library.
// Result strings are allocated with `a`.
resolve_mod :: proc(name, id: string, install: string, libs: []string, a: runtime.Allocator) -> Mod_Info {
	m := find_mod(name, id, install, libs)
	return {strings.clone(m.name, a), strings.clone(m.desc, a), m.installed} // after the copy: m points into temp memory
}

@(private = "file")
find_mod :: proc(name, id: string, install: string, libs: []string) -> (m: Mod_Info) {
	m.name = name
	try :: proc(folder: string, m: ^Mod_Info) -> bool {
		data, err := os.read_entire_file(join(folder, "mod.xml"), context.temp_allocator)
		if err != nil {return false}
		m.installed = true
		if r := xml_parse(string(data)); r != nil && r.name == "Mod" {
			if n := xa(r, "name"); n != "" {m.name = n}
			m.desc = short_desc(xa(r, "description"))
		}
		return true
	}
	if id != "" && id != "0" {
		for lib in libs {
			if try(join(lib, "steamapps", "workshop", "content", WORKSHOP_APP, id), &m) {return}
		}
	}
	if install != "" {try(join(install, "mods", name), &m)}
	return
}

// First line, whitespace collapsed, cut to MOD_DESC_MAX bytes on a rune boundary.
short_desc :: proc(s: string) -> string {
	line, _, _ := strings.partition(strings.trim_space(s), "\n")
	f := strings.fields(line, context.temp_allocator)
	t := strings.join(f, " ", context.temp_allocator)
	if len(t) <= MOD_DESC_MAX {return t}
	n := MOD_DESC_MAX
	for n > 0 && (t[n] & 0xC0) == 0x80 {n -= 1}
	return strings.concatenate({t[:n], "..."}, context.temp_allocator)
}

// ---- per-session cache (workers share it) ----

Mod_Env :: struct {
	install: string,
}

mods_mu: sync.Mutex
mods_cache: map[string]Mod_Info // heap strings; "name|id"
mods_libs: []string
mods_libs_set: bool

mod_lookup :: proc(name, id: string, user: rawptr) -> Mod_Info {
	env := (^Mod_Env)(user)
	key := strings.concatenate({name, "|", id}, context.temp_allocator)
	sync.guard(&mods_mu)
	if m, ok := mods_cache[key]; ok {return m}
	// Work in the caller's scratch (temp); only what the session cache keeps goes to the heap.
	context.allocator = context.temp_allocator
	if !mods_libs_set {
		l := steam_libraries(context.temp_allocator)
		libs := make([]string, len(l), heap)
		for p, i in l {libs[i] = strings.clone(p, heap)}
		mods_libs, mods_libs_set = libs, true
	}
	m := resolve_mod(name, id, env.install, mods_libs, heap)
	if mods_cache == nil {mods_cache = make(map[string]Mod_Info, heap)}
	mods_cache[strings.clone(key, heap)] = m
	return m
}

mods_cache_clear :: proc() {
	sync.guard(&mods_mu)
	for k, m in mods_cache {delete(k, heap); delete(m.name, heap); delete(m.desc, heap)}
	delete(mods_cache)
	mods_cache = nil
	for l in mods_libs {delete(l, heap)}
	delete(mods_libs, heap)
	mods_libs, mods_libs_set = nil, false
}

// ---- drawing ----

// Mods of the run as wrapping comma-separated names; not installed ones dimmed.
draw_mods :: proc(app: ^App, e: ^Entry, w: i32) {
	d := detail_for(app, e)
	if !sync.atomic_load(&d.done) || len(d.mods) == 0 {return}
	section_label("Mods")
	if box(ID_ANON, {dir = .Column, gap = SP1}) {
		i := 0
		for i < len(d.mods) {
			// greedy row: names with their trailing comma, SP2 apart
			j, used := i, i32(0)
			for j < len(d.mods) {
				cw := tw(d.mods[j].name) + (j + 1 < len(d.mods) ? tw(",") : 0)
				if j > i && used + SP2 + cw > w {break}
				used += (j > i ? SP2 : 0) + cw
				j += 1
			}
			if box(ID_ANON, {h = sz_fixed(TXT_H), gap = SP2, ay = .Center}) {
				for k in i ..< j {
					m := d.mods[k]
					id := eid("mod", u32(k))
					txt := k + 1 < len(d.mods) ? strings.concatenate({fit(m.name, w), ","}, context.temp_allocator) : fit(m.name, w)
					if box(id, {h = sz_fixed(TXT_H), ay = .Center}) {label(txt, m.installed ? COL_TEXT : COL_DISABLED)}
					if hover_el(id) {
						if !m.installed {
							tip_begin()
							tip_text("not installed", COL_DIM)
						} else if m.desc != "" {
							tip_begin()
							tip_text(m.desc)
						}
					}
				}
			}
			i = j
		}
	}
}
