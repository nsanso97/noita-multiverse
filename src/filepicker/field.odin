package filepicker

import "core:unicode/utf8"

// The path input's text, edited in place. Byte offsets on UTF-8 boundaries.
Field :: struct {
	buf:   [1024]u8,
	len:   int,
	caret: int,
}

field_str :: proc(f: ^Field) -> string {return string(f.buf[:f.len])}

field_set :: proc(f: ^Field, s: string) {
	n := min(len(s), len(f.buf))
	for n > 0 && n < len(s) && (s[n] & 0xC0) == 0x80 {n -= 1} // don't cut a rune
	f.len = copy(f.buf[:], s[:n])
	f.caret = f.len
}

@(private)
fld_prev :: proc(f: ^Field, i: int) -> int {
	j := i - 1
	for j > 0 && (f.buf[j] & 0xC0) == 0x80 {j -= 1}
	return max(j, 0)
}

@(private)
fld_next :: proc(f: ^Field, i: int) -> int {
	j := i + 1
	for j < f.len && (f.buf[j] & 0xC0) == 0x80 {j += 1}
	return min(j, f.len)
}

// Applies typed text (control bytes dropped) and edit keys. true = the text changed.
field_edit :: proc(f: ^Field, text: string, keys: bit_set[Key]) -> (changed: bool) {
	f.caret = clamp(f.caret, 0, f.len)
	if len(text) > 0 && utf8.valid_string(text) {
		for r in text {
			if r < 0x20 || r == 0x7f {continue}
			b, w := utf8.encode_rune(r)
			if f.len + w > len(f.buf) {break}
			copy(f.buf[f.caret + w:f.len + w], f.buf[f.caret:f.len])
			copy(f.buf[f.caret:], b[:w])
			f.len += w
			f.caret += w
			changed = true
		}
	}
	if .Backspace in keys && f.caret > 0 {
		p := fld_prev(f, f.caret)
		copy(f.buf[p:], f.buf[f.caret:f.len])
		f.len -= f.caret - p
		f.caret = p
		changed = true
	}
	if .Delete in keys && f.caret < f.len {
		n := fld_next(f, f.caret)
		copy(f.buf[f.caret:], f.buf[n:f.len])
		f.len -= n - f.caret
		changed = true
	}
	if .Left in keys {f.caret = fld_prev(f, f.caret)}
	if .Right in keys {f.caret = fld_next(f, f.caret)}
	if .Home in keys {f.caret = 0}
	if .End in keys {f.caret = f.len}
	return
}
