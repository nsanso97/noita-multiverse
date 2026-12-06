package main

import "core:os"

NOITA_WAK :: "data/data.wak"

noita_dir_valid :: proc(dir: string) -> bool {
	return dir != "" && os.exists(join(dir, "data", "data.wak"))
}

// Noita install dir: `override` if valid, else searched in Steam libraries (no registry
// lookup on Windows: default Steam paths and drive letters C-F are tried).
find_noita_install :: proc(override := "", allocator := context.allocator) -> (dir: string, ok: bool) {
	context.allocator = allocator
	if noita_dir_valid(override) {return override, true}
	for lib in steam_libraries(context.temp_allocator) {
		if d := noita_in_library(lib); d != "" {return d, true}
	}
	return
}

noita_in_library :: proc(lib: string) -> string {
	d := join(lib, "steamapps", "common", "Noita")
	return noita_dir_valid(d) ? d : ""
}
