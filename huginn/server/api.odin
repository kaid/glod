// Response helpers, redirects, and cookies for server endpoints (API routes).
// Headers are allocated with the current allocator; inside a request handler
// that is the request-scoped arena, which stays alive until serialization.
package server

import "core:fmt"
import "core:strings"

@(private = "file")
_header_part_safe :: proc(s: string) -> string {
	needs := false
	for i in 0..<len(s) {
		if s[i] == '\r' || s[i] == '\n' do needs = true
	}
	if !needs do return s
	b := strings.builder_make()
	for i in 0..<len(s) {
		if s[i] == '\r' || s[i] == '\n' {
			strings.write_byte(&b, ' ')
		} else {
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

// Set (or replace) a response header by case-insensitive name.
// CR/LF are neutralized so user-derived values cannot inject headers.
set_header :: proc(res: ^Response, name, value: string) {
	name_safe := _header_part_safe(name)
	value_safe := _header_part_safe(value)
	// Work on a fresh copy: res.headers may alias a caller-owned/static array.
	next := make([]Header, len(res.headers) + 1)
	copy(next, res.headers)
	for i in 0..<len(res.headers) {
		if eq_ignore_case(next[i].name, name_safe) {
			next[i].value = value_safe
			res.headers = next[:len(res.headers)]
			return
		}
	}
	next[len(res.headers)] = Header{name = name_safe, value = value_safe}
	res.headers = next
}

// Append a response header, allowing repeated names (e.g. Set-Cookie).
add_header :: proc(res: ^Response, name, value: string) {
	name_safe := _header_part_safe(name)
	value_safe := _header_part_safe(value)
	next := make([]Header, len(res.headers) + 1)
	copy(next, res.headers)
	next[len(res.headers)] = Header{name = name_safe, value = value_safe}
	res.headers = next
}

respond_text :: proc(
	res: ^Response,
	status: int,
	body: string,
	content_type := "text/plain; charset=utf-8",
) {
	set_header(res, "Content-Type", content_type)
	res.status = status
	res.body = transmute([]u8)body
}

respond_json :: proc(res: ^Response, status: int, body: string) {
	respond_text(res, status, body, "application/json; charset=utf-8")
}

respond_redirect :: proc(res: ^Response, location: string, status := 303) {
	set_header(res, "Location", location)
	res.status = status
	res.body = nil
}

Cookie_Options :: struct {
	path:      string, // empty defaults to "/"
	max_age:   int,    // 0 omits Max-Age
	http_only: bool,
	secure:    bool,
	same_site: string, // e.g. "Lax", "Strict", "None"
}

set_cookie :: proc(res: ^Response, name, value: string, options := Cookie_Options{}) {
	b := strings.builder_make()
	strings.write_string(&b, name)
	strings.write_byte(&b, '=')
	strings.write_string(&b, value)
	path := len(options.path) > 0 ? options.path : "/"
	strings.write_string(&b, "; Path=")
	strings.write_string(&b, path)
	if options.max_age != 0 {
		fmt.sbprintf(&b, "; Max-Age=%d", options.max_age)
	}
	if options.http_only do strings.write_string(&b, "; HttpOnly")
	if options.secure do strings.write_string(&b, "; Secure")
	if len(options.same_site) > 0 {
		strings.write_string(&b, "; SameSite=")
		strings.write_string(&b, options.same_site)
	}
	add_header(res, "Set-Cookie", strings.to_string(b))
}

// Emit an expired Set-Cookie to remove the cookie from the browser.
cookie_clear :: proc(res: ^Response, name: string, options := Cookie_Options{}) {
	b := strings.builder_make()
	strings.write_string(&b, name)
	strings.write_byte(&b, '=')
	path := len(options.path) > 0 ? options.path : "/"
	strings.write_string(&b, "; Path=")
	strings.write_string(&b, path)
	strings.write_string(&b, "; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT")
	if options.http_only do strings.write_string(&b, "; HttpOnly")
	if options.secure do strings.write_string(&b, "; Secure")
	if len(options.same_site) > 0 {
		strings.write_string(&b, "; SameSite=")
		strings.write_string(&b, options.same_site)
	}
	add_header(res, "Set-Cookie", strings.to_string(b))
}

cookie_trim :: proc(s: string) -> string {
	lo, hi := 0, len(s)
	for lo < hi && (s[lo] == ' ' || s[lo] == '\t') do lo += 1
	for hi > lo && (s[hi - 1] == ' ' || s[hi - 1] == '\t') do hi -= 1
	return s[lo:hi]
}

cookie_get :: proc(req: ^Request, name: string) -> string {
	if req == nil do return ""
	raw, ok := header_get(req.headers, "Cookie")
	if !ok do return ""
	i := 0
	for i < len(raw) {
		for i < len(raw) && (raw[i] == ';' || raw[i] == ' ' || raw[i] == '\t') do i += 1
		if i >= len(raw) do break
		name_start := i
		for i < len(raw) && raw[i] != '=' && raw[i] != ';' do i += 1
		part_name := cookie_trim(raw[name_start:i])
		if i < len(raw) && raw[i] == '=' {
			i += 1
			val_start := i
			for i < len(raw) && raw[i] != ';' do i += 1
			if part_name == name {
				return cookie_trim(raw[val_start:i])
			}
		}
		for i < len(raw) && raw[i] != ';' do i += 1
	}
	return ""
}
