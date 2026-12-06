package main

import "core:fmt"
import clay "../vendor/clay-odin"

clay_ctx: ^clay.Context

clay_on_error :: proc "c" (e: clay.ErrorData) {
	context = {}
	fmt.eprintfln("clay: %v", string(e.errorText.chars[:e.errorText.length]))
}

// One block for Clay's whole state; lives for the process.
clay_init :: proc(w, h: f32) -> bool {
	block := make([]u8, clay.MinMemorySize(), heap)
	arena := clay.CreateArenaWithCapacityAndMemory(uint(len(block)), raw_data(block))
	clay_ctx = clay.Initialize(arena, {w, h}, {handler = clay_on_error})
	return clay_ctx != nil
}
