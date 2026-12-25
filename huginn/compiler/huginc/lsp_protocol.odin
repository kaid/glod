package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"

LSP_Reader :: struct {
	file: ^os.File,
	buf:  [4096]u8,
	pos:  int,
	end:  int,
}

lsp_reader_read_byte :: proc(r: ^LSP_Reader) -> (u8, bool) {
	if r.pos >= r.end {
		n, _ := os.read(r.file, r.buf[:])
		if n <= 0 do return 0, false
		r.pos = 0
		r.end = n
	}
	b := r.buf[r.pos]
	r.pos += 1
	return b, true
}

lsp_reader_read_line :: proc(r: ^LSP_Reader) -> (string, bool) {
	b := strings.builder_make()
	for {
		c, ok := lsp_reader_read_byte(r)
		if !ok {
			if strings.builder_len(b) == 0 do return "", false
			break
		}
		if c == '\n' do break
		if c != '\r' do strings.write_byte(&b, c)
	}
	return strings.to_string(b), true
}

lsp_read_message :: proc(r: ^LSP_Reader) -> (string, bool) {
	content_length := -1
	for {
		line, ok := lsp_reader_read_line(r)
		if !ok do return "", false
		if len(line) == 0 {
			delete(line)
			break
		}
		colon := strings.index_byte(line, ':')
		if colon > 0 {
			name := strings.trim_space(line[:colon])
			val := strings.trim_space(line[colon + 1:])
			if strings.equal_fold(name, "Content-Length") do content_length = parse_unsigned_int(val)
		}
		delete(line)
	}
	if content_length < 0 do return "", false
	buf := make([]u8, content_length)
	read := 0
	for read < content_length {
		c, ok := lsp_reader_read_byte(r)
		if !ok do break
		buf[read] = c
		read += 1
	}
	if read != content_length {
		delete(buf)
		return "", false
	}
	return string(buf), true
}

write_all_file :: proc(f: ^os.File, data: []u8) -> bool {
	off := 0
	for off < len(data) {
		n, err := os.write(f, data[off:])
		if n <= 0 || err != nil do return false
		off += n
	}
	return true
}

lsp_write_frame :: proc(f: ^os.File, body: string) -> bool {
	header := fmt.aprintf("Content-Length: %d\r\n\r\n", len(body))
	defer delete(header)
	if !write_all_file(f, transmute([]u8)header) do return false
	return write_all_file(f, transmute([]u8)body)
}

g_lsp_client_out_mutex: sync.Mutex

lsp_send_client :: proc(body: string) {
	sync.mutex_lock(&g_lsp_client_out_mutex)
	_ = lsp_write_frame(os.stdout, body)
	sync.mutex_unlock(&g_lsp_client_out_mutex)
}

lsp_json_object_string :: proc(obj: json.Object) -> string {
	s, err := json.unparse(json.Value(obj), {}, context.temp_allocator)
	if err != nil do return ""
	return s
}

json_get_string :: proc(o: json.Object, key: string) -> (string, bool) {
	v, ok := o[key]
	if !ok do return "", false
	s, sok := v.(json.String)
	return string(s), sok
}

json_get_int :: proc(o: json.Object, key: string) -> (int, bool) {
	v, ok := o[key]
	if !ok do return 0, false
	#partial switch x in v {
	case json.Integer: return int(x), true
	case json.Float:   return int(x), true
	}
	return 0, false
}

json_value_key :: proc(v: json.Value) -> string {
	s, err := json.unparse(v, {}, context.allocator)
	if err != nil do return ""
	return s
}

lsp_parse_message :: proc(body: string) -> (root: json.Object, ok: bool) {
	v, err := json.parse_string(body, .JSON, true, context.allocator)
	if err != nil do return {}, false
	obj, oobj := v.(json.Object)
	if !oobj do return {}, false
	return obj, true
}

// ---------------------------------------------------------------------------
// Template completions + local template diagnostics
// ---------------------------------------------------------------------------

lsp_completion_item :: proc(label: string, kind: int, detail := "", insert_text := "") -> json.Value {
	o := make(json.Object, 4)
	o["label"] = json.String(label)
	o["kind"] = json.Integer(kind)
	if len(detail) > 0 do o["detail"] = json.String(detail)
	if len(insert_text) > 0 do o["insertText"] = json.String(insert_text)
	return json.Value(o)
}

lsp_completion_item_edit :: proc(label: string, kind: int, detail, new_text: string, line, start_col, end_col: int) -> json.Value {
	o := make(json.Object, 5)
	o["label"] = json.String(label)
	o["kind"] = json.Integer(kind)
	if len(detail) > 0 do o["detail"] = json.String(detail)
	o["filterText"] = json.String(label)
	edit := make(json.Object, 2)
	rng := make(json.Object, 2)
	rng["start"] = make_lsp_position(line, start_col)
	rng["end"] = make_lsp_position(line, end_col)
	edit["range"] = json.Value(rng)
	edit["newText"] = json.String(new_text)
	o["textEdit"] = json.Value(edit)
	return json.Value(o)
}

lsp_send_completion :: proc(id: json.Value, items: [dynamic]json.Value) {
	obj := make(json.Object, 2)
	obj["isIncomplete"] = json.Boolean(false)
	arr := make([dynamic]json.Value, len(items), context.allocator)
	for it, i in items do arr[i] = it
	obj["items"] = json.Value(json.Array(arr))
	lsp_send_result(id, json.Value(obj))
}

doc_line_bounds :: proc(source: string, line: int) -> (start, end: int) {
	start = 0
	cur := 0
	i := 0
	for i < len(source) && cur < line {
		if source[i] == '\n' {
			cur += 1
			start = i + 1
		}
		i += 1
	}
	end = start
	for end < len(source) && source[end] != '\n' do end += 1
	return
}

doc_line_prefix :: proc(source: string, line, character: int) -> (string, int) {
	start, end := doc_line_bounds(source, line)
	col := clamp(character, 0, end - start)
	return source[start:start + col], start
}

doc_in_script :: proc(doc: ^LSP_Doc, line: int) -> bool {
	if doc == nil || !doc.has_script do return false
	return line >= doc.content_start_line && line <= doc.script_end_line
}

struct_field_names :: proc(source, type_name: string) -> []string {
	out := make([dynamic]string, 0, 8)
	raw, _, ok := script_bounds(source)
	if !ok do return out[:]
	lines, _ := strings.split_lines(raw)
	in_struct := false
	parse_fields_inline :: proc(text: string, out: ^[dynamic]string) {
		for part in strings.split(text, ",", context.temp_allocator) {
			p := strings.trim_space(part)
			if len(p) == 0 do continue
			colon := strings.index_byte(p, ':')
			if colon <= 0 do continue
			name := strings.trim_space(p[:colon])
			if len(name) > 0 && !strings.has_prefix(name, "//") do append(out, name)
		}
	}
	header := fmt.tprintf("%s :: struct", type_name)
	for line in lines {
		t := strings.trim_space(line)
		if !in_struct {
			if strings.has_prefix(t, header) {
				open := strings.index_byte(t, '{')
				close := strings.last_index_byte(t, '}')
				if open >= 0 && close > open {
					parse_fields_inline(t[open+1:close], &out)
					break
				}
				in_struct = true
			}
			continue
		}
		if t == "}" || strings.has_prefix(t, "}") do break
		if comment := strings.index(t, "//"); comment >= 0 do t = strings.trim_space(t[:comment])
		colon := strings.index_byte(t, ':')
		if colon <= 0 do continue
		name := strings.trim_space(t[:colon])
		if len(name) == 0 do continue
		if strings.has_prefix(name, "//") do continue
		append(&out, name)
	}
	return out[:]
}

state_field_names :: proc(source: string) -> []string {
	return struct_field_names(source, "State")
}

props_field_names :: proc(source: string) -> []string {
	return struct_field_names(source, "Props")
}

last_index_substring :: proc(s, sub: string) -> int {
	if len(sub) == 0 do return len(s)
	if len(sub) > len(s) do return -1
	for i := len(s) - len(sub); i >= 0; i -= 1 {
		if s[i:i + len(sub)] == sub do return i
	}
	return -1
}
