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
SAVE_STATE :: "save_state"
LOADED_KEY :: "runs" // state.json key of the last loaded save

// Where the live game state is.
Live :: struct {
	save00:   string,
	ew_state: string, // "" when unknown
}

// Top-level entries that belong to the run: all but progress (persistent/), stats and save_state/.
is_run :: proc(name: string) -> bool {return name != PERSISTENT && name != STATS && name != SAVE_STATE}

run_items :: proc(live: Live, prefix: string) -> [dynamic]Item {
	out: [dynamic]Item
	for it in children(live.save00, "") {
		if is_run(it.rel) {
			append(&out, Item{prefix == "" ? it.rel : join(prefix, it.rel), it.src})
		}
	}
	return out
}

// The run plus persistent/ (progress), never stats/. `state`: also the proxy's save_state/ when it has files.
live_items :: proc(live: Live, state: bool) -> (items: [dynamic]Item, err: Err) {
	items = run_items(live, "")
	if p := join(live.save00, PERSISTENT); os.exists(p) {append(&items, Item{PERSISTENT, p})}
	if state && live_has_state(live) {append(&items, Item{SAVE_STATE, live.ew_state})}
	return
}

live_has_state :: proc(live: Live) -> bool {return live.ew_state != "" && len(children(live.ew_state, "")) > 0}

// A deleted run (death, "Nah. Destroy it") leaves no player.xml; a new run has none
// until its first Save & Quit, but gets the autosave marker within 3 min.
has_run :: proc(live: Live) -> bool {return os.exists(join(live.save00, "player.xml")) || mid_run(live.save00)}

// Anything worth a backup: a run, progress, or (with `state`) save_state/ files.
has_content :: proc(live: Live, state: bool) -> bool {
	return has_run(live) || len(children(join(live.save00, PERSISTENT), "")) > 0 || (state && live_has_state(live))
}

live_hash :: proc(live: Live, state: bool) -> (hash: string, err: Err) {
	items := live_items(live, state) or_return
	return hash_items(items[:])
}

// Write `data` (a stored save's data dir) into the live state: the run, and save_state/ if the entry
// has one, else an empty live save_state/. A run load keeps the live persistent/.
// Both copies are built first; save_state/ is swapped first and put back if the run swap fails.
restore :: proc(live: Live, data: string) -> Err {
	has := os.exists(join(data, SAVE_STATE))
	if has && live.ew_state == "" {return "Entangled Worlds save_state path not set"}
	incoming: [dynamic]Item
	for it in children(data, "") {if is_run(it.rel) {append(&incoming, it)}}
	tmp00 := prepare_save00(live, false, incoming[:]) or_return
	with_state := live.ew_state != "" && (has || os.exists(live.ew_state))
	tmp_state := ""
	if with_state {
		tmp_state = sibling(live.ew_state, "mv-new")
		err := fresh_dir(tmp_state)
		if err == nil && has {err = copy_items(children(join(data, SAVE_STATE), "")[:], tmp_state)}
		if err == nil {err = mkdir_all(dir_of(live.ew_state))}
		if err == nil {err = swap_begin(live.ew_state, tmp_state)}
		if err != nil {
			os.remove_all(tmp00)
			os.remove_all(tmp_state)
			return err
		}
	}
	if err := swap_in(live.save00, tmp00); err != nil {
		os.remove_all(tmp00)
		if with_state {
			if uerr := swap_undo(live.ew_state); uerr != nil {
				return fmt.aprintf("%s; and the previous save_state/ could not be put back (%s): it is at %s", err, uerr, sibling(live.ew_state, "mv-old"))
			}
		}
		return err
	}
	if with_state {swap_commit(live.ew_state)}
	return nil
}

// Swap in only persistent/ from a stored run; the live run stays.
restore_progress :: proc(live: Live, data: string) -> Err {
	return restore_save00(live, true, {Item{PERSISTENT, join(data, PERSISTENT)}})
}

has_progress :: proc(e: Entry) -> bool {return os.exists(join(entry_data(e), PERSISTENT))}

// Build a new save00 from the live entries we keep plus `incoming`, then swap it in.
restore_save00 :: proc(live: Live, progress: bool, incoming: []Item) -> Err {
	tmp := prepare_save00(live, progress, incoming) or_return
	if e := swap_in(live.save00, tmp); e != nil {
		os.remove_all(tmp)
		return e
	}
	return nil
}

// The new save00 beside the live one, not yet swapped in. Removed again on error.
prepare_save00 :: proc(live: Live, progress: bool, incoming: []Item) -> (tmp: string, err: Err) {
	tmp = sibling(live.save00, "mv-new")
	fresh_dir(tmp) or_return
	keep: [dynamic]Item
	for it in children(live.save00, "") {
		replaced := progress ? it.rel == PERSISTENT : is_run(it.rel)
		if !replaced {append(&keep, it)}
	}
	if e := copy_items(keep[:], tmp); e != nil {os.remove_all(tmp); return "", e}
	if e := copy_items(incoming, tmp); e != nil {os.remove_all(tmp); return "", e}
	return tmp, nil
}

Meta :: struct {
	created:  string, // local time, for display
	created_unix: i64, // UTC seconds, for ordering; 0 in old entries
	hash:     string, // run + progress + save_state/
	run_hash: string, // run + progress; "" in old entries (then hash)
	note:     string,
	run:      string, // run start stamp
	mid_run:  bool, // resumes via Noita's "autosave found" Restore
	ew:       bool, // from an EW session
	seed:     u32, // Noita world seed, valid if has_seed
	has_seed: bool,
	ew_seed:  u64, // seed in the attached save_state/ (debugging)
	state_hash: string, // content hash of the attached save_state/
}

Entry :: struct {
	name: string,
	path: string,
	meta: Meta,
}

entry_data :: proc(e: Entry) -> string {return join(e.path, DATA)}

has_state :: proc(e: Entry) -> bool {return os.exists(join(entry_data(e), SAVE_STATE))}

// What dedupe compares: the full hash when save_state/ counts, else run + progress.
entry_key :: proc(m: Meta, state: bool) -> string {return state || m.run_hash == "" ? m.hash : m.run_hash}

named_dir :: proc(root: string) -> string {return join(root, "runs")}
recent_dir :: proc(root: string) -> string {return join(root, "recent")}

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
	slice.sort_by(out[:], entry_newer)
	return out
}

// UTC seconds of an entry; old metas without `created_unix` parse the local `created`.
entry_time :: proc(m: Meta) -> i64 {
	if m.created_unix != 0 {return m.created_unix}
	t, ok := parse_created(m.created)
	if !ok {return 0}
	return time.to_unix_seconds(t) - i64(local_offset / time.Second)
}

entry_newer :: proc(a, b: Entry) -> bool {
	ta, tb := entry_time(a.meta), entry_time(b.meta)
	if ta != tb {return ta > tb}
	return a.name > b.name
}

RETRIES :: 3

// Copy `items` into `dst`, replacing it. With `watch`, retry until the files it selects hold still.
stable_copy :: proc(items: []Item, dst: string, watch: proc(key: string) -> bool) -> Err {
	pick :: proc(refs: []File_Ref, watch: proc(key: string) -> bool) -> [dynamic]File_Ref {
		out: [dynamic]File_Ref
		for r in refs {if watch(r.key) {append(&out, r)}}
		return out
	}
	for attempt in 0 ..= RETRIES {
		fresh_dir(dst) or_return
		before := files_of(items) or_return
		cerr := copy_items(items, dst)
		after, aerr := files_of(items)
		if cerr == nil && aerr == nil && (watch == nil || fingerprints_equal(pick(before[:], watch)[:], pick(after[:], watch)[:])) {return nil}
		if attempt == RETRIES {
			os.remove_all(dst)
			return cerr != nil ? cerr : aerr != nil ? aerr : "save kept changing during copy"
		}
		time.sleep(3 * time.Second)
	}
	return nil
}

watch_all :: proc(key: string) -> bool {return true}

// Noita's world seed from the run's stats file (kept in the live stats/, not in entries).
read_world_seed :: proc(save00, run: string) -> (seed: u32, ok: bool) {
	if run == "unknown" {return}
	d, e := os.read_entire_file(join(save00, STATS, "sessions", strings.concatenate({run, "_stats.xml"})), context.temp_allocator)
	if e != nil {return}
	sr := xml_parse(string(d))
	if sr == nil {return}
	st := xchild(sr, "stats")
	if st == nil {return}
	v, vok := strconv.parse_u64(xa(st, "world_seed"))
	if !vok || v == 0 || v > u64(max(u32)) {return}
	return u32(v), true
}

// Hashes of an entry's data: with save_state/, and run + progress alone.
data_hashes :: proc(data: string) -> (hash, run_hash: string, err: Err) {
	all := children(data, "")
	return items_hashes(all[:])
}

// As data_hashes for the top-level items of an entry's data dir.
items_hashes :: proc(all: []Item) -> (hash, run_hash: string, err: Err) {
	hash = hash_items(all) or_return
	run: [dynamic]Item
	for it in all {if it.rel != SAVE_STATE {append(&run, it)}}
	run_hash = len(run) == len(all) ? hash : hash_items(run[:]) or_return
	return
}

// Copy the live state into `dest`, replacing it only once the copy is complete.
// `check`: the game may be writing; retry until the resume files hold still.
// `state`: include the live save_state/ (a load's backup); a Save & Quit copy never does.
capture :: proc(live: Live, dest: string, check: bool, note: string, ew := false, state := false) -> (meta: Meta, err: Err) {
	tmp := sibling(dest, "mv-new")
	data := join(tmp, DATA)
	items := live_items(live, state) or_return
	if e := stable_copy(items[:], data, check ? is_resume_file : nil); e != nil {
		os.remove_all(tmp)
		return {}, e
	}
	meta = Meta{created = now_str(), created_unix = time.to_unix_seconds(time.now()), note = note}
	meta.hash, meta.run_hash = data_hashes(data) or_return
	meta.run = run_id(data)
	meta.mid_run = mid_run(data)
	meta.seed, meta.has_seed = read_world_seed(live.save00, meta.run)
	if os.exists(join(data, SAVE_STATE)) {
		meta.ew = true
		meta.ew_seed, _ = ew_read_seed(join(data, SAVE_STATE, RUN_INFO))
		meta.state_hash = hash_items(children(join(data, SAVE_STATE), "")[:]) or_return
	}
	meta.ew ||= ew
	save_json(join(tmp, META), meta) or_return
	return meta, swap_in(dest, tmp)
}

// Move a Recent entry into the named saves under `name`.
save_from_recent :: proc(root: string, e: Entry, name: string) -> Err {
	n := strings.trim_space(name)
	if !valid_name(n) {return fmt.aprintf("invalid name: %q", n)}
	dest := join(named_dir(root), n)
	if os.exists(dest) {return fmt.aprintf("a save named %q already exists", n)}
	mkdir_all(named_dir(root)) or_return
	if er := os.rename(e.path, dest); er != nil {return os_err("rename", e.path, er)}
	return nil
}

RECENT_LIMIT :: 32 // entries kept

// Name of a stored entry whose key is `key`: any in Saves, and in Recent the newest (all with `recent_all`), not `skip`.
stored_dup :: proc(root, key: string, state, recent_all: bool, skip := "") -> (name: string, found: bool) {
	for e in list_entries(named_dir(root)) {
		if entry_key(e.meta, state) == key {return e.name, true}
	}
	n := 0
	for e in list_entries(recent_dir(root)) {
		if e.name == skip {continue}
		if !recent_all && n > 0 {break}
		n += 1
		if entry_key(e.meta, state) == key {return e.name, true}
	}
	return
}

// Back up the live state to Recent unless it is empty or already stored unchanged.
// `ew`: the session was EW. `state`: a load's backup, which includes the live save_state/ if it has files.
// `check`: the game may be writing (Save & Quit): the copy is verified, and the dedupe uses its hash.
backup_to_recent :: proc(root: string, live: Live, loaded: Loaded, limit := RECENT_LIMIT, label := "", ew := false, state := false, check := false) -> (msg: string, err: Err) {
	if !has_content(live, state) {return "Live state empty, no backup needed", nil}
	with := state && live_has_state(live)
	hash := live_hash(live, with) or_return
	for e in list_entries(named_dir(root)) {
		if entry_key(e.meta, with) == hash {return fmt.aprintf("Live state unchanged from %q, no backup needed", e.name), nil}
	}
	dir := recent_dir(root)
	recent := list_entries(dir)
	if len(recent) > 0 && entry_key(recent[0].meta, with) == hash {return "Live state already in Recent", nil}
	note := label
	if loaded.name != "" {
		note = loaded.hash == hash ? fmt.aprintf("loaded from %s", loaded.name) : fmt.aprintf("loaded from %s, then played", loaded.name)
	}
	mkdir_all(dir) or_return
	stamp := unique_stamp(dir)
	dest := join(dir, stamp)
	meta := capture(live, dest, check, note, ew, with) or_return
	if check && entry_key(meta, with) != hash { // the live files moved on after hashing: judge the verified copy
		if name, dup := stored_dup(root, entry_key(meta, with), with, false, stamp); dup {
			os.remove_all(dest)
			return fmt.aprintf("Live state unchanged from %q, no backup needed", name), nil
		}
	}
	prune_recent(list_entries(dir)[:], max(limit, 1))
	return fmt.aprintf("Backed up live run to Recent (%s)", stamp), nil
}

// On app start: copy a clean Save & Quit run (not mid-run) that no stored entry holds yet to Recent.
found_on_start :: proc(root: string, live: Live, ew := false) -> (msg: string, err: Err) {
	if !os.exists(join(live.save00, "player.xml")) || mid_run(live.save00) {return "Start check: no clean run in save00", nil}
	hash := live_hash(live, false) or_return
	if name, dup := stored_dup(root, hash, false, true); dup {return fmt.aprintf("Start check: live run already stored as %q", name), nil}
	dir := recent_dir(root)
	mkdir_all(dir) or_return
	stamp := unique_stamp(dir)
	dest := join(dir, stamp)
	meta := capture(live, dest, true, "", ew) or_return
	if entry_key(meta, false) != hash { // verified copy differs from what was hashed
		if name, dup := stored_dup(root, entry_key(meta, false), false, true, stamp); dup {
			os.remove_all(dest)
			return fmt.aprintf("Start check: live run already stored as %q", name), nil
		}
	}
	prune_recent(list_entries(dir)[:], RECENT_LIMIT)
	return fmt.aprintf("Found a run on start, copied to Recent (%s)", stamp), nil
}

// Remove all but the newest `keep` entries (newest first).
prune_recent :: proc(entries: []Entry, keep: int) {
	for e, i in entries {if i >= keep {os.remove_all(e.path)}}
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
