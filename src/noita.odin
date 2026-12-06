package main

import "core:fmt"
import "core:os"
import "core:strings"

// Noita's own crash-recovery save, rewritten every 3 min during a run. The marker is
// removed on a clean Save & Quit; while it exists, Noita offers "Restore" on start.
AUTOSAVE_MARKER :: ".autosave"
AUTOSAVE_PLAYER :: ".autosave_player"
AUTOSAVE_WORLD_STATE :: ".autosave_world_state"

// Which set pieces (holy mountains, altars...) were placed. Crash restores leave it out of
// sync with the chunks; without it Noita places them all again (used mountains restocked).
PIXEL_SCENES :: [2]string{"world_pixel_scenes.bin", ".autosave_world_pixel_scenes"}

reset_set_pieces :: proc(save00: string) -> Err {
	for f in PIXEL_SCENES {
		p := join(save00, "world", f)
		if os.exists(p) {
			if e := os.remove(p); e != nil {return fmt.aprintf("delete %s: %v", p, e)}
		}
	}
	return nil
}

// save00-like dir of a stored save's data.
run_root :: proc(data: string, kind: Kind) -> string {return kind == .Ew ? join(data, "run") : data}

mid_run :: proc(save00: string) -> bool {return os.exists(join(save00, "world", AUTOSAVE_MARKER))}

// Files Noita resumes from. World chunks stream to disk constantly and Noita tolerates
// them being newer, so copies taken during play only require these to hold still.
is_resume_file :: proc(kind: Kind, key: string) -> bool {
	k := key
	switch kind {
	case .Unlocks:
		return true
	case .Ew:
		if strings.has_prefix(k, "save_state/") {return true}
		k = strings.trim_prefix(k, "run/")
	case .Run:
	}
	return k == "player.xml" || k == "world_state.xml" || strings.has_prefix(k, "world/.autosave")
}

// Run start stamp ("20261205-214455") from world_state's session_stat_file. Mid-run the
// binary autosave is newer than world_state.xml, so it wins.
run_id :: proc(save00: string) -> string {
	if mid_run(save00) {
		if d, e := os.read_entire_file(join(save00, "world", AUTOSAVE_WORLD_STATE), context.allocator); e == nil {
			if raw, ok := unflz(d); ok {
				if id := session_id(string(raw)); id != "" {return id}
			}
		}
	}
	if d, e := os.read_entire_file(join(save00, "world_state.xml"), context.allocator); e == nil {
		if id := session_id(string(d)); id != "" {return id}
	}
	return "unknown"
}

session_id :: proc(s: string) -> string {
	i := strings.index(s, "sessions/")
	if i < 0 {return ""}
	r := s[i + len("sessions/"):]
	n := 0
	for n < len(r) && (r[n] == '-' || (r[n] >= '0' && r[n] <= '9')) {n += 1}
	return n == 15 ? r[:n] : ""
}

// "20261205-214455" -> "2026-12-05 21:44:55"
pretty_run_id :: proc(id: string) -> string {
	if len(id) != 15 {return id}
	return strings.concatenate({id[0:4], "-", id[4:6], "-", id[6:8], " ", id[9:11], ":", id[11:13], ":", id[13:15]})
}

// Noita's compressed files: u32 packed size, u32 raw size (little endian), FastLZ stream.
unflz :: proc(data: []u8) -> (out: []u8, ok: bool) {
	u32le :: proc(b: []u8) -> int {return int(b[0]) | int(b[1]) << 8 | int(b[2]) << 16 | int(b[3]) << 24}
	if len(data) < 9 {return}
	csize, rsize := u32le(data[0:4]), u32le(data[4:8])
	if csize < 1 || 8 + csize > len(data) {return}
	src := data[8:8 + csize]
	level := int(src[0] >> 5) + 1
	if level > 2 {return}
	buf := make([dynamic]u8, 0, rsize)
	ip := 1
	ctrl := int(src[0] & 31)
	for {
		if ctrl >= 32 {
			length := (ctrl >> 5) - 1
			ofs := (ctrl & 31) << 8
			if length == 6 {
				for {
					if ip >= len(src) {return}
					c := int(src[ip])
					ip += 1
					length += c
					if level == 1 || c != 255 {break}
				}
			}
			if ip >= len(src) {return}
			code := int(src[ip])
			ip += 1
			ref := len(buf) - ofs - code
			if level == 2 && code == 255 && ofs == 31 << 8 {
				if ip + 1 >= len(src) {return}
				ofs = int(src[ip]) << 8 | int(src[ip + 1])
				ip += 2
				ref = len(buf) - ofs - 8191
			}
			ref -= 1
			if ref < 0 || len(buf) + length + 3 > rsize {return}
			for _ in 0 ..< length + 3 {
				append(&buf, buf[ref])
				ref += 1
			}
		} else {
			n := ctrl + 1
			if ip + n > len(src) || len(buf) + n > rsize {return}
			append(&buf, ..src[ip:ip + n])
			ip += n
		}
		if ip >= len(src) {break}
		ctrl = int(src[ip])
		ip += 1
	}
	return buf[:], len(buf) == rsize
}
