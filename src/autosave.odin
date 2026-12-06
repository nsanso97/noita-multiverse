package main

import "base:runtime"
import "core:math"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"

// Best-effort reader for Noita's binary mid-run autosaves (.autosave_player / _world_state).
// Big-endian, no schema, so it anchors on known strings and checks everything; any doubt = false.

AUTOSAVE_MAX_PACKED :: 4 << 20
AUTOSAVE_MAX_RAW :: 32 << 20
AUTOSAVE_MAX_ITEMS :: 30 // quick inventory children
AUTOSAVE_MAX_SPELLS :: 100 // per wand / loose
AUTOSAVE_MAX_STR :: 4096

Autosave_Wand :: struct {
	name, sprite:                 string, // ui_name (maybe "$key"), sprite_file
	mana, mana_max, charge_speed: f32,
	spells:                       []string, // action ids in wand order
}

Autosave_Perk :: struct {
	id:    string, // without PERK_
	count: int,
}

Autosave_Info :: struct {
	wands:         []Autosave_Wand,
	loose:         []string, // inventory_full spell ids
	perks:         []Autosave_Perk,
	visited:       string, // raw visited_biomes list
	visited_first: string, // newest entry, e.g. "$biome_coalmine"; "" if none
	session:       string, // session_stat_file
}

// Pure and thread-safe. Everything is allocated with `allocator`.
// false unless both files parse and pass every sanity check.
read_autosave :: proc(save00_dir: string, allocator := context.allocator) -> (info: Autosave_Info, ok: bool) {
	scratch: virtual.Arena
	if virtual.arena_init_growing(&scratch) != nil {return}
	defer virtual.arena_destroy(&scratch)
	sa := virtual.arena_allocator(&scratch)
	context.allocator = sa
	context.temp_allocator = sa

	praw := autosave_raw(save00_dir, ".autosave_player", sa) or_return
	wraw := autosave_raw(save00_dir, ".autosave_world_state", sa) or_return
	return parse_autosave(praw, wraw, allocator)
}

autosave_raw :: proc(dir, name: string, a: runtime.Allocator) -> (raw: []u8, ok: bool) {
	for d in ([]string{join(dir, "world"), dir}) {
		data, err := os.read_entire_file(join(d, name), a)
		if err != nil {continue}
		if len(data) > AUTOSAVE_MAX_PACKED {return}
		return autosave_unflz(data, a)
	}
	return
}

// unflz with the declared raw size bounded.
autosave_unflz :: proc(data: []u8, a: runtime.Allocator) -> (raw: []u8, ok: bool) {
	if len(data) < 9 {return}
	rsize := int(data[4]) | int(data[5]) << 8 | int(data[6]) << 16 | int(data[7]) << 24
	if rsize < 8 || rsize > AUTOSAVE_MAX_RAW {return}
	context.allocator = a
	return unflz(data)
}

parse_autosave :: proc(player, world: []u8, a: runtime.Allocator) -> (info: Autosave_Info, ok: bool) {
	scratch: virtual.Arena
	if virtual.arena_init_growing(&scratch) != nil {return}
	defer virtual.arena_destroy(&scratch)
	sa := virtual.arena_allocator(&scratch)

	wands, loose := parse_autosave_player(player, sa) or_return
	perks, visited, session := parse_autosave_world(world, sa) or_return

	info.wands = make([]Autosave_Wand, len(wands), a)
	for w, i in wands {
		info.wands[i] = w
		info.wands[i].name = strings.clone(w.name, a)
		info.wands[i].sprite = strings.clone(w.sprite, a)
		info.wands[i].spells = clone_strs(w.spells, a)
	}
	info.loose = clone_strs(loose, a)
	info.perks = make([]Autosave_Perk, len(perks), a)
	for p, i in perks {info.perks[i] = {strings.clone(p.id, a), p.count}}
	info.visited = strings.clone(visited, a)
	info.session = strings.clone(session, a)
	rest := visited
	for e in strings.split_iterator(&rest, ",") {
		if e != "" && e[0] != '_' {info.visited_first = strings.clone(e, a); break}
	}
	return info, true
}



clone_strs :: proc(s: []string, a: runtime.Allocator) -> []string {
	r := make([]string, len(s), a)
	for x, i in s {r[i] = strings.clone(x, a)}
	return r
}

// ---- primitives (all bounds-checked) ----

be_u32 :: proc(d: []u8, p: int) -> (v: u32, ok: bool) {
	if p < 0 || p > len(d) - 4 {return}
	return u32(d[p]) << 24 | u32(d[p + 1]) << 16 | u32(d[p + 2]) << 8 | u32(d[p + 3]), true
}

be_f32 :: proc(d: []u8, p: int) -> (v: f32, ok: bool) {
	u := be_u32(d, p) or_return
	v = transmute(f32)u
	return v, !math.is_nan(v) && !math.is_inf(v)
}

// Length-prefixed string at p. Printable, at most `maxlen`; end is the offset after it.
be_str :: proc(d: []u8, p: int, maxlen := AUTOSAVE_MAX_STR) -> (s: string, end: int, ok: bool) {
	n := be_u32(d, p) or_return
	if int(n) > maxlen || p + 4 + int(n) > len(d) {return}
	b := d[p + 4:p + 4 + int(n)]
	for c in b {
		if c < 0x20 || c == 0x7f {return}
	}
	return string(b), p + 4 + int(n), true
}

is_action_id :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 64 {return false}
	for c in transmute([]u8)s {
		if !((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_') {return false}
	}
	return true
}

is_ident :: proc(s: string) -> bool {
	for c in transmute([]u8)s {
		if !((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == ':') {return false}
	}
	return true
}

has_tag :: proc(tags, tag: string) -> bool {
	rest := tags
	for t in strings.split_iterator(&rest, ",") {
		if t == tag {return true}
	}
	return false
}

// ---- world state: flat string scan ----

Tok :: struct {
	s:        string,
	off, end: int,
}

tokens :: proc(d: []u8, a: runtime.Allocator) -> []Tok {
	out := make([dynamic]Tok, a)
	p := 0
	for p <= len(d) - 5 {
		s, e, ok := be_str(d, p, 512)
		if ok && len(s) > 0 && !slice.any_of_proc(transmute([]u8)s, proc(c: u8) -> bool {return c >= 0x80}) {
			append(&out, Tok{s, p, e})
			p = e
		} else {p += 1}
	}
	return out[:]
}

parse_autosave_world :: proc(d: []u8, a: runtime.Allocator) -> (perks: []Autosave_Perk, visited, session: string, ok: bool) {
	if len(d) < 16 {return}
	toks := tokens(d, a)
	counts := map[string]int{}
	counts.allocator = a
	have_visited := false
	list := make([dynamic]Autosave_Perk, a)
	for t, i in toks {
		next := i + 1 < len(toks) && toks[i + 1].off == t.end ? toks[i + 1].s : ""
		switch {
		case t.s == "visited_biomes" && next != "" && !have_visited:
			visited, have_visited = next, true
		case strings.has_prefix(t.s, "??STA/sessions/") && session == "":
			if session_id(t.s) != "" {session = t.s}
		case strings.has_prefix(t.s, "PERK_PICKED_") && strings.has_suffix(t.s, "_PICKUP_COUNT"):
			n, nok := parse_small_int(next)
			if nok {counts[t.s[len("PERK_PICKED_"):len(t.s) - len("_PICKUP_COUNT")]] = n}
		case strings.has_prefix(t.s, "PERK_PICKED_") && len(t.s) > 12 && is_action_id(t.s):
			if len(list) >= 200 {return}
			append(&list, Autosave_Perk{t.s[12:], 0})
		}
	}
	if !have_visited || session == "" {return}
	// dedupe, apply counts
	seen := map[string]bool{}
	seen.allocator = a
	res := make([dynamic]Autosave_Perk, a)
	for p in list {
		if seen[p.id] {continue}
		seen[p.id] = true
		append(&res, Autosave_Perk{p.id, max(counts[p.id] or_else 1, 1)})
	}
	return res[:], visited, session, true
}

parse_small_int :: proc(s: string) -> (n: int, ok: bool) {
	if len(s) == 0 || len(s) > 6 {return}
	for c in transmute([]u8)s {
		if c < '0' || c > '9' {return}
		n = n * 10 + int(c - '0')
	}
	return n, true
}

// ---- player: entity headers, then anchors ----

Ent :: struct {
	off, body: int, // header start; first byte after the component count
	name, tags: string,
	ncomp:     int,
}

// Entity header: name, [u8 after a non-empty name], filename, tags, 5 f32, u32 component count.
ent_at :: proc(d: []u8, s: int) -> (e: Ent, ok: bool) {
	name, p := be_str(d, s, 256) or_return
	if len(name) > 0 {
		if p >= len(d) || d[p] > 1 {return}
		p += 1
	}
	fn: string
	fn, p = be_str(d, p) or_return
	if !(fn == "" || strings.has_prefix(fn, "??") || strings.has_prefix(fn, "data/") || strings.has_prefix(fn, "mods/")) {return}
	tags: string
	tags, p = be_str(d, p) or_return
	for i in 0 ..< 5 {
		v := be_f32(d, p + 4 * i) or_return
		if abs(v) > 1e7 {return}
	}
	n := be_u32(d, p + 20) or_return
	if n > 200 {return}
	p += 24
	if n == 0 {
		if name == "" || !is_ident(name) {return}
	} else {
		cn, _ := be_str(d, p, 80) or_return
		if !strings.has_suffix(cn, "Component") {return}
	}
	return Ent{s, p, name, tags, int(n)}, true
}

find_ents :: proc(d: []u8, a: runtime.Allocator) -> []Ent {
	out := make([dynamic]Ent, a)
	for s in 0 ..< max(len(d) - 30, 0) {
		if e, ok := ent_at(d, s); ok {append(&out, e)}
	}
	return out[:]
}

// Child count of ents[i]: the u32 5 bytes before the next header (one byte sits between).
child_count :: proc(d: []u8, ents: []Ent, i: int) -> (n: int, ok: bool) {
	if i + 1 >= len(ents) {return 0, true}
	v := be_u32(d, ents[i + 1].off - 5) or_return
	if v > 4096 {return}
	return int(v), true
}

// Index after the subtree rooted at i.
skip_tree :: proc(d: []u8, ents: []Ent, i: int, depth: int, budget: ^int) -> (next: int, ok: bool) {
	budget^ -= 1
	if budget^ < 0 || depth > 12 || i >= len(ents) {return}
	n := child_count(d, ents, i) or_return
	j := i + 1
	for _ in 0 ..< n {
		if j >= len(ents) {return}
		j = skip_tree(d, ents, j, depth + 1, budget) or_return
	}
	return j, true
}

ent_end :: proc(d: []u8, ents: []Ent, i: int) -> int {return i + 1 < len(ents) ? ents[i + 1].off : len(d)}

// Position just after "<len><name>" inside [from, to), or -1.
find_comp :: proc(d: []u8, from, to: int, name: string) -> int {
	for p in max(from, 0) ..< max(min(to, len(d)) - 4 - len(name), 0) {
		if s, e, ok := be_str(d, p, 80); ok && s == name {return e}
	}
	return -1
}

spell_id :: proc(d: []u8, ents: []Ent, i: int) -> (id: string, ok: bool) {
	p := find_comp(d, ents[i].body, ent_end(d, ents, i), "ItemActionComponent")
	if p < 0 || p + 2 > len(d) {return}
	_, p = be_str(d, p + 2) or_return // tags
	id, _ = be_str(d, p) or_return
	return id, is_action_id(id)
}

wand_at :: proc(d: []u8, ents: []Ent, i: int, a: runtime.Allocator) -> (w: Autosave_Wand, ok: bool) {
	to := ent_end(d, ents, i)
	p := find_comp(d, ents[i].body, to, "AbilityComponent")
	if p < 0 || p + 2 > len(d) {return}
	_, p = be_str(d, p + 2) or_return // tags
	w.sprite, p = be_str(d, p + 8) or_return // 8 unknown bytes first
	if w.sprite != "" && !strings.has_prefix(w.sprite, "data/") {return}
	w.mana = be_f32(d, p + 9) or_return
	w.mana_max = be_f32(d, p + 13) or_return
	w.charge_speed = be_f32(d, p + 17) or_return
	for v in ([]f32{w.mana, w.mana_max, w.charge_speed}) {
		if v < 0 || v > 1e6 {return}
	}
	// ui_name: first plain string after the floats, before the "data/ui_gfx" icon
	q := p + 21
	for q < min(to, p + 400) {
		s, e, sok := be_str(d, q, 200)
		if sok && len(s) > 0 {
			if strings.has_prefix(s, "data/ui_gfx") {break}
			if !strings.has_prefix(s, "data/") {w.name = s; break}
			q = e
		} else {q += 1}
	}
	return w, true
}

// wands and loose spells; false on any inconsistency.
parse_autosave_player :: proc(d: []u8, a: runtime.Allocator) -> (wands: []Autosave_Wand, loose: []string, ok: bool) {
	if len(d) < 64 {return}
	if v, vok := be_u32(d, 0); !vok || v != 1 {return}
	if sid, _, sok := be_str(d, 4, 64); !sok || len(sid) != 32 {return}
	ents := find_ents(d, a)
	qi, fi := -1, -1
	for e, i in ents {
		if e.name == "inventory_quick" && qi < 0 {qi = i}
		if e.name == "inventory_full" && fi < 0 {fi = i}
	}
	if qi < 0 || fi < 0 {return}

	budget := 10000
	ws := make([dynamic]Autosave_Wand, a)
	{
		n := child_count(d, ents, qi) or_return
		if n > AUTOSAVE_MAX_ITEMS {return}
		j := qi + 1
		for _ in 0 ..< n {
			c := j
			j = skip_tree(d, ents, c, 1, &budget) or_return
			if !has_tag(ents[c].tags, "wand") {continue}
			w := wand_at(d, ents, c, a) or_return
			sp := make([dynamic]string, a)
			k := c + 1
			for _ in 0 ..< (child_count(d, ents, c) or_return) {
				s := k
				k = skip_tree(d, ents, s, 2, &budget) or_return
				if !has_tag(ents[s].tags, "card_action") {continue}
				if len(sp) >= AUTOSAVE_MAX_SPELLS {return}
				append(&sp, spell_id(d, ents, s) or_return)
			}
			w.spells = sp[:]
			append(&ws, w)
		}
	}
	ls := make([dynamic]string, a)
	{
		n := child_count(d, ents, fi) or_return
		if n > AUTOSAVE_MAX_SPELLS * 2 {return}
		j := fi + 1
		for _ in 0 ..< n {
			c := j
			j = skip_tree(d, ents, c, 1, &budget) or_return
			if !has_tag(ents[c].tags, "card_action") {continue}
			append(&ls, spell_id(d, ents, c) or_return)
		}
	}
	return ws[:], ls[:], true
}
