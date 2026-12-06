package main

import "core:os"
import "core:strconv"
import "core:strings"

// Entangled Worlds helpers. ew_connected is in ew_linux.odin / ew_windows.odin.

// Reads the EW seed from run_info_v2.bit.
ew_read_seed :: proc(path: string) -> (seed: u64, ok: bool) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {return}
	return ew_decode_run_info(data)
}

// u32 LE size + one literal-only LZ4 block; payload = bitcode header + packed u64.
ew_decode_run_info :: proc(data: []u8) -> (seed: u64, ok: bool) {
	if len(data) < 6 {return}
	size := int(u32(data[0]) | u32(data[1]) << 8 | u32(data[2]) << 16 | u32(data[3]) << 24)
	tok := data[4]
	if int(tok >> 4) != size || size >= 15 || tok & 0x0F != 0 {return}
	if len(data) != 5 + size {return}
	raw := data[5:]
	width: int
	switch raw[0] {
	case 0x06: width = 1
	case 0x04: width = 2
	case 0x02: width = 4
	case 0x00: width = 8
	case: return
	}
	if len(raw) != 1 + width {return}
	for i in 0 ..< width {seed |= u64(raw[1 + i]) << uint(8 * i)}
	return seed, true
}

// Mimics LuaJIT's double -> int conversion in SetWorldSeed(tonumber(seed)).
ew_noita_seed :: proc(ew_seed: u64) -> u32 {
	s := ew_seed == 0 ? 1 : ew_seed
	d := f64(s) + 6755399441055744.0
	return u32(transmute(u64)d)
}

// Pure Linux part: tables are /proc/net/tcp and /proc/net/tcp6 contents,
// inodes are the proxy's socket inodes. True if a loopback ESTABLISHED row
// touches a port the proxy listens on.
ew_tcp_connected :: proc(tables: []string, inodes: []u64) -> bool {
	Row :: struct {
		lport, rport: u16,
		loop:         bool,
		st:           int,
		inode:        u64,
	}
	rows := make([dynamic]Row, context.temp_allocator)
	for text in tables {
		it := text
		for line in strings.split_lines_iterator(&it) {
			f := strings.fields(line, context.temp_allocator)
			if len(f) < 10 {continue}
			la, lp, ok1 := ew_split_addr(f[1])
			ra, rp, ok2 := ew_split_addr(f[2])
			st, ok3 := strconv.parse_int(f[3], 16)
			ino, ok4 := strconv.parse_u64(f[9], 10)
			if !(ok1 && ok2 && ok3 && ok4) {continue}
			append(&rows, Row{lp, rp, ew_loopback(la) && ew_loopback(ra), st, ino})
		}
	}
	listen := make([dynamic]u16, context.temp_allocator)
	for r in rows {
		if r.st != 0x0A {continue}
		for n in inodes {
			if n == r.inode {append(&listen, r.lport); break}
		}
	}
	if len(listen) == 0 {return false}
	for r in rows {
		if r.st != 0x01 || !r.loop {continue}
		for p in listen {
			if r.lport == p || r.rport == p {return true}
		}
	}
	return false
}

@(private = "file")
ew_split_addr :: proc(s: string) -> (addr: string, port: u16, ok: bool) {
	i := strings.index_byte(s, ':')
	if i < 0 {return}
	p, pok := strconv.parse_uint(s[i + 1:], 16)
	if !pok || p > 0xFFFF {return}
	return s[:i], u16(p), true
}

// Hex as printed by the kernel (host-order words, little-endian here).
@(private = "file")
ew_loopback :: proc(a: string) -> bool {
	return(
		a == "0100007F" ||
		a == "00000000000000000000000001000000" ||
		a == "0000000000000000FFFF00000100007F" \
	)
}
