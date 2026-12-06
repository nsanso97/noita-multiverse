package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// True if a client is connected to a port the proxy listens on (loopback).
ew_connected :: proc(proxy_pid: int) -> bool {
	dir := fmt.tprintf("/proc/%d/fd", proxy_pid)
	files, err := os.read_directory_by_path(dir, 0, context.temp_allocator)
	if err != nil {return false}
	inodes := make([dynamic]u64, context.temp_allocator)
	for fi in files {
		l, e := os.read_link(fi.fullpath, context.temp_allocator)
		if e != nil || !strings.has_prefix(l, "socket:[") || !strings.has_suffix(l, "]") {continue}
		if n, ok := strconv.parse_u64(l[8:len(l) - 1], 10); ok {append(&inodes, n)}
	}
	tables := make([dynamic]string, context.temp_allocator)
	for p in ([]string{"/proc/net/tcp", "/proc/net/tcp6"}) {
		d, e := os.read_entire_file(p, context.temp_allocator)
		if e == nil {append(&tables, string(d))}
	}
	return ew_tcp_connected(tables[:], inodes[:])
}
