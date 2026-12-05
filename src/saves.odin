package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

PERSISTENT :: "persistent"
STATS :: "stats"
DATA :: "data"
META :: "meta.json"

Kind :: enum {
	Run,
	Unlocks,
	Ew,
}

kind_dir :: proc(k: Kind) -> string {
	switch k {
	case .Run: return "runs"
	case .Unlocks: return "unlocks"
	case .Ew: return "ew"
	}
	return ""
}

kind_label :: proc(k: Kind) -> string {
	switch k {
	case .Run: return "Run"
	case .Unlocks: return "Unlocks"
	case .Ew: return "Entangled Worlds"
	}
	return ""
}

// Where the live game state is.
Live :: struct {
	save00:   string,
	ew_state: string, // "" when unknown
}

// Top-level save00 entries that belong to the run: all but unlocks and stats.
is_run :: proc(name: string) -> bool {return name != PERSISTENT && name != STATS}

run_items :: proc(live: Live, prefix: string) -> [dynamic]Item {
	out: [dynamic]Item
	for it in children(live.save00, "") {
		if is_run(it.rel) {
			append(&out, Item{prefix == "" ? it.rel : join(prefix, it.rel), it.src})
		}
	}
	return out
}

live_items :: proc(live: Live, kind: Kind) -> (items: [dynamic]Item, err: Err) {
	switch kind {
	case .Run:
		items = run_items(live, "")
	case .Unlocks:
		items = children(join(live.save00, PERSISTENT), "")
	case .Ew:
		if live.ew_state == "" {return nil, "Entangled Worlds save_state path not set"}
		items = run_items(live, "run")
		append(&items, ..children(live.ew_state, "save_state")[:])
	}
	return
}

// Guess, unverified: a dead or fresh save00 has no player.xml.
has_run :: proc(live: Live) -> bool {return os.exists(join(live.save00, "player.xml"))}

live_is_empty :: proc(live: Live, kind: Kind) -> bool {
	if kind == .Unlocks {
		items, err := live_items(live, kind)
		return err != nil || len(items) == 0
	}
	return !has_run(live)
}

live_hash :: proc(live: Live, kind: Kind) -> (hash: string, err: Err) {
	items := live_items(live, kind) or_return
	return hash_items(items[:])
}

// Write `data` (a stored save's data dir) into the live state.
restore :: proc(live: Live, kind: Kind, data: string) -> Err {
	switch kind {
	case .Run:
		return restore_save00(live, false, children(data, "")[:])
	case .Unlocks:
		return restore_save00(live, true, {Item{PERSISTENT, data}})
	case .Ew:
		if live.ew_state == "" {return "Entangled Worlds save_state path not set"}
		restore_save00(live, false, children(join(data, "run"), "")[:]) or_return
		tmp := sibling(live.ew_state, "mv-new")
		fresh_dir(tmp) or_return
		copy_items(children(join(data, "save_state"), "")[:], tmp) or_return
		return swap_in(live.ew_state, tmp)
	}
	return nil
}

// Build a new save00 from the live entries we keep plus `incoming`, then swap it in.
restore_save00 :: proc(live: Live, unlocks: bool, incoming: []Item) -> Err {
	tmp := sibling(live.save00, "mv-new")
	fresh_dir(tmp) or_return
	keep: [dynamic]Item
	for it in children(live.save00, "") {
		replaced := unlocks ? it.rel == PERSISTENT : is_run(it.rel)
		if !replaced {append(&keep, it)}
	}
	copy_items(keep[:], tmp) or_return
	copy_items(incoming, tmp) or_return
	return swap_in(live.save00, tmp)
}

Meta :: struct {
	kind:    Kind,
	created: string,
	hash:    string,
	note:    string,
}

Entry :: struct {
	name: string,
	path: string,
	meta: Meta,
}

entry_data :: proc(e: Entry) -> string {return join(e.path, DATA)}

named_dir :: proc(root: string, k: Kind) -> string {return join(root, kind_dir(k))}
recent_dir :: proc(root: string, k: Kind) -> string {return join(root, "recent", kind_dir(k))}
autosave_dir :: proc(root: string) -> string {return join(root, "autosave")}

// Set once at startup; stays UTC when the zone can't be read.
local_offset: time.Duration

now_str :: proc(stamp := false) -> string {
	t := time.time_add(time.now(), local_offset)
	y, mo, d := time.date(t)
	h, mi, s := time.clock(t)
	if stamp {return fmt.aprintf("%04d%02d%02d-%02d%02d%02d", y, int(mo), d, h, mi, s)}
	return fmt.aprintf("%04d-%02d-%02d %02d:%02d:%02d", y, int(mo), d, h, mi, s)
}

valid_name :: proc(name: string) -> bool {
	n := strings.trim_space(name)
	if n == "" || n == "." || n == ".." {return false}
	return strings.index_any(n, "/\\:*?\"<>|") < 0
}

read_entry :: proc(path: string) -> (e: Entry, ok: bool) {
	data, err := os.read_entire_file(join(path, META), context.allocator)
	if err != nil {return}
	if json.unmarshal(data, &e.meta) != nil {return}
	e.name = base_name(path)
	e.path = path
	return e, true
}

// Newest first.
list_entries :: proc(dir: string) -> [dynamic]Entry {
	out: [dynamic]Entry
	entries, e := os.read_all_directory_by_path(dir, context.allocator)
	if e != nil {return out}
	for ent in entries {
		if ent.type != .Directory || strings.contains(ent.name, ".mv-") {continue}
		if en, ok := read_entry(ent.fullpath); ok {append(&out, en)}
	}
	slice.sort_by(out[:], proc(a, b: Entry) -> bool {
		if a.meta.created != b.meta.created {return a.meta.created > b.meta.created}
		return a.name > b.name
	})
	return out
}

// Copy the live state into `dest`, replacing it only once the copy is complete.
// `check`: the game may be writing; retry until sizes and mtimes hold still.
capture :: proc(live: Live, kind: Kind, dest: string, check: bool, note: string) -> (meta: Meta, err: Err) {
	RETRIES :: 3
	tmp := sibling(dest, "mv-new")
	data := join(tmp, DATA)
	for attempt in 0 ..= RETRIES {
		fresh_dir(tmp) or_return
		items := live_items(live, kind) or_return
		before := files_of(items[:]) or_return
		cerr := copy_items(items[:], data)
		after, aerr := files_of(items[:])
		if cerr == nil && aerr == nil && (!check || fingerprints_equal(before[:], after[:])) {break}
		if attempt == RETRIES {
			os.remove_all(tmp)
			return {}, cerr != nil ? cerr : "save kept changing during copy"
		}
		time.sleep(3 * time.Second)
	}
	meta = Meta{kind, now_str(), "", note}
	meta.hash = hash_items(children(data, "")[:]) or_return
	save_json(join(tmp, META), meta) or_return
	return meta, swap_in(dest, tmp)
}

save_named :: proc(root: string, live: Live, kind: Kind, name: string, check: bool) -> (meta: Meta, err: Err) {
	n := strings.trim_space(name)
	if !valid_name(n) {return {}, fmt.aprintf("invalid name: %q", n)}
	dest := join(named_dir(root, kind), n)
	if os.exists(dest) {return {}, fmt.aprintf("a save named %q already exists", n)}
	mkdir_all(named_dir(root, kind)) or_return
	return capture(live, kind, dest, check, "")
}

// Back up the live state to Recent unless it is empty or already stored unchanged.
backup_to_recent :: proc(root: string, live: Live, kind: Kind, loaded: Loaded, limit: int) -> (msg: string, err: Err) {
	if live_is_empty(live, kind) {return "Live state empty, no backup needed", nil}
	hash := live_hash(live, kind) or_return
	for e in list_entries(named_dir(root, kind)) {
		if e.meta.hash == hash {return fmt.aprintf("Live state unchanged from %q, no backup needed", e.name), nil}
	}
	dir := recent_dir(root, kind)
	recent := list_entries(dir)
	if len(recent) > 0 && recent[0].meta.hash == hash {return "Live state already in Recent", nil}
	note := ""
	if loaded.name != "" {
		note = loaded.hash == hash ? fmt.aprintf("loaded from %s", loaded.name) : fmt.aprintf("loaded from %s, then played", loaded.name)
	}
	mkdir_all(dir) or_return
	base := now_str(stamp = true)
	stamp := base
	for i := 1; os.exists(join(dir, stamp)); i += 1 {stamp = fmt.aprintf("%s-%02d", base, i)}
	capture(live, kind, join(dir, stamp), false, note) or_return
	all := list_entries(dir)
	for old in all[min(max(limit, 1), len(all)):] {os.remove_all(old.path)}
	return fmt.aprintf("Backed up live %s to Recent (%s)", kind_label(kind), stamp), nil
}

write_autosave :: proc(root: string, live: Live, kind: Kind, check: bool) -> (meta: Meta, err: Err) {
	mkdir_all(root) or_return
	return capture(live, kind, autosave_dir(root), check, "autosave")
}
