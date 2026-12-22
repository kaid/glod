package tests

import "core:testing"
import hg "../core"

Binary_User :: struct {
	id:     i64,
	active: bool,
	name:   string,
	score:  i32,
	ratio:  f64,
	tags:   []string,
	flags:  [2]bool,
}

@(test)
test_binary_rtti_struct_roundtrip :: proc(t: ^testing.T) {
	user := Binary_User{
		id        = -42,
		active    = true,
		name      = "alice",
		score     = 123456,
		ratio     = 1.5,
		tags      = []string{"odin", "wasm"},
		flags     = [2]bool{true, false},
	}

	w := hg.writer_init()
	defer hg.writer_destroy(&w)
	expect_true(t, hg.encode_typed(&w, &user))

	// Cross-target integers are always 8 bytes: id(8) + active(1) + name(4+5)
	// + score(8) + ratio(8) + tags(4 + (4+4)+(4+4)) + flags(2) = 64 bytes.
	testing.expect_value(t, len(hg.writer_bytes(&w)), 56)

	got: Binary_User
	r := hg.reader_init(hg.writer_bytes(&w))
	expect_true(t, hg.decode_typed(&r, &got))
	testing.expect_value(t, hg.reader_remaining(&r), 0)

	testing.expect_value(t, got.id, i64(-42))
	testing.expect_value(t, got.active, true)
	testing.expect_value(t, got.name, "alice")
	testing.expect_value(t, got.score, i32(123456))
	testing.expect_value(t, got.ratio, f64(1.5))
	testing.expect_value(t, len(got.tags), 2)
	testing.expect_value(t, got.tags[0], "odin")
	testing.expect_value(t, got.tags[1], "wasm")
	testing.expect_value(t, got.flags[0], true)
	testing.expect_value(t, got.flags[1], false)

	// Free recursively allocated strings/slice.
	for tag in got.tags do delete(tag)
	delete(got.tags)
	delete(got.name)
}

Binary_Enum :: enum u8 { A, B, C }

Binary_Small :: struct {
	enum_value: Binary_Enum,
	small_int:  i8,
	unsigned:   u16,
}

@(test)
test_binary_rtti_enum_and_integer_normalization :: proc(t: ^testing.T) {
	s := Binary_Small{enum_value = .C, small_int = -5, unsigned = 65535}
	w := hg.writer_init()
	defer hg.writer_destroy(&w)
	expect_true(t, hg.encode_typed(&w, &s))
	// every integer/enum is encoded as 8 bytes
	testing.expect_value(t, len(hg.writer_bytes(&w)), 24)

	got: Binary_Small
	r := hg.reader_init(hg.writer_bytes(&w))
	expect_true(t, hg.decode_typed(&r, &got))
	testing.expect_value(t, got.enum_value, Binary_Enum.C)
	testing.expect_value(t, got.small_int, i8(-5))
	testing.expect_value(t, got.unsigned, u16(65535))
}

@(test)
test_binary_rtti_rejects_unsupported_and_truncated :: proc(t: ^testing.T) {
	target: int = 7
	p: ^int = &target
	w := hg.writer_init()
	defer hg.writer_destroy(&w)
	// pointers are not serializable
	expect_true(t, !hg.encode_typed(&w, &p))

	u: int = 9
	expect_true(t, hg.encode_typed(&w, &u))
	// truncated read fails
	short := hg.writer_bytes(&w)[:3]
	r := hg.reader_init(short)
	got: int
	expect_true(t, !hg.decode_typed(&r, &got))
}
