// Schema-free binary encoding primitives for shared native/wasm payloads.
//
// Rules for cross-target payloads (native64 <-> wasm32):
//   - only fixed-width integers (u8/i32/u32/i64/u64/f32/f64) and raw bytes
//   - explicit little-endian byte order
//   - field-by-field encoding (never raw struct memcpy: padding is not stable)
//   - lengths are u32 byte counts
package core

Writer :: struct {
	buf: [dynamic]u8,
}

Reader :: struct {
	data: []u8,
	pos:  int,
}

writer_init :: proc(allocator := context.allocator) -> Writer {
	return Writer{buf = make([dynamic]u8, allocator)}
}

writer_destroy :: proc(w: ^Writer) {
	if w == nil do return
	delete(w.buf)
	w^ = {}
}

writer_clear :: proc(w: ^Writer) {
	clear(&w.buf)
}

writer_bytes :: proc(w: ^Writer) -> []u8 {
	return w.buf[:]
}

writer_len :: proc(w: ^Writer) -> int {
	return len(w.buf)
}

append_raw :: proc(w: ^Writer, bytes: []u8) {
	append(&w.buf, ..bytes)
}

write_u8 :: proc(w: ^Writer, value: u8) {
	append(&w.buf, value)
}

write_bool :: proc(w: ^Writer, value: bool) {
	append(&w.buf, value ? u8(1) : u8(0))
}

write_u32 :: proc(w: ^Writer, value: u32) {
	v := value
	append(&w.buf, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
}

write_i32 :: proc(w: ^Writer, value: i32) {
	write_u32(w, u32(value))
}

write_u64 :: proc(w: ^Writer, value: u64) {
	v := value
	append(&w.buf,
		u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24),
		u8(v >> 32), u8(v >> 40), u8(v >> 48), u8(v >> 56),
	)
}

write_i64 :: proc(w: ^Writer, value: i64) {
	write_u64(w, u64(value))
}

// Length-prefixed blob (u32 byte length + bytes).
write_bytes :: proc(w: ^Writer, bytes: []u8) {
	write_u32(w, u32(len(bytes)))
	if len(bytes) > 0 {
		append_raw(w, bytes)
	}
}

write_string :: proc(w: ^Writer, s: string) {
	write_bytes(w, transmute([]u8)s)
}

reader_init :: proc(data: []u8) -> Reader {
	return Reader{data = data, pos = 0}
}

reader_remaining :: proc(r: ^Reader) -> int {
	if r.pos >= len(r.data) do return 0
	return len(r.data) - r.pos
}

read_raw :: proc(r: ^Reader, n: int) -> ([]u8, bool) {
	if n < 0 || r.pos < 0 || r.pos + n > len(r.data) do return nil, false
	out := r.data[r.pos : r.pos + n]
	r.pos += n
	return out, true
}

read_u8 :: proc(r: ^Reader) -> (u8, bool) {
	if r.pos < 0 || r.pos >= len(r.data) do return 0, false
	v := r.data[r.pos]
	r.pos += 1
	return v, true
}

read_bool :: proc(r: ^Reader) -> (bool, bool) {
	v, ok := read_u8(r)
	return v != 0, ok
}

read_u32 :: proc(r: ^Reader) -> (u32, bool) {
	bytes, ok := read_raw(r, 4)
	if !ok do return 0, false
	return u32(bytes[0]) | (u32(bytes[1]) << 8) | (u32(bytes[2]) << 16) | (u32(bytes[3]) << 24), true
}

read_i32 :: proc(r: ^Reader) -> (i32, bool) {
	v, ok := read_u32(r)
	return i32(v), ok
}

read_u64 :: proc(r: ^Reader) -> (u64, bool) {
	bytes, ok := read_raw(r, 8)
	if !ok do return 0, false
	return u64(bytes[0]) |
		(u64(bytes[1]) << 8) |
		(u64(bytes[2]) << 16) |
		(u64(bytes[3]) << 24) |
		(u64(bytes[4]) << 32) |
		(u64(bytes[5]) << 40) |
		(u64(bytes[6]) << 48) |
		(u64(bytes[7]) << 56),
		true
}

read_i64 :: proc(r: ^Reader) -> (i64, bool) {
	v, ok := read_u64(r)
	return i64(v), ok
}

read_bytes :: proc(r: ^Reader) -> ([]u8, bool) {
	n, ok := read_u32(r)
	if !ok do return nil, false
	return read_raw(r, int(n))
}

read_string :: proc(r: ^Reader) -> (string, bool) {
	bytes, ok := read_bytes(r)
	if !ok do return "", false
	return string(bytes), true
}

// Convenience: encode one little-endian i64 into a stack-friendly byte array.
encode_i64_le :: proc(value: i64) -> [8]u8 {
	v := u64(value)
	return [8]u8{
		u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24),
		u8(v >> 32), u8(v >> 40), u8(v >> 48), u8(v >> 56),
	}
}

decode_i64_le :: proc(bytes: []u8) -> (i64, bool) {
	if len(bytes) < 8 do return 0, false
	v := u64(bytes[0]) |
		(u64(bytes[1]) << 8) |
		(u64(bytes[2]) << 16) |
		(u64(bytes[3]) << 24) |
		(u64(bytes[4]) << 32) |
		(u64(bytes[5]) << 40) |
		(u64(bytes[6]) << 48) |
		(u64(bytes[7]) << 56)
	return i64(v), true
}
