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

signal :: proc(pid: int, force: bool) {
	p, e := os.process_open(pid)
	if e != nil {return}
	if force {_ = os.process_kill(p)} else {_ = os.process_terminate(p)}
}

// Ask nicely (SIGTERM / WM_CLOSE), force after `grace`; returns once none remain.
close_procs :: proc(name: string, grace: time.Duration) -> Err {
	if name == "" {return nil}
	start := time.now()
	for pid in pids_named(name) {signal(pid, false)}
	forced := false
	for {
		left := pids_named(name)
		if len(left) == 0 {return nil}
		elapsed := time.since(start)
		if !forced && elapsed >= grace {
			for pid in left {signal(pid, true)}
			forced = true
		}
		if elapsed >= grace * 3 {return fmt.aprintf("%s did not exit", name)}
		time.sleep(250 * time.Millisecond)
	}
}

launch_steam :: proc() -> Err {
	when ODIN_OS == .Windows {
		return shell_open(STEAM_URL)
	} else {
		return spawn_detached({"xdg-open", STEAM_URL}, "")
	}
}

launch_proxy :: proc(exe: string) -> Err {
	if !os.exists(exe) {return fmt.aprintf("proxy not found: %s", exe)}
	return spawn_detached({exe}, dir_of(exe))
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

