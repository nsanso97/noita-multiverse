package main

import "base:runtime"
import "core:image"
import "core:image/png"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"

Spell_Def :: struct {
	id, name, sprite: string, // name is a "$action_x" key
	type:             string, // "projectile", "static_projectile", "modifier", ... (lower case)
	mana:             int,
	flag:             string, // spawn_requires_flag "card_unlocked_*", else ""
}

Perk_Def :: struct {
	id, name, icon: string,
}

// Read-only after load, except the icon caches (mutex). Everything lives in `arena`.
Game_Data :: struct {
	arena:        virtual.Arena,
	alloc:        runtime.Allocator,
	install_dir:  string,
	wak:          Wak,
	spells:       map[string]Spell_Def,
	perks:        map[string]Perk_Def,
	tr:           map[string]string, // translation key -> English
	biome_colors: map[u32]string, // ABGR pixel -> biome file
	biome_names:  map[string]string, // biome file -> display name
	map_w, map_h: int,
	map_px:       []u32, // ABGR
	mu:           sync.Mutex,
	icons:        map[string][]u8,
	sprites:      map[string]string,
}

BIOME_MAP_OFFSET_X :: 35
BIOME_MAP_OFFSET_Y :: 14
BIOME_CELL :: 512

// Loads names, tables and the biome map from <install>/data/data.wak. About 30-60 ms in
// a debug build; call once on a worker thread. nil/false when the install is unusable.
game_data_load :: proc(install_dir: string) -> (gd: ^Game_Data, ok: bool) {
	gd = new(Game_Data)
	if virtual.arena_init_growing(&gd.arena) != nil {free(gd); return nil, false}
	gd.alloc = virtual.arena_allocator(&gd.arena)
	defer if !ok {game_data_destroy(gd); gd = nil}
	context.allocator = gd.alloc
	scratch: virtual.Arena
	_ = virtual.arena_init_growing(&scratch)
	defer virtual.arena_destroy(&scratch)
	context.temp_allocator = virtual.arena_allocator(&scratch) // never touch the caller's frame temp
	gd.install_dir = strings.clone(install_dir)
	gd.wak = wak_open(join(install_dir, "data", "data.wak")) or_return

	if d, e := wak_read(&gd.wak, "data/scripts/perks/perk_list.lua"); e {parse_perks(gd, string(d))}
	if d, e := wak_read(&gd.wak, "data/scripts/gun/gun_actions.lua"); e {parse_spells(gd, string(d))}
	// translations live next to data.wak on disk; some builds pack them
	if d, e := os.read_entire_file(join(install_dir, "data", "translations", "common.csv"), gd.alloc); e == nil {
		parse_csv(gd, string(d))
	} else if d, e := wak_read(&gd.wak, "data/translations/common.csv"); e {
		parse_csv(gd, string(d))
	}
	load_biomes(gd)
	return gd, len(gd.spells) > 0 || len(gd.perks) > 0 || len(gd.tr) > 0
}

game_data_destroy :: proc(gd: ^Game_Data) {
	if gd == nil {return}
	wak_close(&gd.wak)
	virtual.arena_destroy(&gd.arena)
	free(gd)
}

// "key = "value"" on a trimmed Lua line.
lua_field :: proc(line, key: string) -> (val: string, ok: bool) {
	if !strings.has_prefix(line, key) {return}
	r := strings.trim_left_space(line[len(key):])
	if len(r) < 2 || r[0] != '=' {return}
	r = strings.trim_left_space(r[1:])
	if len(r) < 2 || r[0] != '"' {return}
	e := strings.index_byte(r[1:], '"')
	if e < 0 {return}
	return r[1:1 + e], true
}

parse_perks :: proc(gd: ^Game_Data, src: string) {
	cur: ^Perk_Def
	rest := src
	for raw in strings.split_lines_iterator(&rest) {
		line := strings.trim_space(raw)
		if v, ok := lua_field(line, "id"); ok {
			gd.perks[strings.clone(v)] = {id = strings.clone(v)}
			cur = &gd.perks[v]
		} else if cur != nil {
			if v, ok := lua_field(line, "ui_name"); ok && cur.name == "" {cur.name = strings.clone(v)}
			// perk_icon is the 14x14 art (ui_icon is 11x11 in the same 16x16 file): matches spell icons
			if v, ok := lua_field(line, "perk_icon"); ok {cur.icon = strings.clone(v)}
			if v, ok := lua_field(line, "ui_icon"); ok && cur.icon == "" {cur.icon = strings.clone(v)}
		}
	}
}

parse_spells :: proc(gd: ^Game_Data, src: string) {
	cur: ^Spell_Def
	rest := src
	for raw in strings.split_lines_iterator(&rest) {
		line := strings.trim_space(raw)
		if v, ok := lua_field(line, "id"); ok {
			gd.spells[strings.clone(v)] = {id = strings.clone(v)}
			cur = &gd.spells[v]
		} else if cur != nil {
			if v, ok := lua_field(line, "name"); ok && cur.name == "" {cur.name = strings.clone(v)}
			if v, ok := lua_field(line, "sprite"); ok && cur.sprite == "" {cur.sprite = strings.clone(v)}
			if v, ok := lua_bare(line, "type"); ok && cur.type == "" && strings.has_prefix(v, "ACTION_TYPE_") {
				cur.type = strings.to_lower(v[len("ACTION_TYPE_"):])
			}
			if v, ok := lua_field(line, "spawn_requires_flag"); ok && cur.flag == "" && strings.has_prefix(v, "card_unlocked_") {cur.flag = strings.clone(v)}
			if v, ok := lua_bare(line, "mana"); ok && cur.mana == 0 {cur.mana, _ = strconv.parse_int(v)}
		}
	}
}

// "key = value," on a trimmed Lua line: the unquoted value up to the comma.
lua_bare :: proc(line, key: string) -> (val: string, ok: bool) {
	if !strings.has_prefix(line, key) {return}
	r := strings.trim_left_space(line[len(key):])
	if len(r) < 2 || r[0] != '=' {return}
	r = strings.trim_space(r[1:])
	if i := strings.index_any(r, ", -"); i >= 0 {r = r[:i]}
	return r, r != ""
}

// First two CSV columns (key, English). Quoted fields may span lines.
parse_csv :: proc(gd: ^Game_Data, s: string) {
	i := 0
	n := len(s)
	field :: proc(s: string, i: ^int) -> (f: string, eol: bool) {
		n := len(s)
		if i^ < n && s[i^] == '"' {
			i^ += 1
			b: strings.Builder
			strings.builder_init(&b)
			for i^ < n {
				c := s[i^]
				if c == '"' {
					if i^ + 1 < n && s[i^ + 1] == '"' {strings.write_byte(&b, '"'); i^ += 2; continue}
					i^ += 1
					break
				}
				strings.write_byte(&b, c)
				i^ += 1
			}
			f = strings.to_string(b)
		} else {
			st := i^
			for i^ < n && s[i^] != ',' && s[i^] != '\n' {i^ += 1}
			f = strings.trim_right(s[st:i^], "\r")
		}
		for i^ < n && s[i^] != ',' && s[i^] != '\n' {i^ += 1} // junk after a quote
		if i^ >= n {return f, true}
		eol = s[i^] == '\n'
		i^ += 1
		return
	}
	for i < n {
		key, eol := field(s, &i)
		en := ""
		if !eol {
			en, eol = field(s, &i)
		}
		for !eol && i < n {_, eol = field(s, &i)}
		if key != "" && en != "" && key != "current_language" {gd.tr[strings.clone(key)] = tidy_text(en)}
	}
}

// Lower-case entries ("mines") get title case.
tidy_text :: proc(s: string) -> string {
	for c in s {
		if c >= 'A' && c <= 'Z' {return s}
	}
	return title_case(s)
}

title_case :: proc(s: string) -> string {
	b := transmute([]u8)strings.clone(s)
	up := true
	for &c in b {
		if up && c >= 'a' && c <= 'z' {c -= 32}
		up = c == ' ' || c == '_'
	}
	return string(b)
}

// "$key" -> English text; anything else (or unknown) passes through. gd may be nil.
tr :: proc(gd: ^Game_Data, s: string) -> string {
	if len(s) > 1 && s[0] == '$' {
		if gd != nil {
			if v, ok := gd.tr[s[1:]]; ok {return v}
		}
		return s[1:]
	}
	return s
}

// Names the biome xmls lack (empty or "???"): matched by file name prefix.
BIOME_FALLBACK :: [][2]string {
	{"hills", "Surface"},
	{"forest", "Surface"},
	{"mountain", "Mountain"},
	{"lavalake", "Lava Lake"},
	{"laboratory", "Laboratory"},
	{"pyramid", "Pyramid"},
	{"vault", "The Vault"},
	{"temple", "Holy Mountain"},
	{"snowcave", "Snowy Depths"},
	{"snowcastle", "Hiisi Base"},
	{"smokecave", "Smoke Cave"},
	{"wizardcave", "Wizards' Den"},
	{"watercave", "Water Cave"},
	{"sandroom", "Desert"},
	{"secret_altar", "Holy Mountain"},
	{"excavationsite", "Coal Pits"},
	{"robot", "Power Plant"},
	{"friend", "Friend Cave"},
	{"niilo", "Test Room"},
}

biome_display :: proc(gd: ^Game_Data, file: string) -> string {
	base := file
	if i := strings.last_index_byte(base, '/'); i >= 0 {base = base[i + 1:]}
	base = strings.trim_suffix(base, ".xml")
	if d, ok := read_wak_text(gd, file); ok {
		if i := strings.index(d, "<Topology"); i >= 0 {
			r := d[i:]
			if j := strings.index(r, "name=\""); j >= 0 {
				r = r[j + 6:]
				if k := strings.index_byte(r, '"'); k >= 0 {
					name := r[:k]
					if strings.has_prefix(name, "$") {
						if v, ok := gd.tr[name[1:]]; ok {return v}
					}
				}
			}
		}
	}
	for f in BIOME_FALLBACK {
		if strings.has_prefix(base, f[0]) {return f[1]}
	}
	return title_case(base)
}

read_wak_text :: proc(gd: ^Game_Data, name: string) -> (string, bool) {
	d, ok := wak_read(&gd.wak, name, context.temp_allocator)
	return string(d), ok
}

load_biomes :: proc(gd: ^Game_Data) {
	img, err := png_from_wak(gd, "data/biome_impl/biome_map.png")
	if img != nil {
		defer image.destroy(img)
		w, h, ch := img.width, img.height, img.channels
		if err && ch >= 3 && img.depth == 8 && len(img.pixels.buf) >= w * h * ch {
			gd.map_w, gd.map_h = w, h
			gd.map_px = make([]u32, w * h)
			b := img.pixels.buf[:]
			for i in 0 ..< w * h {
				p := b[i * ch:]
				a: u32 = ch == 4 ? u32(p[3]) : 255
				gd.map_px[i] = a << 24 | u32(p[2]) << 16 | u32(p[1]) << 8 | u32(p[0])
			}
		}
	}
	d, ok := wak_read(&gd.wak, "data/biome/_biomes_all.xml", context.temp_allocator)
	if !ok {return}
	rest := string(d)
	for {
		i := strings.index(rest, "<Biome")
		if i < 0 {break}
		rest = rest[i + 6:]
		e := strings.index_byte(rest, '>')
		if e < 0 {break}
		tag := rest[:e]
		rest = rest[e:]
		file, color := xml_attr_in(tag, "biome_filename"), xml_attr_in(tag, "color")
		if file == "" || color == "" {continue}
		c, cok := strconv.parse_u64_of_base(color, 16)
		if !cok {continue}
		// file is "AARRGGBB"; the pixel is stored ABGR-packed
		a, r, g, bl := u32(c >> 24) & 255, u32(c >> 16) & 255, u32(c >> 8) & 255, u32(c) & 255
		gd.biome_colors[a << 24 | bl << 16 | g << 8 | r] = strings.clone(file)
		if file not_in gd.biome_names {gd.biome_names[strings.clone(file)] = biome_display(gd, file)}
	}
}

png_from_wak :: proc(gd: ^Game_Data, name: string) -> (img: ^image.Image, ok: bool) {
	d, rok := wak_read(&gd.wak, name, context.temp_allocator)
	if !rok {return}
	e: image.Error
	img, e = png.load_from_bytes(d, {.alpha_add_if_missing}, context.allocator)
	return img, e == nil
}

// attr="value" inside a tag's text (no whole-document parse).
xml_attr_in :: proc(tag, key: string) -> string {
	pat := strings.concatenate({key, "=\""}, context.temp_allocator)
	i := strings.index(tag, pat)
	if i < 0 {return ""}
	r := tag[i + len(pat):]
	e := strings.index_byte(r, '"')
	return e < 0 ? "" : r[:e]
}

// Area name at a world position ("" if the map is missing or the cell is empty).
biome_at :: proc(gd: ^Game_Data, x, y: f32) -> string {
	if gd == nil || gd.map_w == 0 {return ""}
	cx := floor_div(int(floor_f(x)), BIOME_CELL)
	cy := floor_div(int(floor_f(y)), BIOME_CELL)
	py := cy + BIOME_MAP_OFFSET_Y
	if py < 0 {return "Sky"}
	if py >= gd.map_h {return "Deep Below"}
	px := ((cx + BIOME_MAP_OFFSET_X) % gd.map_w + gd.map_w) % gd.map_w
	file, ok := gd.biome_colors[gd.map_px[py * gd.map_w + px]]
	if !ok {return ""}
	return gd.biome_names[file] or_else ""
}

floor_f :: proc(f: f32) -> f32 {
	i := f32(int(f))
	return i > f ? i - 1 : i
}

floor_div :: proc(a, b: int) -> int {
	q := a / b
	return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
}

// Raw PNG bytes of a data-wak path (cached, owned by gd; nil if absent). Thread-safe.
game_data_icon_png :: proc(gd: ^Game_Data, sprite_path: string) -> []u8 {
	if gd == nil || sprite_path == "" {return nil}
	context.allocator = gd.alloc
	sync.mutex_guard(&gd.mu)
	if v, ok := gd.icons[sprite_path]; ok {return v}
	d, ok := wak_read(&gd.wak, sprite_path, gd.alloc)
	key := strings.clone(sprite_path, gd.alloc)
	gd.icons[key] = ok ? d : nil
	return ok ? d : nil
}

// Sprite path usable with game_data_icon_png: .png as is; .xml sprites resolve to
// their `<Sprite filename=...>` png. "" if unresolvable.
game_data_sprite_png :: proc(gd: ^Game_Data, path: string) -> string {
	if path == "" {return ""}
	if strings.has_suffix(path, ".png") {return path}
	if gd == nil || !strings.has_suffix(path, ".xml") {return ""}
	context.allocator = gd.alloc
	sync.mutex_guard(&gd.mu)
	if v, ok := gd.sprites[path]; ok {return v}
	res := ""
	if d, ok := wak_read(&gd.wak, path, gd.alloc); ok {
		t := string(d)
		if i := strings.index(t, "<Sprite"); i >= 0 {
			if e := strings.index_byte(t[i:], '>'); e > 0 {
				res = strings.clone(xml_attr_in(t[i:i + e], "filename"), gd.alloc)
			}
		}
	}
	gd.sprites[strings.clone(path, gd.alloc)] = res
	return res
}
