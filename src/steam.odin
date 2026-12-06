package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

NOITA_APP_ID :: "881100"
STEAMID64_BASE :: 76561197960265728

// Steam text KeyValues. A block has `kids`; a leaf has `val`. The root is an unnamed block.
Vdf :: struct {
	key:   string,
	val:   string,
	block: bool,
	kids:  [dynamic]Vdf,
}

@(private = "file")
Vdf_Lex :: struct {
	s: string,
	i: int,
}

@(private = "file")
vdf_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

// Skips space, a UTF-8 BOM and `//` comments.
@(private = "file")
vdf_skip :: proc(l: ^Vdf_Lex) {
	if l.i == 0 && strings.has_prefix(l.s, "\xEF\xBB\xBF") {l.i = 3}
	for l.i < len(l.s) {
		c := l.s[l.i]
		if vdf_space(c) {
			l.i += 1
		} else if c == '/' && l.i + 1 < len(l.s) && l.s[l.i + 1] == '/' {
			for l.i < len(l.s) && l.s[l.i] != '\n' {l.i += 1}
		} else {
			return
		}
	}
}

// Next token: quoted string, bare word, or `{` / `}` (quoted = false).
@(private = "file")
vdf_token :: proc(l: ^Vdf_Lex) -> (tok: string, quoted, ok: bool) {
	vdf_skip(l)
	if l.i >= len(l.s) {return}
	c := l.s[l.i]
	if c == '{' || c == '}' {
		l.i += 1
		return l.s[l.i - 1:l.i], false, true
	}
	if c != '"' {
		st := l.i
		for l.i < len(l.s) {
			d := l.s[l.i]
			if vdf_space(d) || d == '{' || d == '}' || d == '"' {break}
			l.i += 1
		}
		return l.s[st:l.i], false, true
	}
	l.i += 1
	b: strings.Builder
	strings.builder_init(&b)
	for l.i < len(l.s) {
		d := l.s[l.i]
		l.i += 1
		if d == '"' {return strings.to_string(b), true, true}
		if d == '\\' && l.i < len(l.s) {
			e := l.s[l.i]
			l.i += 1
			switch e {
			case 'n':
				strings.write_byte(&b, '\n')
			case 't':
				strings.write_byte(&b, '\t')
			case '\\', '"':
				strings.write_byte(&b, e)
			case:
				strings.write_byte(&b, '\\')
				strings.write_byte(&b, e)
			}
		} else {
			strings.write_byte(&b, d)
		}
	}
	return // unterminated
}

@(private = "file")
vdf_block :: proc(l: ^Vdf_Lex, into: ^Vdf, depth: int) -> bool {
	if depth > 64 {return false}
	for {
		k, kq, ok := vdf_token(l)
		if !ok {return depth == 0}
		if !kq && k == "}" {return depth > 0}
		if !kq && k == "{" {return false}
		v, vq, ok2 := vdf_token(l)
		if !ok2 {return false}
		n := Vdf{key = k}
		if !vq && v == "{" {
			n.block = true
			if !vdf_block(l, &n, depth + 1) {return false}
		} else if !vq && v == "}" {
			return false
		} else {
			n.val = v
		}
		append(&into.kids, n)
	}
}

vdf_parse :: proc(s: string, allocator := context.allocator) -> (root: Vdf, ok: bool) {
	context.allocator = allocator
	root.block = true
	l := Vdf_Lex{s = s}
	ok = vdf_block(&l, &root, 0)
	return
}

// First child named `key`, case-insensitive.
vdf_child :: proc(n: ^Vdf, key: string) -> ^Vdf {
	for &c in n.kids {
		if strings.equal_fold(c.key, key) {return &c}
	}
	return nil
}

// Node at a `/`-separated path.
vdf_find :: proc(n: ^Vdf, path: string) -> ^Vdf {
	cur := n
	rest := path
	for part in strings.split_iterator(&rest, "/") {
		if cur == nil {return nil}
		cur = vdf_child(cur, part)
	}
	return cur
}

// String value at a path (leaf only).
vdf_get :: proc(n: ^Vdf, path: string) -> (val: string, ok: bool) {
	f := vdf_find(n, path)
	if f == nil || f.block {return}
	return f.val, true
}

// Fixed Steam root candidates (no registry or process lookups), in priority order.
// `libs` adds the usual stand-alone library folders (Windows `SteamLibrary`), which are not roots.
steam_roots :: proc(libs := false) -> []string {
	roots := make([dynamic]string, context.temp_allocator)
	when ODIN_OS == .Windows {
		for d in ([]string{"C", "D", "E", "F"}) {
			for s in ([]string{"Program Files (x86)\\Steam", "Program Files\\Steam", "Steam", "SteamLibrary"}) {
				if s == "SteamLibrary" && !libs {continue}
				append(&roots, strings.concatenate({d, ":\\", s}, context.temp_allocator))
			}
		}
	} else {
		home := home_dir()
		if home != "" {
			append(&roots, join(home, ".local", "share", "Steam"))
			append(&roots, join(home, ".steam", "steam"))
			append(&roots, join(home, ".steam", "root"))
			append(&roots, join(home, ".var", "app", "com.valvesoftware.Steam", ".local", "share", "Steam"))
		}
	}
	return roots[:]
}

// A Steam install, not just a library folder: steamapps plus config or userdata.
steam_root_valid :: proc(dir: string) -> bool {
	return os.exists(join(dir, "steamapps")) && (os.exists(join(dir, "config")) || os.exists(join(dir, "userdata")))
}

// First valid root of `cands`.
steam_pick_root :: proc(cands: []string) -> (root: string, ok: bool) {
	for r in cands {
		if steam_root_valid(r) {return r, true}
	}
	return
}

steam_find_root :: proc(allocator := context.allocator) -> (root: string, ok: bool) {
	r := steam_pick_root(steam_roots()) or_return
	return strings.clone(r, allocator), true
}

// Values of every `"path"` leaf in a libraryfolders.vdf (backslashes are escaped there).
vdf_paths :: proc(s: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	root, ok := vdf_parse(s, context.temp_allocator)
	if !ok {return out[:]}
	walk :: proc(n: ^Vdf, out: ^[dynamic]string) {
		for &c in n.kids {
			if c.block {walk(&c, out)} else if strings.equal_fold(c.key, "path") {append(out, c.val)}
		}
	}
	walk(&root, &out)
	return out[:]
}

@(private = "file")
steam_read_vdf :: proc(path: string) -> (v: Vdf, ok: bool) {
	data, e := os.read_entire_file(path, context.temp_allocator)
	if e != nil {return}
	return vdf_parse(string(data), context.temp_allocator)
}

// Account id (userdata folder name): the MostRecent login, else the only numeric folder.
steam_user_id :: proc(steam: string) -> (id: string, err: Err) {
	if lu, ok := steam_read_vdf(join(steam, "config", "loginusers.vdf")); ok {
		if users := vdf_child(&lu, "users"); users != nil {
			for &u in users.kids {
				mr, _ := vdf_get(&u, "MostRecent")
				if mr != "1" {continue}
				if n, pok := strconv.parse_u64(u.key, 10); pok && n >= STEAMID64_BASE {
					return fmt.aprintf("%d", n - STEAMID64_BASE), nil
				}
			}
		}
	}
	dir := join(steam, "userdata")
	ents, e := os.read_all_directory_by_path(dir, context.temp_allocator)
	if e != nil {return "", fmt.aprintf("Steam userdata folder not found: %s", dir)}
	found := ""
	count := 0
	for ent in ents {
		n, pok := strconv.parse_u64(ent.name, 10)
		if !pok || n == 0 || ent.type != .Directory {continue}
		found = ent.name
		count += 1
	}
	if count == 1 {return strings.clone(found), nil}
	if count == 0 {return "", "No Steam user found: log in to Steam once"}
	return "", "Several Steam users and none marked most recent: log in to Steam"
}

// Noita's launch options; "" if missing or empty.
steam_launch_options :: proc(steam, user_id: string) -> string {
	v, ok := steam_read_vdf(join(steam, "userdata", user_id, "config", "localconfig.vdf"))
	if !ok {return ""}
	o, _ := vdf_get(&v, "UserLocalConfigStore/Software/Valve/Steam/apps/" + NOITA_APP_ID + "/LaunchOptions")
	return strings.clone(strings.trim_space(o))
}

// Splits launch options around `%command%`; without it Steam appends them after the game.
steam_split_options :: proc(opts: string) -> (prefix, suffix: string) {
	o := strings.trim_space(opts)
	if i := strings.index(o, "%command%"); i >= 0 {
		return strings.trim_space(o[:i]), strings.trim_space(o[i + len("%command%"):])
	}
	return "", o
}

// Double-quoted for POSIX shlex: only `\` and `"` need escaping.
steam_quote :: proc(s: string) -> string {
	b: strings.Builder
	strings.builder_init(&b)
	strings.write_byte(&b, '"')
	for i in 0 ..< len(s) {
		if s[i] == '\\' || s[i] == '"' {strings.write_byte(&b, '\\')}
		strings.write_byte(&b, s[i])
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}

// Noita's compatdata/881100: Steam keeps it in the library that holds the game. Prefers the library
// with steamapps/common/Noita, then any with the folder, else the Steam root's.
steam_compat_dir :: proc(steam: string, libs: []string) -> string {
	first := ""
	for lib in libs {
		d := join(lib, "steamapps", "compatdata", NOITA_APP_ID)
		if !os.exists(d) {continue}
		if os.exists(join(lib, "steamapps", "common", "Noita")) {return d}
		if first == "" {first = d}
	}
	return first != "" ? first : join(steam, "steamapps", "compatdata", NOITA_APP_ID)
}

// Windows: Steam treats launch options as a Windows command line, the proxy shlex-splits ours.
// Split both sides with Windows rules and re-quote every argument for shlex.
steam_win_command :: proc(opts, exe: string) -> (cmd: string, err: Err) {
	prefix, suffix := steam_split_options(opts)
	pa, ok1 := winargs_split(prefix, context.temp_allocator)
	sa, ok2 := winargs_split(strings.concatenate({"x ", suffix}, context.temp_allocator), context.temp_allocator) // "x": stands for argv[0]
	if !ok1 || !ok2 {return "", "Steam launch options have an unterminated quote"}
	if len(sa) > 0 {ordered_remove(&sa, 0)}
	parts := make([dynamic]string, context.temp_allocator)
	for a in pa {append(&parts, steam_quote(a))}
	append(&parts, steam_quote(exe))
	for a in sa {append(&parts, steam_quote(a))}
	return strings.join(parts[:], " "), nil
}

// Proton dir from <compat>/config_info (line 2 is <proton>/files/share/fonts/).
steam_proton_dir :: proc(compat: string) -> (dir: string, err: Err) {
	p := join(compat, "config_info")
	missing :: "Noita's Proton not recorded yet: run Noita once from Steam"
	data, e := os.read_entire_file(p, context.temp_allocator)
	if e != nil {return "", missing}
	lines := strings.split_lines(string(data), context.temp_allocator)
	line := len(lines) > 1 ? strings.trim_right(lines[1], "/\\ \t\r") : ""
	if line == "" {return "", missing}
	d := line
	for _ in 0 ..< 3 {
		i := strings.last_index_byte(d, '/')
		if i <= 0 {return "", fmt.aprintf("Unexpected Proton path in %s", p)}
		d = d[:i]
	}
	if !os.exists(join(d, "proton")) {return "", fmt.aprintf("Proton not found (moved or uninstalled): %s", d)}
	return strings.clone(d), nil
}

// Steam Linux Runtime entry point Proton requires; "" if it needs none.
steam_runtime_entry :: proc(proton: string, libs: []string) -> (entry: string, err: Err) {
	tm, ok := steam_read_vdf(join(proton, "toolmanifest.vdf"))
	if !ok {return "", nil}
	appid, has := vdf_get(&tm, "manifest/require_tool_appid")
	if !has || appid == "" {return "", nil}
	for lib in libs {
		acf, aok := steam_read_vdf(join(lib, "steamapps", fmt.tprintf("appmanifest_%s.acf", appid)))
		if !aok {continue}
		dir, dok := vdf_get(&acf, "AppState/installdir")
		if !dok || dir == "" {continue}
		return join(lib, "steamapps", "common", dir, "_v2-entry-point"), nil
	}
	return "", fmt.aprintf("Steam Linux Runtime (app %s) not installed: install it in Steam", appid)
}

// The command Steam runs for Noita, for the proxy's --launch-cmd (shlex-split).
steam_noita_command :: proc(steam_root, noita_install: string) -> (cmd: string, err: Err) {
	libs := steam_libraries()
	defer delete(libs)
	return steam_noita_command_in(steam_root, noita_install, libs[:])
}

// As above with the library list given (Steam root included).
steam_noita_command_in :: proc(steam_root, noita_install: string, libs: []string) -> (cmd: string, err: Err) {
	user := steam_user_id(steam_root) or_return
	opts := steam_launch_options(steam_root, user)
	when ODIN_OS == .Windows {
		return steam_win_command(opts, join(noita_install, "noita.exe"))
	} else {
		prefix, suffix := steam_split_options(opts)
		compat := steam_compat_dir(steam_root, libs)
		proton := steam_proton_dir(compat) or_return
		entry := steam_runtime_entry(proton, libs) or_return
		b: strings.Builder
		strings.builder_init(&b)
		strings.write_string(&b, "env STEAM_COMPAT_CLIENT_INSTALL_PATH=")
		strings.write_string(&b, steam_quote(steam_root))
		strings.write_string(&b, " STEAM_COMPAT_DATA_PATH=")
		strings.write_string(&b, steam_quote(compat))
		if prefix != "" {
			strings.write_string(&b, " ")
			strings.write_string(&b, prefix)
		}
		if entry != "" {
			strings.write_string(&b, " ")
			strings.write_string(&b, steam_quote(entry))
			strings.write_string(&b, " --verb=waitforexitandrun --")
		}
		strings.write_string(&b, " ")
		strings.write_string(&b, steam_quote(join(proton, "proton")))
		strings.write_string(&b, " waitforexitandrun ")
		strings.write_string(&b, steam_quote(join(noita_install, "noita.exe")))
		if suffix != "" {
			strings.write_string(&b, " ")
			strings.write_string(&b, suffix)
		}
		return strings.to_string(b), nil
	}
}
