// Server-side route load request (SvelteKit/SolidStart style `load`).
package core

import "core:strings"

Param :: struct {
	name:  string,
	value: string,
}

Load_Request :: struct {
	path:   string,
	params: []Param,
	query:  string,
	locals: map[string]string,
}

load_param :: proc(req: ^Load_Request, name: string) -> string {
	if req == nil do return ""
	for p in req.params {
		if p.name == name do return p.value
	}
	return ""
}

load_local :: proc(req: ^Load_Request, name: string) -> string {
	if req == nil do return ""
	v, ok := req.locals[name]
	if !ok do return ""
	return v
}

load_local_ok :: proc(req: ^Load_Request, name: string) -> (value: string, ok: bool) {
	if req == nil do return "", false
	v, found := req.locals[name]
	return v, found
}

load_form_error :: proc(req: ^Load_Request) -> string {
	return load_local(req, "form_error")
}

load_field_error :: proc(req: ^Load_Request, field: string) -> string {
	key := strings.concatenate([]string{"form_error:", field}, context.temp_allocator)
	return load_local(req, key)
}

load_form_value :: proc(req: ^Load_Request, field: string) -> (value: string, ok: bool) {
	key := strings.concatenate([]string{"form_value:", field}, context.temp_allocator)
	return load_local_ok(req, key)
}

hex_value :: proc(ch: u8) -> (int, bool) {
	if ch >= '0' && ch <= '9' do return int(ch - '0'), true
	if ch >= 'a' && ch <= 'f' do return int(ch - 'a') + 10, true
	if ch >= 'A' && ch <= 'F' do return int(ch - 'A') + 10, true
	return 0, false
}

decode_query_component :: proc(s: string) -> string {
	if len(s) == 0 do return ""
	b := strings.builder_make()
	i := 0
	for i < len(s) {
		ch := s[i]
		if ch == '+' {
			strings.write_byte(&b, ' ')
			i += 1
		} else if ch == '%' && i + 2 < len(s) {
			hi, hok := hex_value(s[i + 1])
			lo, lok := hex_value(s[i + 2])
			if hok && lok {
				strings.write_byte(&b, u8(hi * 16 + lo))
				i += 3
			} else {
				strings.write_byte(&b, ch)
				i += 1
			}
		} else {
			strings.write_byte(&b, ch)
			i += 1
		}
	}
	return strings.to_string(b)
}

load_query :: proc(req: ^Load_Request, name: string) -> string {
	if req == nil || len(req.query) == 0 do return ""
	q := req.query
	i := 0
	for i <= len(q) {
		start := i
		for i < len(q) && q[i] != '&' do i += 1
		part := q[start:i]
		if len(part) > 0 {
			eq := -1
			for j in 0..<len(part) {
				if part[j] == '=' {
					eq = j
					break
				}
			}
			key := eq >= 0 ? part[:eq] : part
			val := eq >= 0 ? part[eq + 1:] : ""
			if decode_query_component(key) == name do return decode_query_component(val)
		}
		i += 1
	}
	return ""
}
