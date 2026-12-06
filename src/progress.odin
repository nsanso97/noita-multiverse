package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"

// What persistent/ of a stored run holds that is worth showing. Read on the detail worker.
Progress_Info :: struct {
	present:      bool, // entry has a persistent/ dir
	spells:       []Spell_Info, // discovered (flags/action_*)
	perks:        []Perk_Info, // discovered (flags/perk_picked_*)
	unlocked:     []Spell_Info, // gated spells whose card_unlocked_* flag exists
	spells_total: int,
	perks_total:  int,
	gated_total:  int,
	orbs:         int, // files in orbs_new/
}

read_progress :: proc(save00: string, gd: ^Game_Data, a := context.allocator) -> (u: Progress_Info) {
	scratch: virtual.Arena
	if virtual.arena_init_growing(&scratch) != nil {return}
	defer virtual.arena_destroy(&scratch)
	context.temp_allocator = virtual.arena_allocator(&scratch)
	pdir := join(save00, PERSISTENT)
	if !os.is_dir(pdir) {return}
	u.present = true
	flags: map[string]bool
	flags.allocator = context.temp_allocator
	if ents, e := os.read_all_directory_by_path(join(pdir, "flags"), context.temp_allocator); e == nil {
		for en in ents {flags[en.name] = true}
	}
	if ents, e := os.read_all_directory_by_path(join(pdir, "orbs_new"), context.temp_allocator); e == nil {
		for en in ents {
			if en.name != "steam_autocloud.vdf" && !strings.has_prefix(en.name, "DONT PLACE") {
				u.orbs += 1
			}
		}
	}
	spells := make([dynamic]Spell_Info, context.temp_allocator)
	perks := make([dynamic]Perk_Info, context.temp_allocator)
	unl := make([dynamic]Spell_Info, context.temp_allocator)
	for name in flags {
		if strings.has_prefix(name, "action_") {
			id := strings.to_upper(name[len("action_"):], context.temp_allocator)
			if gd == nil {
				append(&spells, Spell_Info{id = strings.clone(id, a), name = strings.clone(id, a), uses_remaining = -1})
			} else if _, ok := gd.spells[id]; ok {
				append(&spells, spell_of(id, gd, a))
			}
		} else if strings.has_prefix(name, "perk_picked_") {
			id := strings.to_upper(name[len("perk_picked_"):], context.temp_allocator)
			if gd == nil {
				append(&perks, read_perk(id, 1, gd, a))
			} else if _, ok := gd.perks[id]; ok {
				append(&perks, read_perk(id, 1, gd, a))
			}
		}
	}
	if gd != nil {
		u.spells_total, u.perks_total = len(gd.spells), len(gd.perks)
		for id, d in gd.spells {
			if d.flag == "" {continue}
			u.gated_total += 1
			if flags[d.flag] {append(&unl, spell_of(id, gd, a))}
		}
	}
	slice.sort_by(spells[:], proc(x, y: Spell_Info) -> bool {return x.name < y.name})
	slice.sort_by(perks[:], proc(x, y: Perk_Info) -> bool {return x.name < y.name})
	slice.sort_by(unl[:], proc(x, y: Spell_Info) -> bool {return x.name < y.name})
	u.spells = slice.clone(spells[:], a)
	u.perks = slice.clone(perks[:], a)
	u.unlocked = slice.clone(unl[:], a)
	return
}

spell_of :: proc(id: string, gd: ^Game_Data, a := context.allocator) -> Spell_Info {
	s := Spell_Info{id = strings.clone(id, a), uses_remaining = -1}
	s.name = s.id
	if d, ok := gd.spells[id]; ok {
		s.name = strings.clone(tr(gd, d.name), a)
		s.icon = strings.clone(d.sprite, a)
	}
	return s
}

// Progress under the run details: discovered spells and perks, unlocked spells, orbs.
draw_progress :: proc(app: ^App, e: ^Entry, w: i32) {
	d := detail_for(app, e)
	if !sync.atomic_load(&d.done) || !d.prog.present {return}
	u := &d.prog
	if len(u.spells) > 0 {
		section_label(fmt.tprintf("Spells discovered %d/%d", len(u.spells), u.spells_total))
		spell_grid(app, u.spells, w, "dsp")
	}
	if len(u.perks) > 0 {
		section_label(fmt.tprintf("Perks discovered %d/%d", len(u.perks), u.perks_total))
		perk_grid(u.perks, w, "dperk")
	}
	if len(u.unlocked) > 0 {
		section_label(fmt.tprintf("Spells unlocked %d/%d", len(u.unlocked), u.gated_total))
		spell_grid(app, u.unlocked, w, "usp")
	}
	section_label(fmt.tprintf("Orbs %d/?", u.orbs)) // the total isn't known
	spacer(1, 2)
}
