package filepicker

import "core:strings"
import "core:unicode/utf8"

// Path strings. Folders are kept clean: no trailing separator except on a root ("/", "C:\").
// "" is the drive list (Windows: the parent of "C:\").

WINDOWS :: ODIN_OS == .Windows
SEP :: "\\" when WINDOWS else "/"

is_sep :: proc(c: u8) -> bool {
	when WINDOWS {return c == '/' || c == '\\'} else {return c == '/'}
}

is_root :: proc(p: string) -> bool {
	when WINDOWS {return len(p) == 3 && p[1] == ':' && is_sep(p[2])} else {return p == "/"}
}

is_abs :: proc(p: string) -> bool {
	when WINDOWS {
		return len(p) >= 2 && (p[1] == ':' || (is_sep(p[0]) && is_sep(p[1])))
	} else {
		return len(p) > 0 && p[0] == '/'
	}
}

// Trailing separators dropped (a root keeps its one); Windows "C:" becomes "C:\".
clean :: proc(p: string, allocator := context.temp_allocator) -> string {
	when WINDOWS {
		if len(p) == 2 && p[1] == ':' {return strings.concatenate({p, SEP}, allocator)}
	}
	n := len(p)
	for n > 1 && is_sep(p[n - 1]) && !is_root(p[:n]) {n -= 1}
	return strings.clone(p[:n], allocator)
}

join :: proc(dir, name: string, allocator := context.temp_allocator) -> string {
	if dir == "" {return strings.clone(name, allocator)}
	if is_sep(dir[len(dir) - 1]) {return strings.concatenate({dir, name}, allocator)}
	return strings.concatenate({dir, SEP, name}, allocator)
}

// Folder part (up to and including the last separator) and the name after it.
split_last :: proc(p: string) -> (dir, name: string) {
	for i := len(p) - 1; i >= 0; i -= 1 {
		if is_sep(p[i]) {return p[:i + 1], p[i + 1:]}
	}
	return "", p
}

// Parent of a clean folder; a root's parent is itself ("/") or the drive list ("").
parent :: proc(dir: string, allocator := context.temp_allocator) -> string {
	if dir == "" {return ""}
	if is_root(dir) {
		when WINDOWS {return ""} else {return strings.clone(dir, allocator)}
	}
	d, _ := split_last(dir)
	if d == "" {return ""}
	return clean(d, allocator)
}

lower :: proc(s: string) -> string {return strings.to_lower(s, context.temp_allocator)}

has_prefix_fold :: proc(s, prefix: string) -> bool {
	return len(prefix) <= len(s) && strings.equal_fold(s[:len(prefix)], prefix)
}

// `*` and `?` glob, case-insensitive.
glob :: proc(pat, name: string) -> bool {
	p, n := lower(pat), lower(name)
	pi, ni := 0, 0
	star, mark := -1, 0
	for ni < len(n) {
		if pi < len(p) && (p[pi] == '?' || p[pi] == n[ni]) {
			if p[pi] == '?' {
				_, w := utf8.decode_rune_in_string(n[ni:])
				ni += w
			} else {
				ni += 1
			}
			pi += 1
		} else if pi < len(p) && p[pi] == '*' {
			star, mark = pi, ni
			pi += 1
		} else if star >= 0 {
			pi = star + 1
			mark += 1
			ni = mark
		} else {
			return false
		}
	}
	for pi < len(p) && p[pi] == '*' {pi += 1}
	return pi == len(p)
}
