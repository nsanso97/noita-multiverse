package main

import "core:encoding/json"
import "core:os"
import "core:strings"

APP_DIR :: "noita-multiverse"

Settings :: struct {
	data_dir:        string,
	noita_save_root: string,
	ew_save_state:   string,
	proxy_exe:       string,
	noita_install:   string, // "" = auto
	autosave:        bool, // copy after each of Noita's autosaves and on exit
	recent_limit:    int,
	cloud_warned:    bool,
	ui_scale:        f32, // 0 = OS scale
	font:            string, // Font_Id key; "" = Noita's, else the embedded default
}

DEFAULT_SETTINGS :: Settings {
	autosave     = true,
	recent_limit = 32,
}

Loaded :: struct {
	name: string,
	hash: string,
}

// Last loaded save per kind, to label Recent entries.
State :: struct {
	loaded: map[string]Loaded,
}

home_dir :: proc() -> string {
	h, _ := os.user_home_dir(context.allocator)
	return h
}

// Fixed location; holds settings.json even when data_dir is overridden.
default_app_dir :: proc() -> string {
	when ODIN_OS == .Windows {
		return join(home_dir(), "AppData", "LocalLow", APP_DIR)
	} else {
		d, _ := os.user_data_dir(context.allocator)
		return join(d, APP_DIR)
	}
}

load_json :: proc(path: string, v: ^$T) -> bool {
	data, e := os.read_entire_file(path, context.allocator)
	if e != nil {return false}
	return json.unmarshal(data, v) == nil
}

save_json :: proc(path: string, v: any) -> Err {
	mkdir_all(dir_of(path)) or_return
	data, me := json.marshal(v, {pretty = true})
	if me != nil {return "json encode failed"}
	tmp := strings.concatenate({path, ".tmp"})
	if e := os.write_entire_file(tmp, data); e != nil {return os_err("write", tmp, e)}
	if e := os.rename(tmp, path); e != nil {return os_err("rename", tmp, e)}
	return nil
}

settings_path :: proc() -> string {return join(default_app_dir(), "settings.json")}

load_settings :: proc() -> Settings {
	s := DEFAULT_SETTINGS
	load_json(settings_path(), &s)
	if s.recent_limit < 1 {s.recent_limit = 32}
	return s
}

save_settings :: proc(s: Settings) -> Err {return save_json(settings_path(), s)}

data_dir :: proc(s: Settings) -> string {return s.data_dir != "" ? s.data_dir : default_app_dir()}

save_root :: proc(s: Settings) -> string {return s.noita_save_root != "" ? s.noita_save_root : detect_save_root()}

ew_state :: proc(s: Settings) -> string {return s.ew_save_state != "" ? s.ew_save_state : default_ew_state()}

load_state :: proc(dir: string, allocator := context.allocator) -> State {
	context.allocator = allocator
	st: State
	load_json(join(dir, "state.json"), &st)
	return st
}

save_state :: proc(dir: string, st: State) -> Err {return save_json(join(dir, "state.json"), st)}

detect_save_root :: proc() -> string {
	when ODIN_OS == .Windows {
		p := join(home_dir(), "AppData", "LocalLow", "Nolla_Games_Noita")
		return os.exists(p) ? p : ""
	} else {
		suffix := "steamapps/compatdata/881100/pfx/drive_c/users/steamuser/AppData/LocalLow/Nolla_Games_Noita"
		for lib in steam_libraries() {
			p := join(lib, suffix)
			if os.exists(p) {return p}
		}
		return ""
	}
}

steam_libraries :: proc() -> [dynamic]string {
	home := home_dir()
	roots := []string {
		join(home, ".local/share/Steam"),
		join(home, ".steam/steam"),
		join(home, ".var/app/com.valvesoftware.Steam/.local/share/Steam"),
	}
	libs: [dynamic]string
	push :: proc(libs: ^[dynamic]string, p: string) {
		c, e := os.get_absolute_path(p, context.allocator)
		if e != nil {c = p}
		for l in libs {if l == c {return}}
		append(libs, c)
	}
	for root in roots {
		if !os.exists(root) {continue}
		push(&libs, root)
		data, e := os.read_entire_file(join(root, "steamapps/libraryfolders.vdf"), context.allocator)
		if e != nil {continue}
		for line in strings.split_lines(string(data)) {
			// "path"		"/some/dir"
			parts := strings.split(line, "\"")
			if len(parts) >= 4 && parts[1] == "path" {push(&libs, parts[3])}
		}
	}
	return libs
}

// Entangled Worlds keeps run state in a per-user project dir.
default_ew_state :: proc() -> string {
	when ODIN_OS == .Windows {
		d, _ := os.user_data_dir(context.allocator, roaming = true)
		return join(d, "entangledworlds", "data", "save_state")
	} else {
		d, _ := os.user_data_dir(context.allocator)
		return join(d, "entangledworlds", "save_state")
	}
}
