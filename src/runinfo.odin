package main

import "base:runtime"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

HP_SCALE :: 25 // XML hp -> displayed hp

Perk_Info :: struct {
	id, name, icon: string, // icon: data-wak png path ("" if unknown)
	count:          int,
}

Spell_Info :: struct {
	id, name, icon: string,
	slot:           int,
	uses_remaining: int, // -1 = infinite
	always_cast:    bool,
}

Wand_Info :: struct {
	name, icon:                  string,
	slot:                        int,
	mana, mana_max, charge_speed: f32,
	capacity:                    int, // deck_capacity
	cast_delay, recharge:        int, // frames (fire_rate_wait, reload_time); /60 for seconds
	spells_per_cast:             int,
	shuffle:                     bool,
	spread:                      f32, // degrees
	spells:                      []Spell_Info, // slot order, always-cast included
	stats_known:                 bool, // capacity..spread valid (false: wand only seen in the autosave)
}

Material_Info :: struct {
	id, name: string,
	amount:   int,
}

// Quick-inventory entry that isn't a wand: flasks, pouches, others.
Item_Info :: struct {
	name, icon: string,
	slot:       int,
	is_flask:   bool,
	fill:       int, // total material units
	capacity:   int, // 1000 for flasks
	contents:   []Material_Info, // largest first
}

Run_Info :: struct {
	area:                  string, // "" unknown
	hp, max_hp:            f32, // display values (xml * 25)
	gold:                  int,
	perks:                 []Perk_Info,
	wands:                 []Wand_Info,
	items:                 []Item_Info,
	spells:                []Spell_Info, // loose, inventory_full
	has_seed:              bool,
	seed:                  u32,
	playtime:              string, // "0:00:18" ("" unknown)
	killed_by:             string,
	polymorphed, dead:     bool,
	stale:                 bool, // newest .autosave_* is newer than player.xml
	from_autosave:         bool, // wands, loose spells, perks, area come from the autosave; HP, gold, items stay as of player.xml
	player_time:           time.Time, // player.xml mtime
	autosave_time:         time.Time, // newest .autosave_* mtime (zero if none)
}

// Everything is allocated with `allocator` (pass an arena or heap, not temp_allocator, if
// it outlives the frame). Pure and thread-safe; gd is only read (nil = raw IDs, no icons).
// false when save00 has no readable player.xml.
read_run_info :: proc(save00_dir: string, gd: ^Game_Data, allocator := context.allocator) -> (ri: Run_Info, ok: bool) {
	scratch: virtual.Arena
	if virtual.arena_init_growing(&scratch) != nil {return}
	defer virtual.arena_destroy(&scratch)
	sa := virtual.arena_allocator(&scratch)
	context.allocator = sa
	context.temp_allocator = sa

	ppath := join(save00_dir, "player.xml")
	pdata, perr := os.read_entire_file(ppath, sa)
	if perr != nil {return}
	proot := xml_parse(string(pdata))
	if proot == nil {return}
	if t, e := os.modification_time_by_path(ppath); e == nil {ri.player_time = t}

	a := allocator
	cl :: proc(s: string, a: runtime.Allocator) -> string {return strings.clone(s, a)}

	// player
	if tf := xchild(proot, "_Transform"); tf != nil {
		x, y := xf32(tf, "position.x"), xf32(tf, "position.y")
		ri.area = biome_at(gd, x, y)
	}
	if dm := xchild(proot, "DamageModelComponent"); dm != nil {
		ri.hp, ri.max_hp = xf32(dm, "hp") * HP_SCALE, xf32(dm, "max_hp") * HP_SCALE
	}
	if w := xchild(proot, "WalletComponent"); w != nil {ri.gold = int(xf32(w, "money"))}

	qinv, finv: ^Xn
	for k in proot.kids {
		if k.name != "Entity" {continue}
		switch xa(k, "name") {
		case "inventory_quick": qinv = k
		case "inventory_full": finv = k
		}
	}
	ri.polymorphed = qinv == nil

	wands := make([dynamic]Wand_Info, sa)
	items := make([dynamic]Item_Info, sa)
	if qinv != nil {
		for e in qinv.kids {
			if e.name != "Entity" {continue}
			if xtag(e, "wand") {
				append(&wands, read_wand(e, gd, a))
			} else if ic := xchild(e, "ItemComponent"); ic != nil {
				append(&items, read_item(e, ic, gd, a))
			}
		}
	}
	slice.sort_by(wands[:], proc(x, y: Wand_Info) -> bool {return x.slot < y.slot})
	slice.sort_by(items[:], proc(x, y: Item_Info) -> bool {return x.slot < y.slot})
	ri.wands = slice.clone(wands[:], a)
	ri.items = slice.clone(items[:], a)

	loose := make([dynamic]Spell_Info, sa)
	if finv != nil {
		for e in finv.kids {
			if e.name == "Entity" && xtag(e, "card_action") {append(&loose, read_spell(e, gd, a))}
		}
	}
	slice.sort_by(loose[:], proc(x, y: Spell_Info) -> bool {return x.slot < y.slot})
	ri.spells = slice.clone(loose[:], a)

	// world_state: perks, session, fallback area
	session := ""
	visited := ""
	perks := make([dynamic]Perk_Info, sa)
	if wd, e := os.read_entire_file(join(save00_dir, "world_state.xml"), sa); e == nil {
		if wr := xml_parse(string(wd)); wr != nil {
			if wsc := xchild(wr, "WorldStateComponent"); wsc != nil {
				if s := xa(wsc, "session_stat_file"); s != "" {session = s}
				counts := map[string]int{}
				if lg := xchild(wsc, "lua_globals"); lg != nil {
					for en in lg.kids {
						k, v := xa(en, "key"), xa(en, "value")
						if k == "visited_biomes" {visited = v}
						if strings.has_prefix(k, "PERK_PICKED_") && strings.has_suffix(k, "_PICKUP_COUNT") {
							counts[k[len("PERK_PICKED_"):len(k) - len("_PICKUP_COUNT")]] = atoi(v)
						}
					}
				}
				if fl := xchild(wsc, "flags"); fl != nil {
					for s in fl.kids {
						f := strings.trim_space(s.text)
						// PERK_<id> only marks a perk as spawned (offered); picked ones have PERK_PICKED_<id>
						if !strings.has_prefix(f, "PERK_PICKED_") || len(f) == len("PERK_PICKED_") || strings.has_suffix(f, "_PICKUP_COUNT") {continue}
						id := f[len("PERK_PICKED_"):]
						n := counts[id] or_else 1
						append(&perks, read_perk(id, max(n, 1), gd, a))
					}
				}
			}
		}
	}
	ri.perks = slice.clone(perks[:], a)
	if ri.area == "" && visited != "" {
		first := visited
		if i := strings.index_byte(visited, ','); i >= 0 {first = visited[:i]}
		if first != "" && first != "_EMPTY_" {ri.area = tr(gd, first)}
	}
	ri.area = cl(ri.area, a)

	// stale: newest .autosave_* vs player.xml
	for dir in ([]string{save00_dir, join(save00_dir, "world")}) {
		ents, e := os.read_all_directory_by_path(dir, sa)
		if e != nil {continue}
		for en in ents {
			if !strings.has_prefix(en.name, ".autosave_") {continue}
			if time.diff(ri.autosave_time, en.modification_time) > 0 {ri.autosave_time = en.modification_time}
		}
	}
	ri.stale = time.diff(ri.player_time, ri.autosave_time) > 0
	if ri.stale {
		if au, aok := read_autosave(save00_dir, sa); aok {
			merge_autosave(&ri, au, gd, a)
			if id := session_id(au.session); id != "" {
				if sp := join(save00_dir, "stats", "sessions", strings.concatenate({id, "_stats.xml"})); os.exists(sp) {session = au.session}
			}
		}
	}

	// stats (seed, playtime, death)
	if id := session_id(session); id != "" {
		sp := join(save00_dir, "stats", "sessions", strings.concatenate({id, "_stats.xml"}))
		if sd, e := os.read_entire_file(sp, sa); e == nil {
			if sr := xml_parse(string(sd)); sr != nil {
				if st := xchild(sr, "stats"); st != nil {
					if v, vok := strconv.parse_u64(xa(st, "world_seed")); vok && v != 0 {
						ri.seed, ri.has_seed = u32(v), true
					}
					ri.playtime = cl(xa(st, "playtime_str"), a)
					ri.killed_by = cl(xa(st, "killed_by"), a)
					ri.dead = xa(st, "dead") == "1"
				}
			}
		}
	}
	if ri.max_hp > 0 && ri.hp <= 0 {ri.dead = true}

	return ri, true
}

read_perk :: proc(id: string, count: int, gd: ^Game_Data, a: runtime.Allocator) -> Perk_Info {
	p := Perk_Info{id = strings.clone(id, a), count = count}
	p.name = p.id
	if gd != nil {
		if d, ok := gd.perks[id]; ok {
			p.name = strings.clone(tr(gd, d.name), a)
			p.icon = strings.clone(d.icon, a)
		}
	}
	return p
}

read_spell :: proc(e: ^Xn, gd: ^Game_Data, a: runtime.Allocator) -> Spell_Info {
	s := Spell_Info{uses_remaining = -1}
	if ia := xchild(e, "ItemActionComponent"); ia != nil {s.id = strings.clone(xa(ia, "action_id"), a)}
	if ic := xchild(e, "ItemComponent"); ic != nil {
		s.uses_remaining = xint(ic, "uses_remaining", -1)
		s.always_cast = xa(ic, "permanently_attached") == "1"
		s.slot = xint(ic, "inventory_slot.x")
	}
	s.name = s.id
	if gd != nil {
		if d, ok := gd.spells[s.id]; ok {
			s.name = strings.clone(tr(gd, d.name), a)
			s.icon = strings.clone(d.sprite, a)
		}
	}
	return s
}

// Only direct children of the wand's own AbilityComponent: its spells have their own.
read_wand :: proc(e: ^Xn, gd: ^Game_Data, a: runtime.Allocator) -> Wand_Info {
	w: Wand_Info
	w.name = "Wand"
	if ic := xchild(e, "ItemComponent"); ic != nil {w.slot = xint(ic, "inventory_slot.x")}
	if ab := xchild(e, "AbilityComponent"); ab != nil {
		if n := xa(ab, "ui_name"); n != "" {w.name = strings.clone(tr(gd, n), a)}
		w.mana, w.mana_max, w.charge_speed = xf32(ab, "mana"), xf32(ab, "mana_max"), xf32(ab, "mana_charge_speed")
		if gc := xchild(ab, "gun_config"); gc != nil {
			w.capacity = xint(gc, "deck_capacity")
			w.recharge = xint(gc, "reload_time")
			w.spells_per_cast = xint(gc, "actions_per_round")
			w.shuffle = xa(gc, "shuffle_deck_when_empty") == "1"
		}
		if ga := xchild(ab, "gunaction_config"); ga != nil {
			w.cast_delay = xint(ga, "fire_rate_wait")
			w.spread = xf32(ga, "spread_degrees")
		}
		w.icon = sprite_icon(gd, xa(ab, "sprite_file"), a)
	}
	sp := make([dynamic]Spell_Info, context.temp_allocator)
	for k in e.kids {
		if k.name == "Entity" && xtag(k, "card_action") {append(&sp, read_spell(k, gd, a))}
	}
	slice.stable_sort_by(sp[:], proc(x, y: Spell_Info) -> bool {return x.slot < y.slot})
	w.spells = slice.clone(sp[:], a)
	w.stats_known = true
	return w
}

read_item :: proc(e, ic: ^Xn, gd: ^Game_Data, a: runtime.Allocator) -> Item_Info {
	it := Item_Info{slot = xint(ic, "inventory_slot.x")}
	nm := xa(ic, "item_name")
	it.name = strings.clone(nm == "" ? "Item" : tr(gd, nm), a)
	icon := xa(ic, "ui_sprite")
	if icon == "" {
		if sc := xchild(e, "SpriteComponent"); sc != nil {icon = xa(sc, "image_file")}
	}
	it.icon = sprite_icon(gd, icon, a)
	if mi := xchild(e, "MaterialInventoryComponent"); mi != nil {
		it.is_flask = true
		it.capacity = xtag(e, "powder_stash") ? 1500 : 1000
		mats := make([dynamic]Material_Info, context.temp_allocator)
		if cp := xchild(mi, "count_per_material_type"); cp != nil {
			for m in cp.kids {
				n := xint(m, "count")
				if n <= 0 {continue}
				id := xa(m, "material")
				name := id
				if gd != nil {
					if v, ok := gd.tr[strings.concatenate({"mat_", id}, context.temp_allocator)]; ok {name = v}
				}
				append(&mats, Material_Info{strings.clone(id, a), strings.clone(name, a), n})
				it.fill += n
			}
		}
		slice.stable_sort_by(mats[:], proc(x, y: Material_Info) -> bool {return x.amount > y.amount})
		it.contents = slice.clone(mats[:], a)
	}
	return it
}

sprite_icon :: proc(gd: ^Game_Data, path: string, a: runtime.Allocator) -> string {
	if path == "" {return ""}
	if gd != nil {return strings.clone(game_data_sprite_png(gd, path), a)}
	return strings.has_suffix(path, ".png") ? strings.clone(path, a) : ""
}

// ---- minimal tolerant XML (Noita's save dialect) ----

Xattr :: struct {
	k, v: string,
}

Xn :: struct {
	name:  string,
	attrs: [dynamic]Xattr,
	kids:  [dynamic]^Xn,
	text:  string, // first non-blank text, trimmed
}

xa :: proc(n: ^Xn, k: string) -> string {
	for a in n.attrs {
		if a.k == k {return a.v}
	}
	return ""
}

xchild :: proc(n: ^Xn, name: string) -> ^Xn {
	for k in n.kids {
		if k.name == name {return k}
	}
	return nil
}

xtag :: proc(n: ^Xn, tag: string) -> bool {
	rest := xa(n, "tags")
	for t in strings.split_iterator(&rest, ",") {
		if t == tag {return true}
	}
	return false
}

xf32 :: proc(n: ^Xn, k: string) -> f32 {
	v, _ := strconv.parse_f32(xa(n, k))
	return v
}

xint :: proc(n: ^Xn, k: string, def := 0) -> int {
	s := xa(n, k)
	if s == "" {return def}
	return atoi(s, def)
}

atoi :: proc(s: string, def := 0) -> int {
	if v, ok := strconv.parse_int(strings.trim_space(s)); ok {return v}
	if f, ok := strconv.parse_f64(strings.trim_space(s)); ok {return int(f)}
	return def
}

is_space :: proc(c: u8) -> bool {return c == ' ' || c == '\n' || c == '\r' || c == '\t'}

// Allocates with context.allocator. Root element or nil.
xml_parse :: proc(s: string) -> ^Xn {
	stack := make([dynamic]^Xn)
	root: ^Xn
	i, n := 0, len(s)
	for i < n {
		lt := strings.index_byte(s[i:], '<')
		if lt < 0 {break}
		if lt > 0 && len(stack) > 0 {
			top := stack[len(stack) - 1]
			if top.text == "" {top.text = strings.trim_space(s[i:i + lt])}
		}
		i += lt
		switch {
		case strings.has_prefix(s[i:], "<!--"):
			e := strings.index(s[i:], "-->")
			if e < 0 {return root}
			i += e + 3
			continue
		case strings.has_prefix(s[i:], "<?"), strings.has_prefix(s[i:], "<!"):
			e := strings.index_byte(s[i:], '>')
			if e < 0 {return root}
			i += e + 1
			continue
		case strings.has_prefix(s[i:], "</"):
			e := strings.index_byte(s[i:], '>')
			if e < 0 {return root}
			i += e + 1
			if len(stack) > 0 {pop(&stack)}
			continue
		}
		i += 1
		st := i
		for i < n && !is_space(s[i]) && s[i] != '>' && s[i] != '/' {i += 1}
		nd := new(Xn)
		nd.name = s[st:i]
		self_close := false
		for i < n {
			for i < n && is_space(s[i]) {i += 1}
			if i >= n {break}
			if s[i] == '>' {i += 1; break}
			if s[i] == '/' {self_close = true; i += 1; continue}
			ks := i
			for i < n && !is_space(s[i]) && s[i] != '=' && s[i] != '>' && s[i] != '/' {i += 1}
			key := s[ks:i]
			for i < n && is_space(s[i]) {i += 1}
			if i < n && s[i] == '=' {
				i += 1
				for i < n && is_space(s[i]) {i += 1}
				if i < n && (s[i] == '"' || s[i] == '\'') {
					q := s[i]
					i += 1
					vs := i
					for i < n && s[i] != q {i += 1}
					v := s[vs:min(i, n)]
					i += 1
					if strings.index_byte(v, '&') >= 0 {v = xml_unescape(v)}
					append(&nd.attrs, Xattr{key, v})
				}
			} else if key != "" {
				append(&nd.attrs, Xattr{key, ""})
			}
		}
		if len(stack) > 0 {append(&stack[len(stack) - 1].kids, nd)} else if root == nil {root = nd}
		if !self_close {append(&stack, nd)}
	}
	return root
}

xml_unescape :: proc(s: string) -> string {
	r, _ := strings.replace_all(s, "&quot;", "\"")
	r, _ = strings.replace_all(r, "&apos;", "'")
	r, _ = strings.replace_all(r, "&lt;", "<")
	r, _ = strings.replace_all(r, "&gt;", ">")
	r, _ = strings.replace_all(r, "&amp;", "&")
	return r
}

// Equipment, perks and area from a parsed autosave; everything else stays from player.xml.
merge_autosave :: proc(ri: ^Run_Info, au: Autosave_Info, gd: ^Game_Data, a: runtime.Allocator) {
	old := ri.wands
	used := make([]bool, len(old), context.temp_allocator)
	wands := make([]Wand_Info, len(au.wands), a)
	for aw, i in au.wands {
		w := Wand_Info{slot = i, name = "Wand", mana = aw.mana, mana_max = aw.mana_max, charge_speed = aw.charge_speed}
		if aw.name != "" {w.name = strings.clone(tr(gd, aw.name), a)}
		w.icon = sprite_icon(gd, aw.sprite, a)
		for ow, j in old { // same name: keep the XML's other stats
			if !used[j] && ow.name == w.name {
				used[j] = true
				w.capacity, w.cast_delay, w.recharge = ow.capacity, ow.cast_delay, ow.recharge
				w.spells_per_cast, w.shuffle, w.spread = ow.spells_per_cast, ow.shuffle, ow.spread
				w.stats_known = true
				break
			}
		}
		w.spells = make([]Spell_Info, len(aw.spells), a)
		for id, k in aw.spells {w.spells[k] = spell_from_id(id, k, gd, a)}
		wands[i] = w
	}
	ri.wands = wands
	ri.spells = make([]Spell_Info, len(au.loose), a)
	for id, k in au.loose {ri.spells[k] = spell_from_id(id, k, gd, a)}
	ri.perks = make([]Perk_Info, len(au.perks), a)
	for p, i in au.perks {ri.perks[i] = read_perk(p.id, p.count, gd, a)}
	if au.visited_first != "" {
		ri.area = strings.concatenate({"Last seen: ", tr(gd, au.visited_first)}, a)
	}
	ri.from_autosave = true
}

spell_from_id :: proc(id: string, slot: int, gd: ^Game_Data, a: runtime.Allocator) -> Spell_Info {
	s := Spell_Info{id = strings.clone(id, a), slot = slot, uses_remaining = -1}
	s.name = s.id
	if gd != nil {
		if d, ok := gd.spells[id]; ok {
			s.name = strings.clone(tr(gd, d.name), a)
			s.icon = strings.clone(d.sprite, a)
		}
	}
	return s
}
