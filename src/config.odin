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
	cloud_warned:    bool,
	ui_scale:        f32, // 0 = auto (display scale)
	font:            string, // Font_Id key; "" = Noita's, else the embedded default
	noita_launch:    string, // "steam" | "custom"
	noita_cmd:       string, // shlex-split, run when noita_launch is "custom"
	ew_launch:       string, // "default" | "steam" | "custom": the proxy's --launch-cmd
	ew_cmd:          string,
}

Noita_Launch :: enum {
	Steam,
	Custom,
}

EW_Launch :: enum {
	Default,
	Steam,
	Custom,
}

NOITA_LAUNCH_KEYS := [Noita_Launch]string {
	.Steam  = "steam",
	.Custom = "custom",
}

EW_LAUNCH_KEYS := [EW_Launch]string {
	.Default = "default",
	.Steam   = "steam",
	.Custom  = "custom",
}

// Unknown or missing values fall back to the first.
noita_launch :: proc(s: Settings) -> Noita_Launch {
	for k, m in NOITA_LAUNCH_KEYS {if k == s.noita_launch {return m}}
	return .Steam
}

ew_launch :: proc(s: Settings) -> EW_Launch {
	for k, m in EW_LAUNCH_KEYS {if k == s.ew_launch {return m}}
	return .Default
}

DEFAULT_SETTINGS :: Settings{}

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
	return s
}

save_settings :: proc(s: Settings) -> Err {return save_json(settings_path(), s)}

data_dir :: proc(s: Settings) -> string {return s.data_dir != "" ? s.data_dir : default_app_dir()}

save_root :: proc(s: Settings) -> string {return s.noita_save_root != "" ? s.noita_save_root : detect_save_root()}

ew_state :: proc(s: Settings) -> string {return s.ew_save_state != "" ? s.ew_save_state : default_ew_state(s.proxy_exe)}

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

// Steam root plus the libraries in each root's libraryfolders.vdf, deduplicated.
steam_libraries :: proc(allocator := context.allocator, roots: []string = nil) -> [dynamic]string {
	context.allocator = allocator
	libs: [dynamic]string
	push :: proc(libs: ^[dynamic]string, p: string) {
		c, e := os.get_absolute_path(p, context.allocator)
		if e != nil {c = strings.clone(p)} // p may be temp memory (unplugged drive: no absolute path)
		for l in libs {
			if l == c {delete(c); return}
		}
		append(libs, c)
	}
	for root in (roots != nil ? roots : steam_roots(libs = true)) {
		if !os.exists(root) {continue}
		push(&libs, root)
		data, e := os.read_entire_file(join(root, "steamapps/libraryfolders.vdf"), context.temp_allocator)
		if e != nil {continue}
		for p in vdf_paths(string(data)) {push(&libs, p)}
	}
	return libs
}

// Entangled Worlds keeps run state in a per-user project dir; with a proxy.ron next to the
// proxy exe the proxy uses <exe folder>/save_state (noita_proxy/src/bookkeeping/save_paths.rs).
default_ew_state :: proc(proxy_exe := "") -> string {
	if proxy_exe != "" {
		real, e := os.get_absolute_path(proxy_exe, context.allocator) // the proxy uses current_exe(): symlinks resolved
		if e != nil {real = proxy_exe}
		if os.exists(join(dir_of(real), "proxy.ron")) {return join(dir_of(real), SAVE_STATE)}
	}
	when ODIN_OS == .Windows {
		d, _ := os.user_data_dir(context.allocator, roaming = true)
		return join(d, "entangledworlds", "data", "save_state")
	} else {
		d, _ := os.user_data_dir(context.allocator)
		return join(d, "entangledworlds", "save_state")
	}
}
