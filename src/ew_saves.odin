package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

// Entangled Worlds state in the save model: the staged proxy save_state/, its association
// with entries by seed, the in-progress session flag and the migration of the old EW lists.

RUN_INFO :: "run_info_v2.bit"
PENDING :: "ew-pending"
PENDING_META :: "pending.json"
SESSION_FILE :: "ew-session.json"

// ew-pending/ holds save_state/ and pending.json.
Pending :: struct {
	time:       string,
	has_seed:   bool,
	ew_seed:    u64,
	state_hash: string, // content hash of the staged save_state/
}

pending_dir :: proc(root: string) -> string {return join(root, PENDING)}

read_pending :: proc(root: string) -> (p: Pending, ok: bool) {
	if !os.exists(join(pending_dir(root), SAVE_STATE)) {return}
	ok = load_json(join(pending_dir(root), PENDING_META), &p)
	return
}

// Copy the proxy's save_state/ to ew-pending/, replacing any earlier one.
stage_pending :: proc(root, ew_state: string) -> Err {
	if !os.exists(join(ew_state, RUN_INFO)) {return "no run_info_v2.bit to stage"}
	tmp := sibling(pending_dir(root), "mv-new")
	os.remove_all(tmp)
	stable_copy(children(ew_state, "")[:], join(tmp, SAVE_STATE), watch_all) or_return
	p := Pending{time = now_str()}
	p.ew_seed, p.has_seed = ew_read_seed(join(tmp, SAVE_STATE, RUN_INFO))
	p.state_hash = hash_items(children(join(tmp, SAVE_STATE), "")[:]) or_return
	if e := save_json(join(tmp, PENDING_META), p); e != nil {
		os.remove_all(tmp)
		return e
	}
	return swap_in(pending_dir(root), tmp)
}

// Put the staged state into entry `e`, replacing its save_state/, and update its meta.
// Hashes come from the staged copy before the swap; the swap is undone if the meta can't be written.
attach_state :: proc(root: string, e: Entry) -> Err {
	src := join(pending_dir(root), SAVE_STATE)
	data := entry_data(e)
	dst := join(data, SAVE_STATE)
	tmp := sibling(dst, "mv-new")
	os.remove_all(tmp)
	if err := copy_all(src, tmp); err != nil {os.remove_all(tmp); return err}
	m := e.meta
	items: [dynamic]Item
	for it in children(data, "") {if it.rel != SAVE_STATE && !strings.contains(it.rel, ".mv-") {append(&items, it)}}
	append(&items, Item{SAVE_STATE, tmp})
	hh, hr, herr := items_hashes(items[:])
	sh, serr := hash_items(children(tmp, "")[:])
	if herr != nil || serr != nil {
		os.remove_all(tmp)
		return herr != nil ? herr : serr
	}
	m.hash, m.run_hash, m.state_hash = hh, hr, sh
	m.ew_seed, _ = ew_read_seed(join(tmp, RUN_INFO))
	if err := swap_begin(dst, tmp); err != nil {os.remove_all(tmp); return err}
	if err := save_json(join(e.path, META), m); err != nil {
		if uerr := swap_undo(dst); uerr != nil {return fmt.aprintf("%s; %s", err, uerr)}
		return err
	}
	swap_commit(dst)
	return nil
}

// App start: stage the live save_state/ unless an entry or the staged state already holds it.
stage_unknown :: proc(root, ew_state: string) -> (staged: bool, err: Err) {
	if !os.exists(join(ew_state, RUN_INFO)) {return}
	h := hash_items(children(ew_state, "")[:]) or_return
	if p, ok := read_pending(root); ok && p.state_hash == h {return}
	for dir in ([]string{named_dir(root), recent_dir(root)}) {
		for e in list_entries(dir) {if e.meta.state_hash == h {return}}
	}
	stage_pending(root, ew_state) or_return
	return true, nil
}

// Attach the staged state to the newest EW entry (Recent or Saves) with its seed, then clear it.
// A staged state that matches nothing stays.
attach_pending :: proc(root: string) -> (msg: string, err: Err) {
	p, ok := read_pending(root)
	if !ok || !p.has_seed {return}
	want := ew_noita_seed(p.ew_seed)
	all: [dynamic]Entry
	append(&all, ..list_entries(named_dir(root))[:])
	append(&all, ..list_entries(recent_dir(root))[:])
	slice.sort_by(all[:], entry_newer)
	for e in all {
		if !e.meta.ew || !e.meta.has_seed || e.meta.seed != want {continue}
		note := ""
		if p.state_hash != "" && e.meta.state_hash == p.state_hash { // already attached: only a leftover pending
			note = fmt.aprintf("The Entangled Worlds state is already attached to %q", e.name)
		} else {
			attach_state(root, e) or_return
			note = fmt.aprintf("Attached the Entangled Worlds state to %q", e.name)
		}
		if re := os.remove_all(pending_dir(root)); re != nil {
			return fmt.aprintf("%s. Could not remove the staged copy: %s", note, os.error_string(re)), nil
		}
		return note, nil
	}
	return
}

// ---- session flag ----

Session :: struct {
	ew: bool,
}

load_session :: proc(root: string) -> bool {
	s: Session
	load_json(join(root, SESSION_FILE), &s)
	return s.ew
}

save_session :: proc(root: string, ew: bool) -> Err {return save_json(join(root, SESSION_FILE), Session{ew})}

// ---- load ----

// "" when loading is allowed.
load_block_reason :: proc(r: Running) -> string {
	switch {
	case r.noita && r.proxy: return "Close Noita and the proxy to load"
	case r.noita: return "Close Noita to load"
	case r.proxy: return "Close the proxy to load"
	}
	return ""
}
