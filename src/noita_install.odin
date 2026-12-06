package main

import "core:os"
import "core:strings"

NOITA_WAK :: "data/data.wak"

noita_dir_valid :: proc(dir: string) -> bool {
	return dir != "" && os.exists(join(dir, "data", "data.wak"))
}

// Noita install dir: `override` if valid, else searched in Steam libraries (no registry
// lookup on Windows: default Steam paths and drive letters C-F are tried).
find_noita_install :: proc(override := "", allocator := context.allocator) -> (dir: string, ok: bool) {
	context.allocator = allocator
	if noita_dir_valid(override) {return override, true}
	roots := make([dynamic]string, context.temp_allocator)
	when ODIN_OS == .Windows {
		for d in ([]string{"C", "D", "E", "F"}) {
			for s in ([]string{"Program Files (x86)\\Steam", "Program Files\\Steam", "Steam", "SteamLibrary"}) {
				append(&roots, strings.concatenate({d, ":\\", s}, context.temp_allocator))
			}
		}
	} else {
		home := os.get_env("HOME", context.temp_allocator)
		if home != "" {
			append(&roots, join(home, ".local", "share", "Steam"))
			append(&roots, join(home, ".steam", "steam"))
			append(&roots, join(home, ".steam", "root"))
			append(&roots, join(home, ".var", "app", "com.valvesoftware.Steam", ".local", "share", "Steam"))
		}
	}
	for r in roots {
		if d := noita_in_library(r); d != "" {return d, true}
		vdf, e := os.read_entire_file(join(r, "steamapps", "libraryfolders.vdf"), context.temp_allocator)
		if e != nil {continue}
		for lib in vdf_paths(string(vdf)) {
			if d := noita_in_library(lib); d != "" {return d, true}
		}
	}
	return
}

noita_in_library :: proc(lib: string) -> string {
	d := join(lib, "steamapps", "common", "Noita")
	return noita_dir_valid(d) ? d : ""
}

// Values of `"path"  "..."` lines in libraryfolders.vdf (backslashes are escaped).
vdf_paths :: proc(s: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	rest := s
	for line in strings.split_lines_iterator(&rest) {
		t := strings.trim_space(line)
		if !strings.has_prefix(t, "\"path\"") {continue}
		t = strings.trim_space(t[6:])
		if len(t) < 2 || t[0] != '"' {continue}
		e := strings.last_index_byte(t, '"')
		if e < 1 {continue}
		v, _ := strings.replace_all(t[1:e], "\\\\", "\\", context.temp_allocator)
		append(&out, v)
	}
	return out[:]
}
