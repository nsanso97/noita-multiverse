package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:thread"
import "core:time"

NOITA :: "noita.exe"
STEAM_URL :: "steam://rungameid/881100"

Running :: struct {
	noita: bool,
	proxy: bool,
}

// Linux truncates /proc comm to 15 bytes.
name_matches :: proc(found, want: string) -> bool {
	f := strings.to_lower(found, context.temp_allocator)
	return f == want || (len(f) == 15 && strings.has_prefix(want, f))
}

proc_name :: proc(pid: int) -> string {
	when ODIN_OS == .Linux {
		d, e := os.read_entire_file(fmt.tprintf("/proc/%d/comm", pid), context.temp_allocator)
		return e == nil ? strings.trim_space(string(d)) : ""
	} else {
		info, e := os.process_info_by_pid(pid, {.Executable_Path}, context.temp_allocator)
		return e == nil ? base_name(info.executable_path) : ""
	}
}

pids_named :: proc(name: string) -> [dynamic]int {
	out := make([dynamic]int, context.temp_allocator)
	list, e := os.process_list(context.temp_allocator)
	if e != nil {return out}
	for pid in list {
		if name_matches(proc_name(pid), name) {append(&out, pid)}
	}
	return out
}

proxy_name :: proc(proxy_exe: string) -> string {
	return proxy_exe == "" ? "" : strings.to_lower(base_name(proxy_exe), context.temp_allocator)
}

game_status :: proc(proxy_exe: string) -> Running {
	pn := proxy_name(proxy_exe)
	return {noita = len(pids_named(NOITA)) > 0, proxy = pn != "" && len(pids_named(pn)) > 0}
}

launch_steam :: proc() -> Err {
	when ODIN_OS == .Windows {
		return shell_open(STEAM_URL)
	} else {
		return spawn_detached({"xdg-open", STEAM_URL}, "")
	}
}

// `launch_cmd` ("" = the proxy's own) goes as one argv element, no shell.
launch_proxy :: proc(exe: string, launch_cmd := "") -> Err {
	if !os.exists(exe) {return fmt.aprintf("proxy not found: %s", exe)}
	if launch_cmd == "" {return spawn_detached({exe}, dir_of(exe))}
	return spawn_detached({exe, "--launch-cmd", launch_cmd}, dir_of(exe))
}

// Run a user command line: split like a POSIX shell, or by Windows rules on Windows.
// Runs in the Noita install dir when known ("" = the app's own working dir).
launch_custom :: proc(cmd: string, install_dir := "") -> Err {
	when ODIN_OS == .Windows {
		args, ok := winargs_split(cmd, context.temp_allocator)
	} else {
		args, ok := shlex_split(cmd, context.temp_allocator)
	}
	if !ok {return "command has an unterminated quote or trailing backslash"}
	if len(args) == 0 {return "command is empty"}
	return spawn_detached(args[:], install_dir)
}

// The command Steam would run for Noita (for the proxy's --launch-cmd).
steam_cmd :: proc(install_dir: string) -> (cmd: string, err: Err) {
	if install_dir == "" {return "", "Noita install not found: set it in Settings"}
	root, ok := steam_find_root()
	if !ok {return "", "Steam not found"}
	return steam_noita_command(root, install_dir)
}

// Start and reap in the background so no zombie is left.
spawn_detached :: proc(cmd: []string, dir: string) -> Err {
	context.allocator = heap // callers' temp/job arenas die before the reaper does
	p, e := os.process_start({command = cmd, working_dir = dir})
	if e != nil {return os_err("start", cmd[0], e)}
	thread.create_and_start_with_poly_data(p, proc(p: os.Process) {
		_, _ = os.process_wait(p)
	}, self_cleanup = true)
	return nil
}
