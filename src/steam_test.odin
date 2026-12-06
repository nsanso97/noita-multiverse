package main

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
vdf_nesting_escapes_comments_case :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	src := `// head
"UserLocalConfigStore"
{
	"Software" { "Valve" { "steam" { "Apps" { "881100" {
		"LaunchOptions"	"A=\"x y\" \\p\tq\n %command%" // trailing
	} } } } }
	"empty" ""
}
`
	v, ok := vdf_parse(src)
	testing.expect(t, ok)
	got, gok := vdf_get(&v, "UserLocalConfigStore/Software/Valve/Steam/apps/881100/LaunchOptions")
	testing.expect(t, gok)
	testing.expect_value(t, got, "A=\"x y\" \\p\tq\n %command%")
	e, eok := vdf_get(&v, "userlocalconfigstore/EMPTY")
	testing.expect(t, eok)
	testing.expect_value(t, e, "")
	_, miss := vdf_get(&v, "UserLocalConfigStore/Software/Nope")
	testing.expect(t, !miss)
	_, blk := vdf_get(&v, "UserLocalConfigStore/Software")
	testing.expect(t, !blk)
}

@(test)
vdf_rejects_malformed :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	for s in ([]string{`"a" {`, `"a" { "b" }`, `}`, `"a" "b`}) {
		_, ok := vdf_parse(s)
		testing.expectf(t, !ok, "%q", s)
	}
	_, ok := vdf_parse("")
	testing.expect(t, ok)
}

@(test)
steam_split_options_cases :: proc(t: ^testing.T) {
	p, s := steam_split_options("")
	testing.expect(t, p == "" && s == "")
	p, s = steam_split_options("-windowed -x")
	testing.expect(t, p == "" && s == "-windowed -x")
	p, s = steam_split_options("gamescope -W 3840 -- %command%")
	testing.expect(t, p == "gamescope -W 3840 --" && s == "")
	p, s = steam_split_options("FOO=1 BAR=\"a b\" %command% -nosound")
	testing.expect(t, p == "FOO=1 BAR=\"a b\"" && s == "-nosound")
	p, s = steam_split_options("%command%")
	testing.expect(t, p == "" && s == "")
}

@(test)
steam_quote_escapes :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	testing.expect_value(t, steam_quote(`/a b/c"d\e`), `"/a b/c\"d\\e"`)
}

Steam_Fx :: struct {
	root:  string,
	lib2:  string,
	noita: string,
}

// Made-up tree: user 1000 (id64 = base + 1000), Proton with spaces in a second library.
steam_fx :: proc(tag: string, opts: string, runtime: bool) -> Steam_Fx {
	tmp, _ := os.temp_directory(context.allocator)
	base := join(tmp, fmt.aprintf("nmv-steam-%s-%d", tag, os.get_pid()))
	os.remove_all(base)
	root := join(base, "My Steam")
	lib2 := join(base, "lib2")
	put(join(root, "config", "loginusers.vdf"), fmt.aprintf(
		"\"users\"\n{{\n\"%d\" {{ \"AccountName\" \"x\" \"MostRecent\" \"0\" }}\n\"%d\" {{ \"MostRecent\" \"1\" }}\n}}\n",
		u64(STEAMID64_BASE + 5), u64(STEAMID64_BASE + 1000)))
	put(join(root, "userdata", "1000", "config", "localconfig.vdf"), fmt.aprintf(
		"\"UserLocalConfigStore\" {{ \"Software\" {{ \"valve\" {{ \"Steam\" {{ \"apps\" {{ \"881100\" {{ \"LaunchOptions\" \"%s\" }} }} }} }} }} }}",
		opts))
	proton := join(lib2, "steamapps", "common", "Proton - Test")
	put(join(proton, "proton"), "#!/bin/sh")
	put(join(root, "steamapps", "compatdata", "881100", "config_info"),
		fmt.aprintf("1234\n%s/files/share/fonts/\n/other\n", proton))
	if runtime {
		put(join(proton, "toolmanifest.vdf"), "\"manifest\" { \"version\" \"2\" \"require_tool_appid\" \"1628350\" }")
		put(join(lib2, "steamapps", "appmanifest_1628350.acf"), "\"AppState\" { \"appid\" \"1628350\" \"installdir\" \"SteamLinuxRuntime_Test\" }")
	} else {
		put(join(proton, "toolmanifest.vdf"), "\"manifest\" { \"version\" \"2\" }")
	}
	return {root, lib2, join(base, "game", "Noita")}
}

steam_fx_drop :: proc(f: Steam_Fx) {
	os.remove_all(dir_of(f.root))
}

when ODIN_OS != .Windows {
	@(test)
	steam_command_with_runtime_and_prefix :: proc(t: ^testing.T) {
		context.allocator = context.temp_allocator
		f := steam_fx("rt", "FOO=1 gamescope -W 100 -- %command% -x", true)
		defer steam_fx_drop(f)
		cmd, err := steam_noita_command_in(f.root, f.noita, {f.root, f.lib2})
		testing.expect_value(t, err, nil)
		want := fmt.aprintf(
			`env STEAM_COMPAT_CLIENT_INSTALL_PATH="%s" STEAM_COMPAT_DATA_PATH="%s/steamapps/compatdata/881100" FOO=1 gamescope -W 100 -- "%s/steamapps/common/SteamLinuxRuntime_Test/_v2-entry-point" --verb=waitforexitandrun -- "%s/steamapps/common/Proton - Test/proton" waitforexitandrun "%s/noita.exe" -x`,
			f.root, f.root, f.lib2, f.lib2, f.noita)
		testing.expect_value(t, cmd, want)
	}

	@(test)
	steam_command_without_runtime_or_options :: proc(t: ^testing.T) {
		context.allocator = context.temp_allocator
		f := steam_fx("nort", "", false)
		defer steam_fx_drop(f)
		cmd, err := steam_noita_command_in(f.root, f.noita, {f.root, f.lib2})
		testing.expect_value(t, err, nil)
		want := fmt.aprintf(
			`env STEAM_COMPAT_CLIENT_INSTALL_PATH="%s" STEAM_COMPAT_DATA_PATH="%s/steamapps/compatdata/881100" "%s/steamapps/common/Proton - Test/proton" waitforexitandrun "%s/noita.exe"`,
			f.root, f.root, f.lib2, f.noita)
		testing.expect_value(t, cmd, want)
	}

	@(test)
	steam_command_options_without_placeholder :: proc(t: ^testing.T) {
		context.allocator = context.temp_allocator
		f := steam_fx("app", "-windowed", false)
		defer steam_fx_drop(f)
		cmd, err := steam_noita_command_in(f.root, f.noita, {f.root})
		testing.expect_value(t, err, nil)
		testing.expect(t, len(cmd) > 10 && cmd[len(cmd) - len(`noita.exe" -windowed`):] == `noita.exe" -windowed`)
	}

	@(test)
	steam_command_errors :: proc(t: ^testing.T) {
		context.allocator = context.temp_allocator
		f := steam_fx("err", "", true)
		defer steam_fx_drop(f)
		// Runtime not in the given libraries.
		_, err := steam_noita_command_in(f.root, f.noita, {f.root})
		testing.expect(t, err != nil)
		msg, _ := err.?
		testing.expect(t, len(msg) > 0)
		// No config_info.
		os.remove(join(f.root, "steamapps", "compatdata", "881100", "config_info"))
		_, err = steam_noita_command_in(f.root, f.noita, {f.root, f.lib2})
		testing.expect_value(t, err, Err("Noita's Proton not recorded yet: run Noita once from Steam"))
		// No user.
		os.remove(join(f.root, "config", "loginusers.vdf"))
		os.remove_all(join(f.root, "userdata"))
		_, err = steam_noita_command_in(f.root, f.noita, {f.root, f.lib2})
		testing.expect(t, err != nil)
	}
}

@(test)
steam_user_fallback_to_single_folder :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	f := steam_fx("usr", "", false)
	defer steam_fx_drop(f)
	id, err := steam_user_id(f.root)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, id, "1000")
	os.remove(join(f.root, "config", "loginusers.vdf"))
	id, err = steam_user_id(f.root)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, id, "1000")
	os.make_directory_all(join(f.root, "userdata", "2000"))
	_, err = steam_user_id(f.root)
	testing.expect(t, err != nil)
}

@(test)
library_folders_vdf :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	src := "\"libraryfolders\"\n{\n\t\"0\"\n\t{\n\t\t\"path\"\t\t\"/home/u/.local/share/Steam\"\n\t\t\"label\"\t\t\"\"\n\t\t\"apps\"\n\t\t{\n\t\t\t\"881100\"\t\t\"123\"\n\t\t}\n\t}\n\t\"1\"\n\t{\n\t\t\"path\"\t\t\"D:\\\\Games\\\\Steam Library\"\n\t\t\"apps\" { \"4\" \"5\" }\n\t}\n}\n"
	ps := vdf_paths(src)
	testing.expect_value(t, len(ps), 2)
	testing.expect_value(t, ps[0], "/home/u/.local/share/Steam")
	testing.expect_value(t, ps[1], "D:\\Games\\Steam Library")
	testing.expect_value(t, len(vdf_paths("\"a\" {")), 0)
}

@(test)
steam_libraries_never_hold_temp_strings :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	tmp, _ := os.temp_directory(context.allocator)
	home := join(tmp, fmt.aprintf("nmv-test-libs-%d", os.get_pid()))
	os.remove_all(home)
	defer os.remove_all(home)
	steam := join(home, ".local", "share", "Steam")
	os.make_directory_all(join(steam, "steamapps"))
	gone := join(home, "unplugged", "SteamLibrary") // does not exist
	put(join(steam, "steamapps", "libraryfolders.vdf"), fmt.aprintf(
		"\"libraryfolders\" {{ \"0\" {{ \"path\" \"%s\" }} \"1\" {{ \"path\" \"%s\" }} \"2\" {{ \"path\" \"%s\" }} }}", steam, gone, gone))
	// the list lives in its own allocator while the vdf strings come from the temp one
	own := runtime.heap_allocator()
	libs := steam_libraries(own, {steam})
	defer {
		for l in libs {delete(l, own)}
		delete(libs)
	}
	free_all(context.temp_allocator)
	testing.expect_value(t, len(libs), 2) // root and the missing one, once
	found := false
	for l in libs {
		testing.expect(t, len(l) > 0)
		if strings.has_suffix(l, "unplugged/SteamLibrary") {found = true}
	}
	testing.expect(t, found)
}

@(test)
compat_dir_follows_the_game_library :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	tmp, _ := os.temp_directory(context.allocator)
	base := join(tmp, fmt.aprintf("nmv-test-compat-%d", os.get_pid()))
	os.remove_all(base)
	defer os.remove_all(base)
	root, lib2, lib3 := join(base, "Steam"), join(base, "lib2"), join(base, "lib3")
	for l in ([]string{root, lib2, lib3}) {os.make_directory_all(join(l, "steamapps"))}
	libs := []string{root, lib2, lib3}
	// no compatdata anywhere: the root's path
	testing.expect_value(t, steam_compat_dir(root, libs), join(root, "steamapps", "compatdata", NOITA_APP_ID))
	// a stray one in the root, the real one beside the game in lib2
	os.make_directory_all(join(root, "steamapps", "compatdata", NOITA_APP_ID))
	os.make_directory_all(join(lib2, "steamapps", "compatdata", NOITA_APP_ID))
	os.make_directory_all(join(lib2, "steamapps", "common", "Noita"))
	testing.expect_value(t, steam_compat_dir(root, libs), join(lib2, "steamapps", "compatdata", NOITA_APP_ID))
	// no library holds the game: the first that has compatdata
	os.remove_all(join(lib2, "steamapps", "common"))
	testing.expect_value(t, steam_compat_dir(root, libs), join(root, "steamapps", "compatdata", NOITA_APP_ID))
	os.remove_all(join(root, "steamapps", "compatdata"))
	testing.expect_value(t, steam_compat_dir(root, libs), join(lib2, "steamapps", "compatdata", NOITA_APP_ID))
}

when ODIN_OS != .Windows {
	@(test)
	steam_command_uses_compatdata_of_the_game_library :: proc(t: ^testing.T) {
		context.allocator = context.temp_allocator
		f := steam_fx("compat", "", false)
		defer steam_fx_drop(f)
		// move compatdata (with config_info) and the game to lib2
		compat2 := join(f.lib2, "steamapps", "compatdata", NOITA_APP_ID)
		os.make_directory_all(dir_of(compat2))
		testing.expect_value(t, os.rename(join(f.root, "steamapps", "compatdata", NOITA_APP_ID), compat2), nil)
		os.make_directory_all(join(f.lib2, "steamapps", "common", "Noita"))
		cmd, err := steam_noita_command_in(f.root, f.noita, {f.root, f.lib2})
		testing.expect_value(t, err, nil)
		testing.expect(t, strings.contains(cmd, fmt.aprintf(`STEAM_COMPAT_DATA_PATH="%s"`, compat2)))
		testing.expect(t, strings.contains(cmd, fmt.aprintf(`STEAM_COMPAT_CLIENT_INSTALL_PATH="%s"`, f.root)))
	}
}

@(test)
windows_launch_options_are_requoted :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	exe := `C:\Games\Noita\noita.exe`
	cmd, err := steam_win_command(`"C:\Tools\wrap.exe" --x "a b" %command% -windowed "C:\p q\r.txt"`, exe)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, cmd, `"C:\\Tools\\wrap.exe" "--x" "a b" "C:\\Games\\Noita\\noita.exe" "-windowed" "C:\\p q\\r.txt"`)
	// what the proxy's shlex reads back is what Windows would have run
	got, ok := shlex_split(cmd)
	want := []string{`C:\Tools\wrap.exe`, "--x", "a b", exe, "-windowed", `C:\p q\r.txt`}
	testing.expect(t, ok && len(got) == len(want))
	for w, i in want {testing.expect_value(t, got[i], w)}
	// no %command%: options follow the game; no options: just the game
	cmd, err = steam_win_command("-a -b", exe)
	testing.expect_value(t, cmd, `"C:\\Games\\Noita\\noita.exe" "-a" "-b"`)
	cmd, _ = steam_win_command("", exe)
	testing.expect_value(t, cmd, `"C:\\Games\\Noita\\noita.exe"`)
	_, err = steam_win_command(`"open %command%`, exe)
	testing.expect(t, err != nil)
}
