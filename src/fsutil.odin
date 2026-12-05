package main

import "core:fmt"
import "core:hash/xxhash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

// nil = ok, otherwise a message.
Err :: Maybe(string)

// Places `src` (file or dir) at `rel` inside a target dir.
Item :: struct {
	rel: string,
	src: string,
}

join :: proc(parts: ..string) -> string {
	p, _ := os.join_path(parts, context.allocator)
	return p
}

dir_of :: proc(p: string) -> string {
	d, _ := os.split_path(p)
	return d
}

base_name :: proc(p: string) -> string {
	_, f := os.split_path(p)
	return f
}

os_err :: proc(op, path: string, e: os.Error) -> Err {
	return fmt.aprintf("%s %s: %s", op, path, os.error_string(e))
}

mkdir_all :: proc(p: string) -> Err {
	if e := os.make_directory_all(p); e != nil && e != .Exist {return os_err("mkdir", p, e)}
	return nil
}

copy_all :: proc(src, dst: string) -> Err {
	fi, e := os.stat(src, context.allocator)
	if e != nil {return os_err("stat", src, e)}
	if fi.type == .Directory {
		mkdir_all(dst) or_return
		entries, e2 := os.read_all_directory_by_path(src, context.allocator)
		if e2 != nil {return os_err("read dir", src, e2)}
		for ent in entries {
			copy_all(ent.fullpath, join(dst, ent.name)) or_return
		}
		return nil
	}
	mkdir_all(dir_of(dst)) or_return
	if e := os.copy_file(dst, src); e != nil {return os_err("copy", src, e)}
	return nil
}

copy_items :: proc(items: []Item, dst: string) -> Err {
	mkdir_all(dst) or_return
	for it in items {
		copy_all(it.src, join(dst, it.rel)) or_return
	}
	return nil
}

// Direct children of `dir`, placed under `prefix`.
children :: proc(dir, prefix: string) -> [dynamic]Item {
	out: [dynamic]Item
	entries, e := os.read_all_directory_by_path(dir, context.allocator)
	if e != nil {return out}
	for ent in entries {
		rel := prefix == "" ? ent.name : join(prefix, ent.name)
		append(&out, Item{rel, ent.fullpath})
	}
	return out
}

File_Ref :: struct {
	key:   string, // rel path with '/'
	path:  string,
	size:  i64,
	mtime: time.Time,
}

walk :: proc(rel, src: string, out: ^[dynamic]File_Ref) -> Err {
	fi, e := os.stat(src, context.allocator)
	if e != nil {return os_err("stat", src, e)}
	if fi.type == .Directory {
		entries, e2 := os.read_all_directory_by_path(src, context.allocator)
		if e2 != nil {return os_err("read dir", src, e2)}
		for ent in entries {
			walk(join(rel, ent.name), ent.fullpath, out) or_return
		}
		return nil
	}
	key, _ := strings.replace_all(rel, "\\", "/")
	append(out, File_Ref{key, src, fi.size, fi.modification_time})
	return nil
}

files_of :: proc(items: []Item) -> (out: [dynamic]File_Ref, err: Err) {
	for it in items {
		walk(it.rel, it.src, &out) or_return
	}
	slice.sort_by(out[:], proc(a, b: File_Ref) -> bool {return a.key < b.key})
	return
}

// Content hash, independent of where the tree lives.
hash_items :: proc(items: []Item) -> (hash: string, err: Err) {
	files := files_of(items) or_return
	state: xxhash.XXH3_state
	xxhash.XXH3_init_state(&state)
	xxhash.XXH3_128_reset(&state)
	buf := make([]u8, 1 << 16)
	defer delete(buf)
	for f in files {
		xxhash.XXH3_128_update(&state, transmute([]u8)f.key)
		xxhash.XXH3_128_update(&state, {0})
		fh, e := os.open(f.path)
		if e != nil {return "", os_err("open", f.path, e)}
		for {
			n, re := os.read(fh, buf)
			if n > 0 {xxhash.XXH3_128_update(&state, buf[:n])}
			if re != nil || n == 0 {break}
		}
		os.close(fh)
	}
	return fmt.aprintf("%032x", xxhash.XXH3_128_digest(&state))[:16], nil
}

fingerprints_equal :: proc(a, b: []File_Ref) -> bool {
	if len(a) != len(b) {return false}
	for x, i in a {
		y := b[i]
		if x.key != y.key || x.size != y.size || x.mtime != y.mtime {return false}
	}
	return true
}

// Replace `target` with `new_dir` (a sibling) via renames.
swap_in :: proc(target, new_dir: string) -> Err {
	old := sibling(target, "mv-old")
	if os.exists(old) {os.remove_all(old)}
	had := os.exists(target)
	if had {
		if e := os.rename(target, old); e != nil {return os_err("rename", target, e)}
	}
	if e := os.rename(new_dir, target); e != nil {
		if had {os.rename(old, target)}
		return os_err("rename", new_dir, e)
	}
	if had {os.remove_all(old)}
	return nil
}

sibling :: proc(path, tag: string) -> string {
	return fmt.aprintf("%s.%s", strings.trim_right(path, "/\\"), tag)
}

fresh_dir :: proc(path: string) -> Err {
	if os.exists(path) {
		if e := os.remove_all(path); e != nil {return os_err("remove", path, e)}
	}
	return mkdir_all(path)
}
