package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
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

// A deleted run (death, "Nah. Destroy it") leaves no player.xml; a new run has none
// until its first Save & Quit, but gets the autosave marker within 3 min.
has_run :: proc(live: Live) -> bool {return os.exists(join(live.save00, "player.xml")) || mid_run(live.save00)}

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
	run:     string, // run start stamp, "" for unlocks
	mid_run: bool, // resumes via Noita's "autosave found" Restore
	pinned:  bool, // never pruned (Recent and autosaves)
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

AUTOSAVES_PER_RUN :: 8
AUTOSAVE_RUNS :: 8

Run_Group :: struct {
	run:     string,
	entries: [dynamic]Entry,
}

// Set once at startup; stays 0 (UTC) when the zone can't be read.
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
// `check`: the game may be writing; retry until the resume files hold still.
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
		if cerr == nil && aerr == nil && (!check || fingerprints_equal(resume_refs(kind, before[:])[:], resume_refs(kind, after[:])[:])) {break}
		if attempt == RETRIES {
			os.remove_all(tmp)
			return {}, cerr != nil ? cerr : "save kept changing during copy"
		}
		time.sleep(3 * time.Second)
	}
	meta = Meta{kind = kind, created = now_str(), note = note}
	meta.hash = hash_items(children(data, "")[:]) or_return
	if kind != .Unlocks {
		meta.run = run_id(run_root(data, kind))
		meta.mid_run = mid_run(run_root(data, kind))
	}
	save_json(join(tmp, META), meta) or_return
	return meta, swap_in(dest, tmp)
}

resume_refs :: proc(kind: Kind, refs: []File_Ref) -> [dynamic]File_Ref {
	out: [dynamic]File_Ref
	for r in refs {if is_resume_file(kind, r.key) {append(&out, r)}}
	return out
}

// Copy a stored entry to `dest` under a new date and note.
copy_entry :: proc(src: Entry, dest, note: string) -> (meta: Meta, err: Err) {
	tmp := sibling(dest, "mv-new")
	fresh_dir(tmp) or_return
	copy_all(entry_data(src), join(tmp, DATA)) or_return
	meta = src.meta
	meta.created = now_str()
	meta.note = note
	meta.pinned = false
	save_json(join(tmp, META), meta) or_return
	return meta, swap_in(dest, tmp)
}

// Newest autosave of the live run that holds the same Noita autosave as the live save.
matching_autosave :: proc(root: string, live: Live, kind: Kind) -> (e: Entry, ok: bool) {
	want, err := os.read_entire_file(join(live.save00, "world", AUTOSAVE_PLAYER), context.allocator)
	if err != nil {return}
	for c in list_entries(join(autosave_dir(root), run_id(live.save00))) {
		if c.meta.kind != kind {continue}
		got, gerr := os.read_entire_file(join(run_root(entry_data(c), kind), "world", AUTOSAVE_PLAYER), context.allocator)
		if gerr == nil && string(got) == string(want) {return c, true}
	}
	return
}

save_named :: proc(root: string, live: Live, kind: Kind, name: string, check: bool) -> (meta: Meta, err: Err) {
	n := strings.trim_space(name)
	if !valid_name(n) {return {}, fmt.aprintf("invalid name: %q", n)}
	dest := join(named_dir(root, kind), n)
	if os.exists(dest) {return {}, fmt.aprintf("a save named %q already exists", n)}
	mkdir_all(named_dir(root, kind)) or_return
	// Mid-run Noita can only resume from its own autosave; reuse the copy taken right after it.
	if kind != .Unlocks && mid_run(live.save00) {
		if src, ok := matching_autosave(root, live, kind); ok {
			return copy_entry(src, dest, fmt.aprintf("from autosave %s", src.meta.created))
		}
	}
	return capture(live, kind, dest, check, "")
}

RECENT_LIMIT :: 32 // unpinned entries kept per kind

// Back up the live state to Recent unless it is empty or already stored unchanged.
backup_to_recent :: proc(root: string, live: Live, kind: Kind, loaded: Loaded, limit := RECENT_LIMIT) -> (msg: string, err: Err) {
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
	stamp := unique_stamp(dir)
	capture(live, kind, join(dir, stamp), false, note) or_return
	prune_unpinned(list_entries(dir)[:], max(limit, 1))
	return fmt.aprintf("Backed up live %s to Recent (%s)", kind_label(kind), stamp), nil
}

// Remove all but the newest `keep` unpinned entries (newest first); pinned ones are kept and don't count.
prune_unpinned :: proc(entries: []Entry, keep: int) {
	n := 0
	for e in entries {
		if e.meta.pinned {continue}
		n += 1
		if n > keep {os.remove_all(e.path)}
	}
}

set_pinned :: proc(path: string, pinned: bool) -> Err {
	e, ok := read_entry(path)
	if !ok {return fmt.aprintf("cannot read %s", path)}
	e.meta.pinned = pinned
	return save_json(join(path, META), e.meta)
}

// Sorts after every existing name of the same second, even once older ones are pruned.
unique_stamp :: proc(dir: string) -> string {
	base := now_str(stamp = true)
	next := -1
	entries, _ := os.read_all_directory_by_path(dir, context.allocator)
	for e in entries {
		if e.name == base {
			next = max(next, 1)
		} else if strings.has_prefix(e.name, base) && len(e.name) > len(base) + 1 {
			n, _ := strconv.parse_int(e.name[len(base) + 1:])
			next = max(next, n + 1)
		}
	}
	return next < 0 ? base : fmt.aprintf("%s-%02d", base, next)
}

// Copy the live run into its run's autosave group, unless unchanged; then prune.
write_autosave :: proc(root: string, live: Live, kind: Kind, check: bool, note: string) -> (msg: string, err: Err) {
	if !has_run(live) {return "Autosave skipped: no run in save00", nil}
	run := run_id(live.save00)
	group := join(autosave_dir(root), run)
	hash := live_hash(live, kind) or_return
	if prev := list_entries(group); len(prev) > 0 && prev[0].meta.hash == hash {return "Autosave skipped: run unchanged", nil}
	mkdir_all(group) or_return
	capture(live, kind, join(group, unique_stamp(group)), check, note) or_return
	prune_autosaves(root)
	return fmt.aprintf("Autosaved %s (run %s)%s", kind_label(kind), pretty_run_id(run), note == "" ? "" : fmt.aprintf(", %s", note)), nil
}

// Newest run first.
list_autosaves :: proc(root: string) -> [dynamic]Run_Group {
	out: [dynamic]Run_Group
	dirs, e := os.read_all_directory_by_path(autosave_dir(root), context.allocator)
	if e != nil {return out}
	for d in dirs {
		if d.type != .Directory || strings.contains(d.name, ".mv-") {continue}
		if en := list_entries(d.fullpath); len(en) > 0 {append(&out, Run_Group{d.name, en})}
	}
	slice.sort_by(out[:], proc(a, b: Run_Group) -> bool {return a.entries[0].meta.created > b.entries[0].meta.created})
	return out
}

prune_autosaves :: proc(root: string) {
	for g, i in list_autosaves(root) {
		prune_unpinned(g.entries[:], i >= AUTOSAVE_RUNS ? 0 : AUTOSAVES_PER_RUN)
		if i >= AUTOSAVE_RUNS && !slice.any_of_proc(g.entries[:], proc(e: Entry) -> bool {return e.meta.pinned}) {
			os.remove_all(join(autosave_dir(root), g.run))
		}
	}
}
