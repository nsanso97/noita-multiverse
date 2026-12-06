package main

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:testing"

fake_lookup :: proc(name, id: string, user: rawptr) -> Mod_Info {
	return {name = fmt.tprintf("%s#%s", name, id), installed = true}
}

@(test)
read_mods_order_and_filter :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	tmp, _ := os.temp_directory(context.allocator)
	root := join(tmp, fmt.aprintf("nmv-test-mods-%d", os.get_pid()))
	os.remove_all(root)
	defer os.remove_all(root)
	testing.expect_value(t, len(read_mods(root, fake_lookup, nil)), 0) // no file: no section
	put(join(root, "mod_config.xml"), `<Mods>
<Mod enabled="1" name="b" settings_fold_open="0" workshop_item_id="0" ></Mod>
<Mod enabled="0" name="off" settings_fold_open="0" workshop_item_id="0" ></Mod>
<Mod enabled="1" name="a" settings_fold_open="0" workshop_item_id="123" ></Mod>
</Mods>`)
	m := read_mods(root, fake_lookup, nil)
	testing.expect_value(t, len(m), 2)
	testing.expect_value(t, m[0].name, "b#0")
	testing.expect_value(t, m[1].name, "a#123")
	put(join(root, "mod_config.xml"), `<Mods><Mod enabled="0" name="x" workshop_item_id="0" /></Mods>`)
	testing.expect_value(t, len(read_mods(root, fake_lookup, nil)), 0)
}

@(test)
resolve_mod_folders :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	tmp, _ := os.temp_directory(context.allocator)
	root := join(tmp, fmt.aprintf("nmv-test-modres-%d", os.get_pid()))
	os.remove_all(root)
	defer os.remove_all(root)
	inst, lib := join(root, "Noita"), join(root, "lib")
	put(join(inst, "mods", "loc", "mod.xml"), "<Mod\n name=\"Local Mod\"\n description=\"Line one\nline two\" >\n</Mod>\n<!-- c -->")
	put(join(lib, "steamapps", "workshop", "content", "881100", "42", "mod.xml"), `<Mod name="Shop Mod" description="` + `xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" />`)
	put(join(inst, "mods", "bare", "mod.xml"), `<Mod />`)
	libs := []string{join(root, "nolib"), lib}
	m := resolve_mod("loc", "0", inst, libs, context.allocator)
	testing.expect(t, m.installed)
	testing.expect_value(t, m.name, "Local Mod")
	testing.expect_value(t, m.desc, "Line one")
	m = resolve_mod("whatever", "42", inst, libs, context.allocator)
	testing.expect(t, m.installed)
	testing.expect_value(t, m.name, "Shop Mod")
	testing.expect_value(t, len(m.desc), MOD_DESC_MAX + 3)
	m = resolve_mod("bare", "0", inst, libs, context.allocator)
	testing.expect(t, m.installed)
	testing.expect_value(t, m.name, "bare") // no name attribute: folder name
	m = resolve_mod("gone", "7", inst, libs, context.allocator)
	testing.expect(t, !m.installed)
	testing.expect_value(t, m.name, "gone")
	m = resolve_mod("loc", "7", inst, libs, context.allocator) // workshop missing, local folder used
	testing.expect(t, m.installed)
}

// The cache's map must not live in read_mods' scratch arena.
@(test)
mod_cache_outlives_read :: proc(t: ^testing.T) {
	arena := new_arena()
	defer drop_arena(arena)
	context.allocator = virtual.arena_allocator(arena)
	tmp, _ := os.temp_directory(context.allocator)
	root := join(tmp, fmt.aprintf("nmv-test-modcache-%d", os.get_pid()))
	os.remove_all(root)
	defer os.remove_all(root)
	heap = runtime.heap_allocator()
	mods_cache_clear()
	mods_libs_set = true // no Steam lookup in tests
	defer mods_cache_clear()
	env := Mod_Env{join(root, "Noita")}
	put(join(env.install, "mods", "a", "mod.xml"), `<Mod name="Alpha Mod" description="d" />`)
	cfg := `<Mods><Mod enabled="1" name="a" workshop_item_id="0" /></Mods>`
	put(join(root, "r1", "mod_config.xml"), cfg)
	put(join(root, "r2", "mod_config.xml"), cfg)
	m1 := read_mods(join(root, "r1"), mod_lookup, &env, heap)
	junk := make([]byte, 1 << 16, heap) // reuse freed memory if the map was in the arena
	for &b in junk {b = 'x'}
	m2 := read_mods(join(root, "r2"), mod_lookup, &env, heap)
	for _ in 0 ..< 2 {
		testing.expect_value(t, len(m2), 1)
		testing.expect_value(t, m2[0].name, "Alpha Mod")
		testing.expect_value(t, m2[0].desc, "d")
	}
	testing.expect_value(t, m1[0].name, "Alpha Mod")
	delete(m1, heap); delete(m2, heap); delete(junk, heap)
}
