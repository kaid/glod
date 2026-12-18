// Schema-free binary encoding primitives for shared native/wasm payloads.
//
// Rules for cross-target payloads (native64 <-> wasm32):
//   - only fixed-width integers (u8/i32/u32/i64/u64/f32/f64) and raw bytes
//   - explicit little-endian byte order
//   - field-by-field encoding (never raw struct memcpy: padding is not stable)
//   - lengths are u32 byte counts
package core

import "base:runtime"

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

read_string_alloc :: proc(r: ^Reader, allocator := context.allocator) -> (string, bool) {
	bytes, ok := read_bytes(r)
	if !ok do return "", false
	if len(bytes) == 0 do return "", true
	buf := make([]u8, len(bytes), allocator)
	copy(buf, bytes)
	return string(buf), true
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

// --------------------------------------------------- RTTI value encoding -
//
// Encodes a value field-by-field using runtime type info:
//   - all integers -> 8-byte little-endian (sign/zero extended), so `int` is
//     cross-target safe between native64 and wasm32
//   - f32/f64 -> 4/8 raw IEEE bytes
//   - bool -> 1 byte
//   - string -> u32 length + UTF-8 bytes
//   - slice/array -> u32 count + elements
//   - struct -> fields in declaration order (no padding, no field names)
//   - enum -> underlying integer
// Pointers, maps, unions, dynamic arrays are rejected (return false).

Slice_Header :: struct {
	data: rawptr,
	len:  int,
}

encode_value :: proc(w: ^Writer, value: any) -> bool {
	return encode_ti(w, value.data, type_info_of(value.id))
}

encode_ptr :: proc(w: ^Writer, ptr: rawptr, id: typeid) -> bool {
	return encode_ti(w, ptr, type_info_of(id))
}

encode_typed :: proc(w: ^Writer, ptr: ^$T) -> bool {
	return encode_ti(w, rawptr(ptr), type_info_of(typeid_of(T)))
}

decode_ptr :: proc(r: ^Reader, ptr: rawptr, id: typeid, allocator := context.allocator) -> bool {
	return decode_ti(r, ptr, type_info_of(id), allocator)
}

decode_typed :: proc(r: ^Reader, ptr: ^$T, allocator := context.allocator) -> bool {
	return decode_ti(r, rawptr(ptr), type_info_of(typeid_of(T)), allocator)
}

encode_int_at :: proc(w: ^Writer, ptr: rawptr, size: int, signed: bool) {
	bits: u64
	if signed {
		v: i64
		switch size {
		case 1: v = i64((^i8)(ptr)^)
		case 2: v = i64((^i16)(ptr)^)
		case 4: v = i64((^i32)(ptr)^)
		case 8: v = (^i64)(ptr)^
		}
		bits = u64(v)
	} else {
		switch size {
		case 1: bits = u64((^u8)(ptr)^)
		case 2: bits = u64((^u16)(ptr)^)
		case 4: bits = u64((^u32)(ptr)^)
		case 8: bits = (^u64)(ptr)^
		}
	}
	write_u64(w, bits)
}

decode_int_at :: proc(r: ^Reader, ptr: rawptr, size: int) -> bool {
	bits, ok := read_u64(r)
	if !ok do return false
	switch size {
	case 1: (^u8)(ptr)^ = u8(bits)
	case 2: (^u16)(ptr)^ = u16(bits)
	case 4: (^u32)(ptr)^ = u32(bits)
	case 8: (^u64)(ptr)^ = bits
	}
	return true
}

encode_ti :: proc(w: ^Writer, ptr: rawptr, ti: ^runtime.Type_Info) -> bool {
	if ti == nil || ptr == nil do return false
	base := runtime.type_info_base(ti)

	#partial switch info in base.variant {
	case ^runtime.Type_Info_Integer:
		encode_int_at(w, ptr, base.size, info.signed)
		return true

	case ^runtime.Type_Info_Enum:
		return encode_ti(w, ptr, info.base)

	case ^runtime.Type_Info_Boolean:
		write_u8(w, (^bool)(ptr)^ ? 1 : 0)
		return true

	case ^runtime.Type_Info_Float:
		if base.size == 4 {
			f := (^f32)(ptr)^
			write_u32(w, transmute(u32)f)
			return true
		} else if base.size == 8 {
			f := (^f64)(ptr)^
			write_u64(w, transmute(u64)f)
			return true
		}
		return false

	case ^runtime.Type_Info_String:
		s := (^string)(ptr)^
		write_bytes(w, transmute([]u8)s)
		return true

	case ^runtime.Type_Info_Slice:
		h := (^Slice_Header)(ptr)^
		if h.len < 0 do return false
		write_u32(w, u32(h.len))
		for i in 0..<h.len {
			elem_ptr := rawptr(uintptr(h.data) + uintptr(i) * uintptr(info.elem_size))
			if !encode_ti(w, elem_ptr, info.elem) do return false
		}
		return true

	case ^runtime.Type_Info_Array:
		for i in 0..<info.count {
			elem_ptr := rawptr(uintptr(ptr) + uintptr(i) * uintptr(info.elem_size))
			if !encode_ti(w, elem_ptr, info.elem) do return false
		}
		return true

	case ^runtime.Type_Info_Struct:
		for i in 0..<int(info.field_count) {
			field_ptr := rawptr(uintptr(ptr) + uintptr(info.offsets[i]))
			if !encode_ti(w, field_ptr, info.types[i]) do return false
		}
		return true
	}
	return false
}

decode_ti :: proc(r: ^Reader, ptr: rawptr, ti: ^runtime.Type_Info, allocator := context.allocator) -> bool {
	if ti == nil || ptr == nil do return false
	base := runtime.type_info_base(ti)

	#partial switch info in base.variant {
	case ^runtime.Type_Info_Integer:
		return decode_int_at(r, ptr, base.size)

	case ^runtime.Type_Info_Enum:
		return decode_ti(r, ptr, info.base, allocator)

	case ^runtime.Type_Info_Boolean:
		b, ok := read_u8(r)
		if !ok do return false
		(^bool)(ptr)^ = b != 0
		return true

	case ^runtime.Type_Info_Float:
		if base.size == 4 {
			bits, ok := read_u32(r)
			if !ok do return false
			(^f32)(ptr)^ = transmute(f32)bits
			return true
		} else if base.size == 8 {
			bits, ok := read_u64(r)
			if !ok do return false
			(^f64)(ptr)^ = transmute(f64)bits
			return true
		}
		return false

	case ^runtime.Type_Info_String:
		bytes, ok := read_bytes(r)
		if !ok do return false
		if len(bytes) == 0 {
			(^string)(ptr)^ = ""
			return true
		}
		copy_buf := make([]u8, len(bytes), allocator)
		copy(copy_buf, bytes)
		(^string)(ptr)^ = string(copy_buf)
		return true

	case ^runtime.Type_Info_Slice:
		count, ok := read_u32(r)
		if !ok do return false
		h := (^Slice_Header)(ptr)
		if count == 0 {
			h.data = nil
			h.len = 0
			return true
		}
		total := int(count) * info.elem_size
		if total < 0 do return false
		buf := make([]u8, total, allocator)
		h.data = rawptr(raw_data(buf))
		h.len = int(count)
		for i in 0..<int(count) {
			elem_ptr := rawptr(uintptr(h.data) + uintptr(i) * uintptr(info.elem_size))
			if !decode_ti(r, elem_ptr, info.elem, allocator) do return false
		}
		return true

	case ^runtime.Type_Info_Array:
		for i in 0..<info.count {
			elem_ptr := rawptr(uintptr(ptr) + uintptr(i) * uintptr(info.elem_size))
			if !decode_ti(r, elem_ptr, info.elem, allocator) do return false
		}
		return true

	case ^runtime.Type_Info_Struct:
		for i in 0..<int(info.field_count) {
			field_ptr := rawptr(uintptr(ptr) + uintptr(info.offsets[i]))
			if !decode_ti(r, field_ptr, info.types[i], allocator) do return false
		}
		return true
	}
	return false
}
