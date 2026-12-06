package main

import "core:testing"

@(test)
test_fld_edit :: proc(t: ^testing.T) {
	f: Field
	field_set(&f, "héllo")
	testing.expect_value(t, f.caret, f.len)
	fld_apply(&f, "!", {})
	testing.expect_value(t, field_str(&f), "héllo!")
	for _ in 0 ..< 4 {fld_apply(&f, "", {.Left})}
	fld_apply(&f, "", {.Backspace}) // removes 'é'
	testing.expect_value(t, field_str(&f), "hllo!")
	fld_apply(&f, "X\x01", {}) // control bytes: dropped
	testing.expect_value(t, field_str(&f), "hllo!")
	fld_apply(&f, "", {.Home})
	fld_apply(&f, "", {.Delete})
	testing.expect_value(t, field_str(&f), "llo!")
	fld_apply(&f, "", {.End})
	fld_apply(&f, "ab", {})
	testing.expect_value(t, field_str(&f), "llo!ab")
	for _ in 0 ..< 3 {fld_apply(&f, "", {.Backspace})}
	testing.expect_value(t, field_str(&f), "llo")
}

@(test)
test_fld_full :: proc(t: ^testing.T) {
	f: Field
	f.len, f.caret = len(f.buf), len(f.buf)
	testing.expect(t, !fld_insert(&f, "x"))
	f.len, f.caret = 0, 0
	f.caret = 5 // stale caret is clamped
	testing.expect(t, !fld_backspace(&f))
	testing.expect_value(t, f.caret, 0)
}

@(test)
test_tip_place :: proc(t: ^testing.T) {
	// beside the cursor
	testing.expect_value(t, tip_place({}, {50, 30}, {100, 100}, 660, 460), [2]i32{110, 114})
	// flips left / up at the edges
	testing.expect_value(t, tip_place({}, {50, 30}, {640, 440}, 660, 460), [2]i32{586, 406})
	// clamps to the margin
	testing.expect_value(t, tip_place({}, {500, 30}, {5, 5}, 660, 460), [2]i32{15, 19})
	// beside an anchor, vertically centred; flips left when it doesn't fit
	testing.expect_value(t, tip_place({100, 100, 20, 10}, {40, 30}, {0, 0}, 660, 460), [2]i32{126, 90})
	testing.expect_value(t, tip_place({600, 100, 40, 10}, {40, 30}, {0, 0}, 660, 460), [2]i32{554, 90})
	// unknown size (first frame) never flips
	testing.expect_value(t, tip_place({}, {0, 0}, {100, 100}, 660, 460), [2]i32{110, 114})
}

@(test)
test_field_scroll :: proc(t: ^testing.T) {
	testing.expect_value(t, field_scroll(10, 100), 0)
	testing.expect_value(t, field_scroll(100, 100), 100 + 1 + 2 * INPUT_PAD - 100)
}

@(test)
test_snap_clip :: proc(t: ^testing.T) {
	testing.expect_value(t, snapu(3.5), 3) // odd centring matches integer division
	testing.expect_value(t, snapu(4.99999), 5)
	testing.expect_value(t, clip_intersect({0, 0, 10, 10}, {5, 5, 10, 10}), Rect{5, 5, 5, 5})
	testing.expect_value(t, clip_intersect({0, 0, 4, 4}, {10, 10, 5, 5}), Rect{10, 10, 0, 0})
}

@(test)
test_paint_table :: proc(t: ^testing.T) {
	paints_reset()
	a := paint_add({kind = .Outline})
	testing.expect(t, a != nil)
	for _ in 0 ..< PAINT_MAX {paint_add({kind = .Outline})}
	testing.expect(t, paint_add({kind = .Outline}) == nil) // full: dropped, not a crash
	paints_reset()
	testing.expect_value(t, paint_n, 0)
}

@(test)
test_field_set_never_cuts :: proc(t: ^testing.T) {
	f: Field
	testing.expect(t, field_set(&f, "abc"))
	long := make([]u8, len(f.buf) + 1, context.temp_allocator)
	for &b in long {b = 'x'}
	testing.expect(t, !field_set(&f, string(long)))
	testing.expect_value(t, field_str(&f), "abc") // unchanged
	testing.expect(t, field_set(&f, string(long[:len(f.buf)])))
	testing.expect_value(t, f.len, len(f.buf))
}
