// URL-encoded form parsing (application/x-www-form-urlencoded).
package core

import "core:mem"
import "core:strings"

Form_Field :: struct {
	name:  string,
	value: string,
}

Form_Data :: struct {
	fields:    [dynamic]Form_Field,
	allocator: mem.Allocator,
}

hex_digit :: proc(c: u8) -> int {
	if c >= '0' && c <= '9' do return int(c - '0')
	if c >= 'a' && c <= 'f' do return int(c - 'a') + 10
	if c >= 'A' && c <= 'F' do return int(c - 'A') + 10
	return -1
}

url_decode :: proc(s: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	i := 0
	for i < len(s) {
		c := s[i]
		if c == '+' {
			strings.write_byte(&b, ' ')
			i += 1
			continue
		}
		if c == '%' && i + 2 < len(s) {
			h1 := hex_digit(s[i + 1])
			h2 := hex_digit(s[i + 2])
			if h1 >= 0 && h2 >= 0 {
				strings.write_byte(&b, u8(h1 * 16 + h2))
				i += 3
				continue
			}
		}
		strings.write_byte(&b, c)
		i += 1
	}
	return strings.to_string(b)
}

// Parse an application/x-www-form-urlencoded body. Values are URL-decoded.
// Call form_destroy when parsing with a heap allocator and not in a request arena.
parse_form :: proc(body: []u8, allocator := context.allocator) -> Form_Data {
	fd := Form_Data{
		fields    = make([dynamic]Form_Field, allocator),
		allocator = allocator,
	}
	if len(body) == 0 do return fd
	s := string(body)
	start := 0
	for i in 0..=len(s) {
		if i == len(s) || s[i] == '&' {
			part := s[start:i]
			if len(part) > 0 {
				eq := -1
				for j in 0..<len(part) {
					if part[j] == '=' {
						eq = j
						break
					}
				}
				raw_name := eq >= 0 ? part[:eq] : part
				raw_value := eq >= 0 ? part[eq + 1:] : ""
				append(&fd.fields, Form_Field{
					name  = url_decode(raw_name, allocator),
					value = url_decode(raw_value, allocator),
				})
			}
			start = i + 1
		}
	}
	return fd
}

form_get_value :: proc(fd: Form_Data, name: string) -> string {
	for f in fd.fields {
		if f.name == name do return f.value
	}
	return ""
}

form_get_pointer :: proc(fd: ^Form_Data, name: string) -> string {
	if fd == nil do return ""
	return form_get_value(fd^, name)
}

form_get :: proc{
	form_get_pointer,
	form_get_value,
}

form_destroy :: proc(fd: ^Form_Data) {
	if fd == nil do return
	for f in fd.fields {
		delete(f.name, fd.allocator)
		delete(f.value, fd.allocator)
	}
	delete(fd.fields)
	fd^ = {}
}
