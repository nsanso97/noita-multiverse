package main

import "core:os"
import "core:testing"

@(test)
shlex_cases :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	Case :: struct {
		in_:  string,
		want: []string,
		ok:   bool,
	}
	cases := []Case {
		{"", {}, true},
		{"   \t ", {}, true},
		{"a b  c", {"a", "b", "c"}, true},
		{"  a\tb\n", {"a", "b"}, true},
		{`env A=1 'x y' "p q"`, {"env", "A=1", "x y", "p q"}, true},
		{`a\ b`, {"a b"}, true},
		{`"a\"b" 'c\d'`, {`a"b`, `c\d`}, true},
		{`"a\nb" "\$HOME" "\\"`, {`a\nb`, "$HOME", `\`}, true},
		{`"" ''`, {"", ""}, true},
		{`a"b c"d'e f'g`, {"ab cde fg"}, true},
		{"a\\\nb", {"ab"}, true},
		{"\"a\\\nb\"", {"ab"}, true},
		{`--x="y z"`, {"--x=y z"}, true},
		{`"/p/Proton - Experimental/proton" run`, {"/p/Proton - Experimental/proton", "run"}, true},
		{`a 'b`, nil, false},
		{`a "b`, nil, false},
		{`a\`, nil, false},
		{`"a\`, nil, false},
	}
	for c in cases {
		got, ok := shlex_split(c.in_)
		testing.expectf(t, ok == c.ok, "%q: ok %v", c.in_, ok)
		if !c.ok {continue}
		testing.expectf(t, len(got) == len(c.want), "%q: %v", c.in_, got)
		if len(got) != len(c.want) {continue}
		for w, i in c.want {testing.expectf(t, got[i] == w, "%q arg %d: %q want %q", c.in_, i, got[i], w)}
	}
}

// Steam's own command, as steam_noita_command quotes it, splits back to its parts.
@(test)
shlex_roundtrips_steam_quote :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	for s in ([]string{`/a b/c`, `x"y\z`, `plain`, ``}) {
		got, ok := shlex_split(steam_quote(s))
		testing.expect(t, ok && len(got) == 1 && got[0] == s)
	}
}

@(test)
settings_roundtrip_and_fallbacks :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	tmp, _ := os.temp_directory(context.allocator)
	p := join(tmp, "nmv-test-settings.json")
	defer os.remove(p)
	s := Settings {
		proxy_exe    = "/p/noita_proxy",
		noita_launch = "custom",
		noita_cmd    = `gamescope -- "/x y/noita"`,
		ew_launch    = "steam",
		ew_cmd       = "unused",
	}
	testing.expect_value(t, save_json(p, s), nil)
	got: Settings
	testing.expect(t, load_json(p, &got))
	testing.expect_value(t, got.noita_cmd, s.noita_cmd)
	testing.expect_value(t, got.ew_cmd, "unused")
	testing.expect_value(t, noita_launch(got), Noita_Launch.Custom)
	testing.expect_value(t, ew_launch(got), EW_Launch.Steam)
	for k, m in EW_LAUNCH_KEYS {testing.expect_value(t, ew_launch(Settings{ew_launch = k}), m)}
	for k, m in NOITA_LAUNCH_KEYS {testing.expect_value(t, noita_launch(Settings{noita_launch = k}), m)}
	// Missing (an older file) and unknown values fall back.
	put(p, `{"proxy_exe": "/p"}`)
	old: Settings
	testing.expect(t, load_json(p, &old))
	testing.expect_value(t, noita_launch(old), Noita_Launch.Steam)
	testing.expect_value(t, ew_launch(old), EW_Launch.Default)
	testing.expect_value(t, old.proxy_exe, "/p")
	put(p, `{"noita_launch": "bogus", "ew_launch": "Custom ", "noita_cmd": "x"}`)
	bad: Settings
	testing.expect(t, load_json(p, &bad))
	testing.expect_value(t, noita_launch(bad), Noita_Launch.Steam)
	testing.expect_value(t, ew_launch(bad), EW_Launch.Default)
}

@(test)
default_ew_state_next_to_proxy_ron :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	tmp, _ := os.temp_directory(context.allocator)
	dir := join(tmp, "nmv-test-proxy")
	os.remove_all(dir)
	defer os.remove_all(dir)
	exe := join(dir, "noita_proxy")
	put(exe, "")
	testing.expect_value(t, default_ew_state(exe), default_ew_state())
	put(join(dir, "proxy.ron"), "()")
	testing.expect_value(t, default_ew_state(exe), join(dir, "save_state"))
	testing.expect_value(t, ew_state(Settings{proxy_exe = exe}), join(dir, "save_state"))
	testing.expect_value(t, ew_state(Settings{proxy_exe = exe, ew_save_state = "/o"}), "/o")
	testing.expect_value(t, default_ew_state(""), default_ew_state())
}

@(test)
winargs_cases :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	Case :: struct {
		in_:  string,
		want: []string,
		ok:   bool,
	}
	cases := []Case {
		{"", {}, true},
		{`C:\Games\noita.exe -x  "a b"`, {`C:\Games\noita.exe`, "-x", "a b"}, true},
		{`"C:\Program Files\n.exe" y`, {`C:\Program Files\n.exe`, "y"}, true},
		{`a\\b a\"b "a\\" c`, {`a\\b`, `a"b`, `a\`, "c"}, true},
		{`x "a\\\"b"`, {"x", `a\"b`}, true},
		{`"" x`, {"", "x"}, true},
		{`"abc`, nil, false},
	}
	for c in cases {
		got, ok := winargs_split(c.in_)
		testing.expectf(t, ok == c.ok, "%q: ok %v", c.in_, ok)
		if !c.ok {continue}
		testing.expectf(t, len(got) == len(c.want), "%q: %v", c.in_, got)
		if len(got) != len(c.want) {continue}
		for w, i in c.want {testing.expectf(t, got[i] == w, "%q arg %d: %q want %q", c.in_, i, got[i], w)}
	}
}

@(test)
steam_root_needs_install_markers :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	tmp, _ := os.temp_directory(context.allocator)
	base := join(tmp, "nmv-test-roots")
	os.remove_all(base)
	defer os.remove_all(base)
	lib, root := join(base, "SteamLibrary"), join(base, "Steam")
	os.make_directory_all(join(lib, "steamapps"))
	os.make_directory_all(join(root, "steamapps"))
	got, ok := steam_pick_root({lib, root})
	testing.expect(t, !ok) // neither has config/ or userdata/
	os.make_directory_all(join(root, "config"))
	got, ok = steam_pick_root({join(base, "none"), lib, root})
	testing.expect(t, ok)
	testing.expect_value(t, got, root)
}

@(test)
default_ew_state_resolves_symlinked_proxy :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	when ODIN_OS == .Linux {
		tmp, _ := os.temp_directory(context.allocator)
		base := join(tmp, "nmv-test-link")
		os.remove_all(base)
		defer os.remove_all(base)
		put(join(base, "real", "noita_proxy"), "")
		put(join(base, "real", "proxy.ron"), "()")
		os.make_directory_all(join(base, "bin"))
		testing.expect_value(t, os.symlink(join(base, "real", "noita_proxy"), join(base, "bin", "noita_proxy")), nil)
		real, _ := os.get_absolute_path(join(base, "real"), context.allocator)
		testing.expect_value(t, default_ew_state(join(base, "bin", "noita_proxy")), join(real, "save_state"))
	}
}

// Cases of the Rust shlex 1.3.0 crate's own test_split (the proxy's parser), then its edge rules.
@(test)
shlex_matches_rust_crate :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	Case :: struct {
		in_:  string,
		want: []string,
		ok:   bool,
	}
	cases := []Case {
		{"foo$baz", {"foo$baz"}, true},
		{"foo baz", {"foo", "baz"}, true},
		{"foo\"bar\"baz", {"foobarbaz"}, true},
		{"foo \"bar\"baz", {"foo", "barbaz"}, true},
		{"   foo \nbar", {"foo", "bar"}, true},
		{"foo\\\nbar", {"foobar"}, true},
		{"\"foo\\\nbar\"", {"foobar"}, true},
		{"'baz\\$b'", {"baz\\$b"}, true},
		{"'baz\\\''", nil, false},
		{"\\", nil, false},
		{"\"\\", nil, false},
		{"'\\", nil, false},
		{"\"", nil, false},
		{"'", nil, false},
		{"foo #bar\nbaz", {"foo", "baz"}, true},
		{"foo #bar", {"foo"}, true},
		{"foo#bar", {"foo#bar"}, true},
		{"foo\"#bar", nil, false},
		{"'\\n'", {"\\n"}, true},
		{"'\\\\n'", {"\\\\n"}, true},
		// beyond the crate's list: \r is not a separator, a comment can open the string,
		// backslash-newline alone is an (empty) word, `#` inside quotes is text
		{"a\rb", {"a\rb"}, true},
		{"a \r b", {"a", "\r", "b"}, true},
		{"#c\nx", {"x"}, true},
		{"#only", {}, true},
		{"a \\\n b", {"a", "", "b"}, true},
		{"\"#a\" '#b'", {"#a", "#b"}, true},
	}
	for c in cases {
		got, ok := shlex_split(c.in_)
		testing.expectf(t, ok == c.ok, "%q: ok %v", c.in_, ok)
		if !c.ok {continue}
		testing.expectf(t, len(got) == len(c.want), "%q: %v", c.in_, got)
		if len(got) != len(c.want) {continue}
		for w, i in c.want {testing.expectf(t, got[i] == w, "%q arg %d: %q want %q", c.in_, i, got[i], w)}
	}
	// steam_quote output (only \ and " escaped) always round-trips, also with # and newlines
	for s in ([]string{"#x", "a\nb", "a\rb", `\`, `"`, "$x `y`", "é"}) {
		got, ok := shlex_split(steam_quote(s))
		testing.expectf(t, ok && len(got) == 1 && got[0] == s, "%q -> %v", s, got)
	}
}

@(test)
winargs_matches_command_line_to_argv :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	Case :: struct {
		in_:  string,
		want: []string,
		ok:   bool,
	}
	cases := []Case {
		// argv[0]: quotes end at the next quote, backslashes are literal
		{`"C:\dir\" a`, {`C:\dir\`, "a"}, true},
		{`"a\"b" c`, nil, false}, // argv[0] is a\, then b" c leaves an open quote
		{`C:\Tools\wrap.exe a\"b`, {`C:\Tools\wrap.exe`, `a"b`}, true},
		{`prog"x y z`, {`prog"x`, "y", "z"}, true}, // unquoted argv[0] ends at the blank
		// newlines do not separate, tabs do
		{"p a\nb\rc\td", {"p", "a\nb\rc", "d"}, true},
		{"p \"a\nb\"", {"p", "a\nb"}, true},
		// "" inside quotes is a literal quote
		{`p "a ""b"" c"`, {"p", `a "b" c`}, true},
		{`p "a""b"`, {"p", `a"b`}, true},
		{`p ""`, {"p", ""}, true},
		{`p """"`, {"p", `"`}, true},
		// backslash runs before quotes
		{`p a\\"b c"`, {"p", `a\b c`}, true},
		{`p a\\\"b`, {"p", `a\"b`}, true},
		{`p "a\\"`, {"p", `a\`}, true},
		{`p a\\b`, {"p", `a\\b`}, true},
		{`  p  q  `, {"p", "q"}, true},
		{`p "open`, nil, false},
		{`"open`, nil, false},
		{"", {}, true},
	}
	for c in cases {
		got, ok := winargs_split(c.in_)
		testing.expectf(t, ok == c.ok, "%q: ok %v", c.in_, ok)
		if !c.ok {continue}
		testing.expectf(t, len(got) == len(c.want), "%q: %v", c.in_, got)
		if len(got) != len(c.want) {continue}
		for w, i in c.want {testing.expectf(t, got[i] == w, "%q arg %d: %q want %q", c.in_, i, got[i], w)}
	}
}
