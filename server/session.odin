// Session tokens: signed cookies with a server-verified expiry timestamp and
// multi-key verification support for secret rotation.
//
// Cookie format: hex(value) "." decimal(unix_expiry) "." hex(HMAC-SHA256(secret, prefix))
// where prefix = hex(value) "." decimal(unix_expiry).
package server

import "core:crypto/hash"
import "core:crypto/hmac"
import "core:fmt"
import "core:strings"
import "core:time"

session_set :: proc(
	res: ^Response,
	name: string,
	value: string,
	secret: string,
	max_age_seconds := 3600,
	options := Cookie_Options{},
) {
	now := time.time_to_unix(time.now())
	expiry := now + i64(max_age_seconds)

	b := strings.builder_make(context.temp_allocator)
	for i in 0..<len(value) do _write_hex_byte(&b, value[i])
	strings.write_byte(&b, '.')
	fmt.sbprintf(&b, "%d", expiry)
	prefix := strings.to_string(b)

	tag: [32]u8
	hmac.sum(hash.Algorithm.SHA256, tag[:], transmute([]u8)prefix, transmute([]u8)secret)
	strings.write_byte(&b, '.')
	for i in 0..<len(tag) do _write_hex_byte(&b, tag[i])

	opts := options
	if len(opts.path) == 0 do opts.path = "/"
	if opts.max_age == 0 do opts.max_age = max_age_seconds
	set_cookie(res, name, strings.to_string(b), opts)
}

@(private = "file")
_parse_decimal_i64 :: proc(s: string) -> (v: i64, ok: bool) {
	if len(s) == 0 do return 0, false
	v = 0
	for i in 0..<len(s) {
		c := s[i]
		if c < '0' || c > '9' do return 0, false
		v = v * 10 + i64(c - '0')
	}
	return v, true
}

// Verify against multiple secrets in order (current secret first, then previous
// secrets for rotation). Returns the first valid, unexpired payload.
session_get_any :: proc(
	req: ^Request,
	name: string,
	secrets: []string,
	allocator := context.allocator,
) -> (value: string, ok: bool) {
	if len(secrets) == 0 do return "", false
	raw := cookie_get(req, name)
	if len(raw) == 0 do return "", false
	dot1 := -1
	dot2 := -1
	for i in 0..<len(raw) {
		if raw[i] == '.' {
			if dot1 < 0 {
				dot1 = i
			} else if dot2 < 0 {
				dot2 = i
				break
			}
		}
	}
	if dot1 < 0 || dot2 < 0 || dot2 + 1 >= len(raw) do return "", false
	value_hex := raw[:dot1]
	expiry_str := raw[dot1 + 1:dot2]
	tag_hex := raw[dot2 + 1:]
	prefix := raw[:dot2]
	if len(value_hex) % 2 != 0 || len(tag_hex) != 64 do return "", false

	expiry, exp_ok := _parse_decimal_i64(expiry_str)
	if !exp_ok do return "", false
	now := time.time_to_unix(time.now())
	if expiry < now do return "", false

	tag: [32]u8
	for i in 0..<32 {
		hi := _hex_digit(tag_hex[i * 2])
		lo := _hex_digit(tag_hex[i * 2 + 1])
		if hi < 0 || lo < 0 do return "", false
		tag[i] = u8(hi * 16 + lo)
	}

	valid := false
	for secret in secrets {
		if hmac.verify(hash.Algorithm.SHA256, tag[:], transmute([]u8)prefix, transmute([]u8)secret) {
			valid = true
			break
		}
	}
	if !valid do return "", false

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
	return string(raw_value), true
}

session_clear :: proc(res: ^Response, name: string, options := Cookie_Options{}) {
	cookie_clear(res, name, options)
}

session_get :: proc(
	req: ^Request,
	name: string,
	secret: string,
	allocator := context.allocator,
) -> (value: string, ok: bool) {
	secrets := [1]string{secret}
	return session_get_any(req, name, secrets[:], allocator)
}
