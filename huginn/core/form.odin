// URL-encoded and multipart/form-data parsing.
package core

import "core:mem"
import "core:strings"

Form_Field :: struct {
	name:  string,
	value: string,
}

Form_File :: struct {
	field:        string,
	filename:     string,
	content_type: string,
	data:         []u8,
}

Form_Data :: struct {
	fields:    [dynamic]Form_Field,
	files:     [dynamic]Form_File,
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
		files     = make([dynamic]Form_File, allocator),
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

// ---------------------------------------------------------------------------
// multipart/form-data parsing (RFC 7578)
// ---------------------------------------------------------------------------

bytes_contains :: proc(haystack: []u8, needle: string, start := 0) -> int {
	n := len(needle)
	if n == 0 do return start
	start_at := start
	if start_at < 0 do start_at = 0
	limit := len(haystack) - n
	for i := start_at; i <= limit; i += 1 {
		ok := true
		for j in 0..<n {
			if haystack[i + j] != needle[j] {
				ok = false
				break
			}
		}
		if ok do return i
	}
	return -1
}

multipart_boundary :: proc(content_type: string, allocator := context.allocator) -> string {
	lower := strings.to_lower(content_type, allocator)
	defer delete(lower, allocator)
	idx := strings.index(lower, "boundary=")
	if idx < 0 do return ""
	b := strings.trim_space(content_type[idx + len("boundary="):])
	if len(b) > 0 && b[0] == '"' {
		b = b[1:]
		if end := strings.index_byte(b, '"'); end >= 0 do b = b[:end]
	} else if semi := strings.index_byte(b, ';'); semi >= 0 {
		b = b[:semi]
	}
	return strings.trim_space(b)
}

header_param :: proc(header, key: string, allocator := context.allocator) -> string {
	lower := strings.to_lower(header, allocator)
	defer delete(lower, allocator)
	needle := strings.concatenate([]string{key, "="}, allocator)
	defer delete(needle, allocator)
	idx := strings.index(lower, needle)
	if idx < 0 do return ""
	rest := strings.trim_space(header[idx + len(needle):])
	if len(rest) > 0 && rest[0] == '"' {
		rest = rest[1:]
		if end := strings.index_byte(rest, '"'); end >= 0 do rest = rest[:end]
		return strings.clone(rest, allocator)
	}
	if semi := strings.index_byte(rest, ';'); semi >= 0 do rest = rest[:semi]
	return strings.clone(strings.trim_space(rest), allocator)
}

// Parse multipart/form-data body. File parts are stored in fd.files with raw
// bytes (binary safe); text fields are stored in fd.fields.
parse_multipart_form :: proc(body: []u8, content_type: string, allocator := context.allocator) -> Form_Data {
	fd := Form_Data{
		fields    = make([dynamic]Form_Field, allocator),
		files     = make([dynamic]Form_File, allocator),
		allocator = allocator,
	}
	boundary := multipart_boundary(content_type, allocator)
	if len(boundary) == 0 do return fd
	defer delete(boundary, allocator)
	delim := strings.concatenate([]string{"--", boundary}, allocator)
	defer delete(delim, allocator)
	crlf_delim := strings.concatenate([]string{"\r\n", delim}, allocator)
	defer delete(crlf_delim, allocator)
	lf_delim := strings.concatenate([]string{"\n", delim}, allocator)
	defer delete(lf_delim, allocator)

	pos := bytes_contains(body, delim, 0)
	if pos < 0 do return fd
	for {
		pos += len(delim)
		if pos + 2 <= len(body) && body[pos] == '-' && body[pos + 1] == '-' do break
		if pos + 2 <= len(body) && body[pos] == '\r' && body[pos + 1] == '\n' {
			pos += 2
		} else if pos < len(body) && body[pos] == '\n' {
			pos += 1
		}
		// Header block ends at CRLFCRLF (or LFLF).
		header_end := bytes_contains(body, "\r\n\r\n", pos)
		sep_len := 4
		if header_end < 0 {
			header_end = bytes_contains(body, "\n\n", pos)
			sep_len = 2
		}
		if header_end < 0 do break
		headers := string(body[pos:header_end])
		data_start := header_end + sep_len
		next_delim_rel := bytes_contains(body, crlf_delim, data_start)
		strip_before := 2
		if next_delim_rel < 0 {
			next_delim_rel = bytes_contains(body, lf_delim, data_start)
			strip_before = 1
		}
		data_end := len(body)
		next_pos := -1
		if next_delim_rel >= 0 {
			data_end = next_delim_rel
			next_pos = next_delim_rel + strip_before
		}
		data := body[data_start:data_end]

		name := ""
		filename := ""
		part_type := ""
		for hline in strings.split(headers, "\n", context.temp_allocator) {
			h := strings.trim_right(hline, "\r")
			colon := strings.index_byte(h, ':')
			if colon <= 0 do continue
			hname := strings.to_lower(strings.trim_space(h[:colon]), context.temp_allocator)
			hval := strings.trim_space(h[colon + 1:])
			if hname == "content-disposition" {
				name = header_param(hval, "name", allocator)
				if strings.contains(strings.to_lower(hval, context.temp_allocator), "filename=") {
					filename = header_param(hval, "filename", allocator)
				}
			} else if hname == "content-type" {
				part_type = strings.clone(hval, allocator)
			}
		}
		if len(filename) > 0 {
			if len(part_type) == 0 do part_type = strings.clone("application/octet-stream", allocator)
			file_data := make([]u8, len(data), allocator)
			copy(file_data, data)
			append(&fd.files, Form_File{
				field = name,
				filename = filename,
				content_type = part_type,
				data = file_data,
			})
		} else if len(name) > 0 {
			value := strings.clone(string(data), allocator)
			append(&fd.fields, Form_Field{name = name, value = value})
			delete(filename, allocator)
			delete(part_type, allocator)
		} else {
			delete(name, allocator)
			delete(filename, allocator)
			delete(part_type, allocator)
		}
		if next_pos < 0 do break
		pos = next_pos
	}
	return fd
}

form_file :: proc(fd: ^Form_Data, name: string) -> (file: Form_File, ok: bool) {
	if fd == nil do return {}, false
	for f in fd.files {
		if f.field == name do return f, true
	}
	return {}, false
}

// Dispatch by Content-Type header value: multipart/form-data or urlencoded.
parse_form_content_type :: proc(body: []u8, content_type: string, allocator := context.allocator) -> Form_Data {
	ct := strings.to_lower(strings.trim_space(content_type), allocator)
	defer delete(ct, allocator)
	if strings.has_prefix(ct, "multipart/form-data") do return parse_multipart_form(body, content_type, allocator)
	return parse_form(body, allocator)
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
	for f in fd.files {
		delete(f.field, fd.allocator)
		delete(f.filename, fd.allocator)
		delete(f.content_type, fd.allocator)
		delete(f.data, fd.allocator)
	}
	delete(fd.files)
	fd^ = {}
}
