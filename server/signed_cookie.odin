// HMAC-SHA256 signed cookies (tamper-evident stateless values).
package server

import "core:crypto/hash"
import "core:crypto/hmac"
import "core:strings"

@(private = "file")
_hex_digit :: proc(c: u8) -> int {
	if c >= '0' && c <= '9' do return int(c - '0')
	if c >= 'a' && c <= 'f' do return int(c - 'a') + 10
	if c >= 'A' && c <= 'F' do return int(c - 'A') + 10
	return -1
}

@(private = "file")
_write_hex_byte :: proc(b: ^strings.Builder, v: u8) {
	hex := [16]u8{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'}
	strings.write_byte(b, hex[v >> 4])
	strings.write_byte(b, hex[v & 0x0f])
}

// Sign `value` and store it as a cookie: hex(value) "." hex(HMAC-SHA256(secret, value)).
cookie_set_signed :: proc(
	res: ^Response,
	name: string,
	value: string,
	secret: string,
	options := Cookie_Options{},
) {
	tag: [32]u8
	hmac.sum(hash.Algorithm.SHA256, tag[:], transmute([]u8)value, transmute([]u8)secret)
	b := strings.builder_make(context.temp_allocator)
	for i in 0..<len(value) do _write_hex_byte(&b, value[i])
	strings.write_byte(&b, '.')
	for i in 0..<len(tag) do _write_hex_byte(&b, tag[i])
	set_cookie(res, name, strings.to_string(b), options)
}

// Verify and decode a signed cookie. Returns ("", false) if missing/invalid.
cookie_get_signed :: proc(
	req: ^Request,
	name: string,
	secret: string,
	allocator := context.allocator,
) -> (value: string, ok: bool) {
	raw := cookie_get(req, name)
	if len(raw) == 0 do return "", false
	dot := -1
	for i in 0..<len(raw) {
		if raw[i] == '.' {
			dot = i
			break
		}
	}
	if dot <= 0 || dot + 1 >= len(raw) do return "", false
	value_hex := raw[:dot]
	tag_hex := raw[dot + 1:]
	if len(value_hex) % 2 != 0 || len(tag_hex) != 64 do return "", false

	tag: [32]u8
	for i in 0..<32 {
		hi := _hex_digit(tag_hex[i * 2])
		lo := _hex_digit(tag_hex[i * 2 + 1])
		if hi < 0 || lo < 0 do return "", false
		tag[i] = u8(hi * 16 + lo)
	}
	raw_value := make([]u8, len(value_hex) / 2, allocator)
	for i in 0..<len(raw_value) {
		hi := _hex_digit(value_hex[i * 2])
		lo := _hex_digit(value_hex[i * 2 + 1])
		if hi < 0 || lo < 0 {
			delete(raw_value, allocator)
			return "", false
		}
		raw_value[i] = u8(hi * 16 + lo)
	}
	if !hmac.verify(hash.Algorithm.SHA256, tag[:], raw_value, transmute([]u8)secret) {
		delete(raw_value, allocator)
		return "", false
	}
	return string(raw_value), true
}
