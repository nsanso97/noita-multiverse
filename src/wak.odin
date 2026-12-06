package main

import "core:os"

// Noita's data.wak: 4 u32 header (0, file_count, data_start, 0), then per file
// u32 offset, u32 size, u32 name_len, name. Data is stored uncompressed.
Wak_Entry :: struct {
	offset, size: u32,
}

Wak :: struct {
	file:    ^os.File,
	entries: map[string]Wak_Entry, // keys point into the index buffer
}

// Index memory (and map) comes from `allocator`; reads are thread-safe (positional).
wak_open :: proc(path: string, allocator := context.allocator) -> (w: Wak, ok: bool) {
	f, err := os.open(path)
	if err != nil {return}
	defer if !ok {os.close(f)}
	hdr: [16]u8
	if n, e := os.read_at(f, hdr[:], 0); e != nil || n != 16 {return}
	count, start := int(u32le(hdr[4:])), int(u32le(hdr[8:]))
	if start < 16 || start > 1 << 28 || count > 1 << 22 {return}
	idx := make([]u8, start, allocator)
	if n, e := os.read_at(f, idx, 0); e != nil || n != start {return}
	w.file = f
	w.entries = make(map[string]Wak_Entry, count, allocator)
	p := 16
	for _ in 0 ..< count {
		if p + 12 > start {return}
		off, size, nl := u32le(idx[p:]), u32le(idx[p + 4:]), int(u32le(idx[p + 8:]))
		p += 12
		if nl < 0 || p + nl > start {return}
		w.entries[string(idx[p:p + nl])] = {off, size}
		p += nl
	}
	return w, true
}

wak_close :: proc(w: ^Wak) {
	if w.file != nil {os.close(w.file)}
	w.file = nil
}

wak_has :: proc(w: ^Wak, name: string) -> bool {return name in w.entries}

wak_read :: proc(w: ^Wak, name: string, allocator := context.allocator) -> (data: []u8, ok: bool) {
	en, found := w.entries[name]
	if !found || w.file == nil {return}
	buf := make([]u8, en.size, allocator)
	n, e := os.read_at(w.file, buf, i64(en.offset))
	if e != nil || n != int(en.size) {return}
	return buf, true
}

u32le :: proc(b: []u8) -> u32 {
	return u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16 | u32(b[3]) << 24
}
