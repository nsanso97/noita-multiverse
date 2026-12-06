package filepicker

import "base:runtime"
import "core:os"
import "core:strings"
import "core:time"

Kind :: enum u8 {
	None,
	File,
	Dir,
}

Entry :: struct {
	name:  string,
	kind:  Kind, // .File or .Dir (links followed)
	size:  i64,
	mtime: time.Time,
}

// The file system the picker browses: `os_fs` for the real one, a fake in tests.
Fs :: struct {
	data:  rawptr,
	// Entries of `dir`, names allocated with `allocator`. false = can't be read.
	list:  proc(data: rawptr, dir: string, out: ^[dynamic]Entry, allocator: runtime.Allocator) -> bool,
	kind:  proc(data: rawptr, path: string) -> Kind,
	// Top-level folders: "/", or the drives "C:\" ... (the list above them on Windows).
	roots: proc(data: rawptr, out: ^[dynamic]string, allocator: runtime.Allocator),
	home:  proc(data: rawptr, allocator: runtime.Allocator) -> string,
}

OS_FS :: Fs {
	list  = os_list,
	kind  = os_kind,
	roots = os_roots,
	home  = os_home,
}

@(private)
os_list :: proc(_: rawptr, dir: string, out: ^[dynamic]Entry, allocator: runtime.Allocator) -> bool {
	fis, e := os.read_all_directory_by_path(dir, context.temp_allocator)
	if e != nil {return false}
	for fi in fis {
		en := Entry {
			name  = strings.clone(fi.name, allocator),
			kind  = fi.type == .Directory ? .Dir : .File,
			size  = fi.size,
			mtime = fi.modification_time,
		}
		if fi.type == .Symlink {
			st, se := os.stat(fi.fullpath, context.temp_allocator)
			if se != nil {continue} // dangling
			en.kind = st.type == .Directory ? .Dir : .File
			en.size, en.mtime = st.size, st.modification_time
		}
		append(out, en)
	}
	return true
}

@(private)
os_kind :: proc(_: rawptr, path: string) -> Kind {
	if path == "" {return .None}
	fi, e := os.stat(path, context.temp_allocator)
	if e != nil {return .None}
	return fi.type == .Directory ? .Dir : .File
}

@(private)
os_home :: proc(_: rawptr, allocator: runtime.Allocator) -> string {
	h, _ := os.user_home_dir(allocator)
	return h
}

@(private)
os_roots :: proc(_: rawptr, out: ^[dynamic]string, allocator: runtime.Allocator) {
	when ODIN_OS == .Windows {
		mask := GetLogicalDrives()
		for i in 0 ..< u32(26) {
			if mask & (1 << i) == 0 {continue}
			b := [3]u8{'A' + u8(i), ':', '\\'}
			append(out, strings.clone(string(b[:]), allocator))
		}
	} else {
		append(out, strings.clone("/", allocator))
	}
}

when ODIN_OS == .Windows {
	foreign import kernel32 "system:Kernel32.lib"
	@(default_calling_convention = "system")
	foreign kernel32 {
		GetLogicalDrives :: proc() -> u32 ---
	}
}
