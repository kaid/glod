package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import sfc "../sfc"

// ---------------------------------------------------------------------------
// OLS workspace config + virtual Odin documents for .hg scripts
// ---------------------------------------------------------------------------

json_write_string :: proc(sb: ^strings.Builder, s: string) {
	strings.write_byte(sb, '"')
	for i in 0..<len(s) {
		c := s[i]
		switch c {
		case '"':  strings.write_string(sb, "\\\"")
		case '\\': strings.write_string(sb, "\\\\")
		case '\n': strings.write_string(sb, "\\n")
		case '\r': strings.write_string(sb, "\\r")
		case '\t': strings.write_string(sb, "\\t")
		case:      strings.write_byte(sb, c)
		}
	}
	strings.write_byte(sb, '"')
}

ensure_ols_config :: proc(cfg: Project_Config, sdk: string) -> bool {
	path := join_path(cfg.dir, ".ols.json")
	if os.exists(path) do return true
	collection_path := sdk
	rel, rel_err := filepath.rel(cfg.dir, sdk)
	if rel_err == .None && len(rel) > 0 && !strings.has_prefix(rel, "..") {
		collection_path = rel
	}
	b := strings.builder_make()
	strings.write_string(&b, "{\n")
	strings.write_string(&b, "  \"$schema\": \"https://raw.githubusercontent.com/DanielGavin/ols/master/misc/ols.schema.json\",\n")
	strings.write_string(&b, "  \"collections\": [\n    { \"name\": ")
	json_write_string(&b, cfg.collection)
	strings.write_string(&b, ", \"path\": ")
	json_write_string(&b, collection_path)
	strings.write_string(&b, " }")
	if len(cfg.app_collection) > 0 {
		strings.write_string(&b, ",\n    { \"name\": ")
		json_write_string(&b, cfg.app_collection)
		strings.write_string(&b, ", \"path\": ")
		app_dir := len(cfg.app_path) > 0 ? path_under(cfg.dir, cfg.app_path) : cfg.dir
		json_write_string(&b, app_dir)
		strings.write_string(&b, " }")
	}
	if len(cfg.collections) > 0 {
		for entry in strings.split(cfg.collections, ",", context.allocator) {
			e := strings.trim_space(entry)
			eq := strings.index_byte(e, '=')
			if eq <= 0 do continue
			name := strings.trim_space(e[:eq])
			dir := strings.trim_space(e[eq + 1:])
			if len(name) == 0 || len(dir) == 0 do continue
			strings.write_string(&b, ",\n    { \"name\": ")
			json_write_string(&b, name)
			strings.write_string(&b, ", \"path\": ")
			json_write_string(&b, path_under(cfg.dir, dir))
			strings.write_string(&b, " }")
		}
	}
	strings.write_string(&b, "\n  ],\n")
	strings.write_string(&b, "  \"enable_semantic_tokens\": false,\n")
	strings.write_string(&b, "  \"enable_document_symbols\": true,\n")
	strings.write_string(&b, "  \"enable_hover\": true,\n")
	strings.write_string(&b, "  \"enable_snippets\": true,\n")
	strings.write_string(&b, "  \"profile\": \"default\",\n")
	strings.write_string(&b, "  \"profiles\": [\n    { \"name\": \"default\", \"checker_path\": [")
	json_write_string(&b, cfg.src)
	strings.write_string(&b, ", ")
	json_write_string(&b, strings.concatenate([]string{cfg.gen, "/lsp"}, context.allocator))
	strings.write_string(&b, "] }\n  ]\n}\n")
	return write_project_file(path, strings.to_string(b))
}

uri_to_path :: proc(uri: string) -> string {
	s := uri
	if strings.has_prefix(s, "file://") do s = s[len("file://"):]
	// strip host part if file://host/path (rare for local)
	if !strings.contains(s, "%") do return s
	b := strings.builder_make()
	for i := 0; i < len(s); i += 1 {
		if s[i] == '%' && i + 2 < len(s) {
			hi := hex_digit(s[i + 1])
			lo := hex_digit(s[i + 2])
			if hi >= 0 && lo >= 0 {
				strings.write_byte(&b, u8(hi * 16 + lo))
				i += 2
				continue
			}
		}
		strings.write_byte(&b, s[i])
	}
	return strings.to_string(b)
}

hex_digit :: proc(c: u8) -> int {
	if c >= '0' && c <= '9' do return int(c - '0')
	if c >= 'a' && c <= 'f' do return int(c - 'a') + 10
	if c >= 'A' && c <= 'F' do return int(c - 'A') + 10
	return -1
}

path_to_uri :: proc(path: string) -> string {
	abs := absolute_path(path)
	return strings.concatenate([]string{"file://", abs}, context.allocator)
}

count_newlines_str :: proc(s: string) -> int {
	n := 0
	for i in 0..<len(s) {
		if s[i] == '\n' do n += 1
	}
	return n
}

string_hash_fnv :: proc(s: string) -> u64 {
	h := u64(1469598103934665603)
	for i in 0..<len(s) {
		h ~= u64(s[i])
		h *= 1099511628211
	}
	return h
}

sanitize_virtual_key :: proc(s: string) -> string {
	b := strings.builder_make()
	for i in 0..<len(s) {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') {
			strings.write_byte(&b, c)
		} else if c == '/' || c == '\\' || c == '_' || c == '-' || c == '.' {
			strings.write_byte(&b, '_')
		}
	}
	out := strings.to_string(b)
	if len(out) > 48 do out = out[:48]
	if len(out) == 0 do out = "script"
	return out
}

strip_script_annotations :: proc(raw: string) -> string {
	b := strings.builder_make()
	i := 0
	for i < len(raw) {
		matched := 0
		if i + len("@(form_action)") <= len(raw) && raw[i:i + len("@(form_action)")] == "@(form_action)" {
			matched = len("@(form_action)")
		} else if i + len("@(server_action)") <= len(raw) && raw[i:i + len("@(server_action)")] == "@(server_action)" {
			matched = len("@(server_action)")
		}
		if matched > 0 {
			for j in 0..<matched do strings.write_byte(&b, ' ')
			i += matched
		} else {
			strings.write_byte(&b, raw[i])
			i += 1
		}
	}
	return strings.to_string(b)
}

script_bounds :: proc(source: string) -> (raw: string, content_start_line: int, ok: bool) {
	open := strings.index(source, "<script")
	if open < 0 do return "", 0, false
	gt := -1
	for i := open; i < len(source); i += 1 {
		if source[i] == '>' {
			gt = i
			break
		}
	}
	if gt < 0 do return "", 0, false
	content_start := gt + 1
	close_rel := strings.index(source[content_start:], "</script>")
	if close_rel < 0 do return "", 0, false
	content_end := content_start + close_rel
	return source[content_start:content_end], count_newlines_str(source[:content_start]), true
}

LSP_Doc :: struct {
	original_uri:      string,
	original_path:     string,
	virtual_uri:       string,
	virtual_path:      string,
	source:            string,
	virtual_text:      string,
	prelude_lines:     int,
	content_start_line: int,
	script_end_line:   int,
	version:           int,
	has_script:        bool,
}

build_virtual_doc :: proc(state: ^LSP_State, original_uri, source: string, version: int) -> ^LSP_Doc {
	doc := new(LSP_Doc)
	doc.original_uri = strings.clone(original_uri)
	doc.original_path = uri_to_path(original_uri)
	doc.source = strings.clone(source)
	doc.version = version
	raw, content_start_line, bok := script_bounds(source)
	if !bok {
		doc.has_script = false
		doc.content_start_line = 0
		return doc
	}
	doc.has_script = true
	doc.content_start_line = content_start_line
	doc.script_end_line = content_start_line + count_newlines_str(raw)
	rel := doc.original_path
	prefix := strings.concatenate([]string{state.cfg.dir, "/"}, context.allocator)
	if strings.has_prefix(rel, prefix) do rel = rel[len(prefix):]
	h := string_hash_fnv(rel)
	key := fmt.aprintf("%s_%08x%08x", sanitize_virtual_key(rel), u32(h >> 32), u32(h & 0xffffffff))
	dir := join_path(join_path(join_path(state.cfg.dir, state.cfg.gen), "lsp"), key)
	doc.virtual_path = join_path(dir, "script.odin")
	doc.virtual_uri = path_to_uri(doc.virtual_path)

	coll := state.cfg.collection
	b := strings.builder_make()
	strings.write_string(&b, "package huginn_virtual\n\n")
	fmt.sbprintf(&b, "import hg \"%s:core\"\n", coll)
	if strings.contains(raw, "server.") || strings.contains(raw, "@(form_action)") {
		fmt.sbprintf(&b, "import server \"%s:server\"\n", coll)
	}
	if strings.contains(raw, "dom.") {
		fmt.sbprintf(&b, "import dom \"%s:dom\"\n", coll)
	}
	if strings.contains(raw, "driver_js.") {
		fmt.sbprintf(&b, "import driver_js \"%s:drivers/js\"\n", coll)
	}
	if strings.contains(raw, "strings.") do strings.write_string(&b, "import \"core:strings\"\n")
	if strings.contains(raw, "fmt.") do strings.write_string(&b, "import \"core:fmt\"\n")
	if strings.contains(raw, "mem.") do strings.write_string(&b, "import \"core:mem\"\n")
	strings.write_string(&b, "\n")
	prelude := strings.to_string(b)
	doc.prelude_lines = count_newlines_str(prelude)
	doc.virtual_text = strings.concatenate([]string{prelude, strip_script_annotations(raw)}, context.allocator)
	return doc
}

write_virtual_doc_file :: proc(doc: ^LSP_Doc) -> bool {
	if !doc.has_script || len(doc.virtual_path) == 0 do return false
	parent := parent_dir_path(doc.virtual_path)
	if len(parent) > 0 && !os.exists(parent) {
		if err := os.make_directory_all(parent); err != nil do return false
	}
	if err := os.write_entire_file(doc.virtual_path, doc.virtual_text); err != nil do return false
	return true
}

// ---------------------------------------------------------------------------
// LSP framing + JSON helpers
// ---------------------------------------------------------------------------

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

Component_Info :: struct {
	tag:   string,
	props: []string,
	slots: []string,
}

component_tag_name :: proc(stem: string) -> string {
	clean := strings.trim_left(stem, "_")
	if len(clean) == 0 do return ""
	b := strings.builder_make()
	upper_next := true
	for i in 0..<len(clean) {
		c := clean[i]
		if c == '_' || c == '-' {
			upper_next = true
			continue
		}
		if upper_next && c >= 'a' && c <= 'z' do c = c - 'a' + 'A'
		upper_next = false
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

collect_slot_names :: proc(source: string) -> []string {
	out := make([dynamic]string, 0, 4)
	i := 0
	for i < len(source) {
		rel := strings.index(source[i:], "<slot")
		if rel < 0 do break
		pos := i + rel
		after := pos + len("<slot")
		if after < len(source) {
			c := source[after]
			if !(c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '>' || c == '/') {
				i = after
				continue
			}
		}
		gt_rel := strings.index(source[after:], ">")
		if gt_rel < 0 do break
		tag := source[pos:after + gt_rel]
		if nidx := strings.index(tag, "name="); nidx >= 0 {
			q := nidx + len("name=")
			for q < len(tag) && (tag[q] == ' ' || tag[q] == '\t') do q += 1
			if q < len(tag) && (tag[q] == '"' || tag[q] == '\'') {
				quote := tag[q]
				vstart := q + 1
				vend := vstart
				for vend < len(tag) && tag[vend] != quote do vend += 1
				name := tag[vstart:vend]
				if len(name) > 0 {
					dup := false
					for x in out do if x == name { dup = true; break }
					if !dup do append(&out, name)
				}
			}
		}
		i = after + gt_rel + 1
	}
	return out[:]
}

collect_component_dir :: proc(dir: string, out: ^map[string]^Component_Info) {
	if len(dir) == 0 || !os.exists(dir) do return
	entries, derr := os.read_all_directory_by_path(dir, context.allocator)
	if derr != nil do return
	defer os.file_info_slice_delete(entries, context.allocator)
	for e in entries {
		if e.type == .Directory {
			sub := strings.concatenate([]string{dir, "/", e.name}, context.allocator)
			collect_component_dir(sub, out)
			delete(sub)
			continue
		}
		if !strings.has_suffix(e.name, ".hg") do continue
		stem := e.name[:len(e.name) - 3]
		if stem == "layout" || stem == "error" || stem == "index" do continue
		tag := component_tag_name(stem)
		if len(tag) == 0 do continue
		full := strings.concatenate([]string{dir, "/", e.name}, context.allocator)
		data, rerr := os.read_entire_file(full, context.allocator)
		delete(full)
		if rerr != nil do continue
		source := string(data)
		info := new(Component_Info)
		info.tag = tag
		info.props = props_field_names(source)
		info.slots = collect_slot_names(source)
		out^[tag] = info
	}
}

lsp_ensure_components :: proc(state: ^LSP_State) {
	if state.components_loaded do return
	state.components_loaded = true
	if state.components == nil do state.components = make(map[string]^Component_Info)
	if len(state.cfg.src) > 0 do collect_component_dir(path_under(state.cfg.dir, state.cfg.src), &state.components)
	if len(state.cfg.component_paths) > 0 {
		for rel in strings.split(state.cfg.component_paths, ",", context.temp_allocator) {
			r := strings.trim_space(rel)
			if len(r) == 0 do continue
			collect_component_dir(path_under(state.cfg.dir, r), &state.components)
		}
	}
}

lsp_component_info :: proc(state: ^LSP_State, tag: string) -> ^Component_Info {
	lsp_ensure_components(state)
	return state.components[tag]
}

enclosing_component_tag :: proc(state: ^LSP_State, source: string, offset: int) -> ^Component_Info {
	lsp_ensure_components(state)
	if len(state.components) == 0 do return nil
	start := strings.index(source, "<template")
	if start < 0 do start = 0
	limit := offset
	if limit > len(source) do limit = len(source)
	stack: [dynamic]string
	i := start
	for i < limit {
		rel := strings.index(source[i:limit], "<")
		if rel < 0 do break
		pos := i + rel
		gt_rel := strings.index(source[pos:limit], ">")
		if gt_rel < 0 do break
		end := pos + gt_rel
		region := source[pos + 1:end]
		trimmed := strings.trim_space(region)
		if len(trimmed) == 0 || trimmed[0] == '!' {
			i = end + 1
			continue
		}
		if trimmed[0] == '/' {
			name_end := 1
			for name_end < len(trimmed) && (is_ident_byte(trimmed[name_end]) || trimmed[name_end] == '-') do name_end += 1
			name := trimmed[1:name_end]
			for len(stack) > 0 {
				top := stack[len(stack) - 1]
				resize(&stack, len(stack) - 1)
				if top == name do break
			}
			i = end + 1
			continue
		}
		name_end := 0
		for name_end < len(trimmed) && (is_ident_byte(trimmed[name_end]) || trimmed[name_end] == '-' || trimmed[name_end] == ':' || trimmed[name_end] == '.') do name_end += 1
		name := trimmed[:name_end]
		self_closing := len(trimmed) > 0 && trimmed[len(trimmed) - 1] == '/'
		if len(name) > 0 && !self_closing do append(&stack, name)
		i = end + 1
	}
	for idx := len(stack) - 1; idx >= 0; idx -= 1 {
		if info := state.components[stack[idx]]; info != nil do return info
	}
	return nil
}

slot_value_prefix :: proc(prefix: string, last_lt: int) -> (typed: string, col_start: int, ok: bool) {
	if last_lt < 0 || last_lt >= len(prefix) do return "", 0, false
	tag_body := prefix[last_lt + 1:]
	rel := last_index_substring(tag_body, "slot=")
	if rel < 0 do return "", 0, false
	qpos := rel + len("slot=")
	for qpos < len(tag_body) && (tag_body[qpos] == ' ' || tag_body[qpos] == '\t') do qpos += 1
	if qpos >= len(tag_body) || (tag_body[qpos] != '"' && tag_body[qpos] != '\'') do return "", 0, false
	quote := tag_body[qpos]
	val_start := qpos + 1
	val := tag_body[val_start:]
	for i in 0..<len(val) {
		if val[i] == quote do return "", 0, false
	}
	abs_start := last_lt + 1 + val_start
	_ = quote
	return val, abs_start, true
}

script_prefix_fields :: proc(doc: ^LSP_Doc, line, character: int, prefix: string) -> (fields: []string, prefix_text: string, start_col: int, ok: bool) {
	last_props := last_index_substring(prefix, "props.")
	last_ctx := last_index_substring(prefix, "ctx.")
	use_props := last_props >= 0
	pos := last_props
	plen := len("props.")
	type_name := "Props"
	if last_ctx > last_props {
		use_props = false
		pos = last_ctx
		plen = len("ctx.")
		type_name = "State"
	}
	_ = use_props
	if pos < 0 do return nil, "", 0, false
	typed := prefix[pos + plen:]
	for i in 0..<len(typed) {
		if !is_ident_byte(typed[i]) do return nil, "", 0, false
	}
	fields = struct_field_names(doc.source, type_name)
	prefix_text = prefix[pos:pos + plen]
	return fields, prefix_text, pos, true
}

script_completions :: proc(doc: ^LSP_Doc, line, character: int) -> (items: [dynamic]json.Value, handled: bool) {
	items = make([dynamic]json.Value, 0, 8)
	if doc == nil do return items, false
	prefix, _ := doc_line_prefix(doc.source, line, character)
	fields, prefix_text, start_col, ok := script_prefix_fields(doc, line, character, prefix)
	if !ok do return items, false
	typed := prefix[start_col + len(prefix_text):]
	for field in fields {
		if len(typed) > 0 && !strings.has_prefix(field, typed) do continue
		label := strings.concatenate([]string{prefix_text, field})
		detail := prefix_text == "props." ? "Props field" : "State field"
		append(&items, lsp_completion_item_edit(label, 5, detail, label, line, start_col, character))
	}
	return items, true
}

collect_project_tags :: proc(state: ^LSP_State) -> []string {
	out := make([dynamic]string, 0, 12)
	add_dir :: proc(dir: string, out: ^[dynamic]string) {
		if len(dir) == 0 || !os.exists(dir) do return
		entries, derr := os.read_all_directory_by_path(dir, context.allocator)
		if derr != nil do return
		defer os.file_info_slice_delete(entries, context.allocator)
		for e in entries {
			if e.type == .Directory {
				sub := strings.concatenate([]string{dir, "/", e.name}, context.allocator)
				add_dir(sub, out)
				delete(sub)
				continue
			}
			if !strings.has_suffix(e.name, ".hg") do continue
			name := e.name[:len(e.name) - 3]
			if name == "layout" || name == "error" || name == "index" do continue
			clean := strings.trim_left(name, "_")
			if len(clean) == 0 do continue
			cc := strings.builder_make()
			upper_next := true
			for i in 0..<len(clean) {
				c := clean[i]
				if c == '_' || c == '-' || c == '/' {
					upper_next = true
					continue
				}
				if upper_next && c >= 'a' && c <= 'z' do c = c - 'a' + 'A'
				upper_next = false
				strings.write_byte(&cc, c)
			}
			tag := strings.to_string(cc)
			dup := false
			for x in out^ do if x == tag { dup = true; break }
			if !dup do append(out, tag)
		}
	}
	add_dir(path_under(state.cfg.dir, state.cfg.src), &out)
	if len(state.cfg.component_paths) > 0 {
		for rel in strings.split(state.cfg.component_paths, ",", context.temp_allocator) {
			r := strings.trim_space(rel)
			if len(r) == 0 do continue
			add_dir(path_under(state.cfg.dir, r), &out)
		}
	}
	return out[:]
}

html_tag_names := []string{
	"div", "span", "p", "h1", "h2", "h3", "h4", "a", "img", "button", "form", "input",
	"textarea", "select", "label", "section", "article", "header", "footer", "main",
	"nav", "aside", "ul", "ol", "li", "strong", "em", "code", "pre", "blockquote",
	"figure", "figcaption", "hr", "br", "table", "thead", "tbody", "tr", "td", "th",
	"slot", "huginn-raw", "video", "audio", "source",
}

template_completions :: proc(state: ^LSP_State, doc: ^LSP_Doc, line, character: int) -> [dynamic]json.Value {
	items := make([dynamic]json.Value, 0, 32)
	if doc == nil do return items
	prefix, line_start := doc_line_prefix(doc.source, line, character)
	if len(prefix) == 0 {
		append(&items, lsp_completion_item("{#if}", 14, "if block", "{#if cond}"))
		append(&items, lsp_completion_item("{#each}", 14, "each block", "{#each items as item}"))
		return items
	}
	// Determine the current token and context on this line.
	last_lt := strings.last_index_byte(prefix, '<')
	last_gt := strings.last_index_byte(prefix, '>')
	last_lbrace := strings.last_index_byte(prefix, '{')
	last_rbrace := strings.last_index_byte(prefix, '}')
	last_quote := strings.last_index_byte(prefix, '"')
	token_start := 0
	for i := len(prefix) - 1; i >= 0; i -= 1 {
		c := prefix[i]
		if c == ' ' || c == '\t' || c == '<' || c == '>' || c == '{' || c == '}' || c == '"' || c == '=' || c == ':' || c == '/' || c == '@' || c == '(' || c == ',' {
			token_start = i + 1
			break
		}
	}
	token := prefix[token_start:]
	tok_lower := strings.to_lower(token, context.temp_allocator)
	matches_token :: proc(label, tok_lower: string) -> bool {
		if len(tok_lower) == 0 do return true
		return strings.contains(strings.to_lower(label, context.temp_allocator), tok_lower)
	}
	// Inside an unclosed { ... } expression or directive.
	if last_lbrace >= 0 && last_lbrace > last_rbrace && last_lbrace > last_gt {
		brace_part := prefix[last_lbrace+1:]
		_ = brace_part
		if strings.has_prefix(prefix[last_lbrace:], "{/") {
			closers := [4]string{"if}", "each}", "await}", "slot}"}
			for d in closers {
				lbl := fmt.aprintf("{/%s", d)
				if matches_token(lbl, tok_lower) do append(&items, lsp_completion_item(lbl, 14))
			}
			return items
		}
		if strings.has_prefix(prefix[last_lbrace:], "{:") {
			branches := [4]string{":else}", ":else if cond}", ":then}", ":catch err}"}
			for d in branches {
				lbl := fmt.aprintf("{%s", d)
				if matches_token(lbl, tok_lower) do append(&items, lsp_completion_item(lbl, 14))
			}
			return items
		}
		if strings.has_prefix(prefix[last_lbrace:], "{@") {
			if matches_token("{@html}", tok_lower) do append(&items, lsp_completion_item("{@html}", 14, "raw HTML", "{@html expr}"))
			return items
		}
		if strings.has_prefix(prefix[last_lbrace:], "{#") {
			def_labels := [3]string{"{#if}", "{#each}", "{#await}"}
			def_inserts := [3]string{"{#if cond}", "{#each items as item}", "{#await promise}"}
			for i in 0..<3 {
				if matches_token(def_labels[i], tok_lower) do append(&items, lsp_completion_item(def_labels[i], 14, "directive", def_inserts[i]))
			}
			return items
		}
		// ctx expression completions.
		for field in state_field_names(doc.source) {
			lbl := fmt.aprintf("ctx.%s", field)
			if matches_token(lbl, tok_lower) do append(&items, lsp_completion_item(lbl, 5, "state field"))
		}
		if matches_token("{#if}", tok_lower) do append(&items, lsp_completion_item("{#if}", 14, "directive", "{#if cond}"))
		if matches_token("{#each}", tok_lower) do append(&items, lsp_completion_item("{#each}", 14, "directive", "{#each items as item}"))
		if matches_token("{@html}", tok_lower) do append(&items, lsp_completion_item("{@html}", 14, "raw html", "{@html expr}"))
		return items
	}
	// Inside an HTML tag (after < but before >).
	if last_lt > last_gt {
		tag_body := prefix[last_lt+1:]
		// Closing tag or just '<'
		if strings.has_prefix(tag_body, "/") {
			return items
		}
		has_space := false
		for i in 0..<len(tag_body) do if tag_body[i] == ' ' || tag_body[i] == '\t' || tag_body[i] == '\n' do has_space = true
		if !has_space {
			// Tag name completion (prefix token includes after <)
			for tag in html_tag_names {
				if matches_token(tag, tok_lower) do append(&items, lsp_completion_item(tag, 7, "HTML tag"))
			}
			for tag in collect_project_tags(state) {
				if matches_token(tag, tok_lower) do append(&items, lsp_completion_item(tag, 7, "component"))
			}
			// Also allow directives right after <
			return items
		}
		tag_end := 0
		for tag_end < len(tag_body) && tag_body[tag_end] != ' ' && tag_body[tag_end] != '\t' && tag_body[tag_end] != '\n' && tag_body[tag_end] != '\r' && tag_body[tag_end] != '/' do tag_end += 1
		open_tag := tag_body[:tag_end]
		// Named slot values: `slot="..."` inside the body of a child component.
		if slot_typed, slot_start, slot_ok := slot_value_prefix(prefix, last_lt); slot_ok {
			offset := line_start + character
			if comp := enclosing_component_tag(state, doc.source, offset); comp != nil {
				slot_tok := strings.to_lower(slot_typed, context.temp_allocator)
				for slot in comp.slots {
					if len(slot_tok) == 0 || strings.has_prefix(strings.to_lower(slot, context.temp_allocator), slot_tok) {
						append(&items, lsp_completion_item_edit(slot, 12, "slot", slot, line, slot_start, character))
					}
				}
			}
			return items
		}
		// Component props: suggest Props fields declared by the referenced child.
		comp_info := lsp_component_info(state, open_tag)
		added_props := make([dynamic]string, 0, 8)
		if comp_info != nil {
			for prop in comp_info.props {
				if matches_token(prop, tok_lower) {
					append(&items, lsp_completion_item(prop, 10, "component prop"))
					append(&added_props, prop)
				}
			}
		}
		// Attribute completion. Detect a `bind:` attribute token (including the
		// colon, which the generic token scan above treats as a delimiter) and
		// offer only the supported binding targets with a text edit replacing the
		// whole token so editors never duplicate the `bind:` prefix.
		attr_start := len(prefix)
		for attr_start > last_lt + 1 {
			c := prefix[attr_start - 1]
			if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '<' || c == '>' || c == '{' || c == '}' do break
			attr_start -= 1
		}
		attr_text := prefix[attr_start:]
		attr_lower := strings.to_lower(attr_text, context.temp_allocator)
		if strings.has_prefix(attr_lower, "bind:") {
			typed := attr_lower[5:]
			bindings := [2]string{"value", "checked"}
			for b in bindings {
				if len(typed) == 0 || strings.has_prefix(b, typed) {
					label := strings.concatenate([]string{"bind:", b}, context.temp_allocator)
					append(&items, lsp_completion_item_edit(label, 10, "two-way binding", label, line, attr_start, len(prefix)))
				}
			}
			return items
		}
		attrs := []string{"class", "id", "href", "src", "alt", "title", "name", "value", "placeholder", "type", "disabled", "checked", "required", "aria-label", "data-", "bind:value", "bind:checked", "@click", "@input", "@submit", "@change", "slot"}
		for a in attrs {
			dup := false
			for p in added_props do if p == a { dup = true; break }
			if dup do continue
			if matches_token(a, tok_lower) do append(&items, lsp_completion_item(a, 10, "attribute"))
		}
		return items
	}
	// Outside tag/braces: suggestions for starting an expression or tag.
	if matches_token("<", tok_lower) do append(&items, lsp_completion_item("<", 14, "element", "<"))
	append(&items, lsp_completion_item("{#if}", 14, "if block", "{#if cond}"))
	append(&items, lsp_completion_item("{#each}", 14, "each block", "{#each items as item}"))
	append(&items, lsp_completion_item("{#await}", 14, "await block", "{#await promise}"))
	return items
}


collect_template_diagnostics :: proc(doc: ^LSP_Doc) -> [dynamic]json.Value {
	diags := make([dynamic]json.Value)
	if doc == nil do return diags
	// Template tag/directive parse diagnostics via SFC parser.
	comp, serr := sfc.split_component(doc.source)
	if len(serr) > 0 do return diags
	root, terr := sfc.parse_template(comp.template)
	if root != nil do sfc.destroy_tree(root)
	if len(terr) > 0 {
		line := 0
		if idx := strings.index(doc.source, "<template"); idx >= 0 do line = count_newlines_str(doc.source[:idx])
		append(&diags, make_lsp_diagnostic(line, 0, 1, terr, "huginn"))
	}
	// Check unsupported bind: attributes and unknown {#directive} names.
	raw, content_start, has_script := script_bounds(doc.source)
	scan := doc.source
	base_line := 0
	if has_script {
		// Start scanning after the script close.
		close_idx := strings.index(doc.source, "</script>")
		if close_idx >= 0 {
			base_line = count_newlines_str(doc.source[:close_idx])
			scan = doc.source[close_idx + len("</script>"):]
		}
	}
	_ = raw
	_ = content_start
	line_no := base_line
	i := 0
	for i < len(scan) {
		c := scan[i]
		if c == '\n' { line_no += 1; i += 1; continue }
		if c == 'b' && (i == 0 || !is_ident_byte(scan[i-1])) && i + 5 <= len(scan) && scan[i:i+5] == "bind:" {
			j := i + 5
			name_start := j
			for j < len(scan) && (is_ident_byte(scan[j]) || scan[j] == '-') do j += 1
			attr := scan[name_start:j]
			if len(attr) > 0 && attr != "value" && attr != "checked" {
				append(&diags, make_lsp_diagnostic(line_no, i, 2, fmt.aprintf("unsupported binding: bind:%s", attr), "huginn"))
			}
			i = j
			continue
		}
		if c == '{' && i + 1 < len(scan) && scan[i+1] == '#' {
			j := i + 2
			name_start := j
			for j < len(scan) && is_ident_byte(scan[j]) do j += 1
			name := scan[name_start:j]
			if len(name) > 0 && name != "if" && name != "each" && name != "await" {
				append(&diags, make_lsp_diagnostic(line_no, i, 1, fmt.aprintf("unknown template block: {#%s}", name), "huginn"))
			}
			i = j
			continue
		}
		i += 1
	}
	return diags
}

is_ident_byte :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

// ---------------------------------------------------------------------------
// Diagnostics (fallback local checks + OLS mapping)
// ---------------------------------------------------------------------------

make_lsp_position :: proc(line, character: int) -> json.Value {
	o := make(json.Object, 2)
	o["line"] = json.Integer(line)
	o["character"] = json.Integer(character)
	return json.Value(o)
}

make_lsp_range :: proc(sl, sc, el, ec: int) -> json.Value {
	o := make(json.Object, 2)
	o["start"] = make_lsp_position(sl, sc)
	o["end"] = make_lsp_position(el, ec)
	return json.Value(o)
}

make_lsp_diagnostic :: proc(line, col: int, severity: int, message, source: string) -> json.Value {
	o := make(json.Object, 5)
	o["range"] = make_lsp_range(line, col, line, col + 1)
	o["severity"] = json.Integer(severity)
	o["source"] = json.String(source)
	o["message"] = json.String(strings.clone(message, context.allocator))
	return json.Value(o)
}

publish_diagnostics :: proc(uri: string, diags: []json.Value) {
	msg := make(json.Object, 3)
	msg["jsonrpc"] = json.String("2.0")
	msg["method"] = json.String("textDocument/publishDiagnostics")
	params := make(json.Object, 2)
	params["uri"] = json.String(uri)
	arr := make([dynamic]json.Value, len(diags))
	for d, i in diags do arr[i] = d
	params["diagnostics"] = json.Value(json.Array(arr))
	msg["params"] = params
	s := lsp_json_object_string(msg)
	if len(s) > 0 do lsp_send_client(s)
}

lsp_parse_odin_output :: proc(doc: ^LSP_Doc, output: string, diags: ^[dynamic]json.Value) {
	lines, _ := strings.split_lines(output)
	for line in lines {
		lp := strings.index_byte(line, '(')
		if lp <= 0 do continue
		path_part := line[:lp]
		if path_part != doc.virtual_path && !strings.has_suffix(path_part, "/script.odin") do continue
		rest := line[lp + 1:]
		colon := strings.index_byte(rest, ':')
		if colon <= 0 do continue
		line_num := parse_unsigned_int(rest[:colon])
		if line_num <= 0 do continue
		after_colon := rest[colon + 1:]
		rparen := strings.index_byte(after_colon, ')')
		if rparen <= 0 do continue
		col_num := parse_unsigned_int(after_colon[:rparen])
		if col_num <= 0 do continue
		tail := strings.trim_left_space(after_colon[rparen + 1:])
		severity := 1
		message := ""
		if strings.has_prefix(tail, "Error:") {
			message = strings.trim_space(tail[len("Error:"):])
		} else if strings.has_prefix(tail, "Warning:") {
			severity = 2
			message = strings.trim_space(tail[len("Warning:"):])
		} else {
			continue
		}
		virt_line := line_num - 1
		orig_line := doc.content_start_line
		if virt_line >= doc.prelude_lines {
			orig_line = doc.content_start_line + (virt_line - doc.prelude_lines)
		}
		total_lines := count_newlines_str(doc.source)
		if orig_line < 0 do orig_line = 0
		if orig_line > total_lines do orig_line = total_lines
		col := col_num - 1
		if col < 0 do col = 0
		append(diags, make_lsp_diagnostic(orig_line, col, severity, message, "odin"))
	}
}

collect_local_diagnostics :: proc(state: ^LSP_State, doc: ^LSP_Doc) -> [dynamic]json.Value {
	diags := collect_template_diagnostics(doc)
	comp, serr := sfc.split_component(doc.source)
	if len(serr) > 0 {
		append(&diags, make_lsp_diagnostic(0, 0, 1, serr, "huginn"))
		return diags
	}
	_ = comp
	if !state.has_backend && doc.has_script {
		cmd := make([dynamic]string, context.allocator)
		defer delete(cmd)
		append(&cmd, "odin", "check", doc.virtual_path, "-file", "-no-entry-point")
		append(&cmd, fmt.aprintf("-collection:%s=%s", state.cfg.collection, state.sdk))
		desc := os.Process_Desc{command = cmd[:], working_dir = state.cfg.dir}
		_, stdout, stderr, perr := os.process_exec(desc, context.allocator)
		if perr == nil {
			output := strings.concatenate([]string{string(stdout), "\n", string(stderr)}, context.allocator)
			lsp_parse_odin_output(doc, output, &diags)
			delete(output)
		}
		delete(stdout)
		delete(stderr)
	}
	return diags
}

publish_local_diagnostics :: proc(state: ^LSP_State, doc: ^LSP_Doc) {
	diags := collect_local_diagnostics(state, doc)
	defer delete(diags)
	strs := make([dynamic]json.Value, len(diags), context.allocator)
	for d, i in diags do strs[i] = d
	publish_diagnostics(doc.original_uri, strs[:])
	delete(strs)
}

// ---------------------------------------------------------------------------
// JSON result/position rewriting (virtual coordinates -> .hg coordinates)
// ---------------------------------------------------------------------------

LSP_Rewrite_Ctx :: struct {
	original_uri: string,
	virtual_uri:  string,
	delta:        int,
}

lsp_rewrite_value :: proc(v: json.Value, ctx: LSP_Rewrite_Ctx, in_doc: bool) -> json.Value {
	#partial switch x in v {
	case json.Object:
		m := x
		local := in_doc
		if uv, has_uri := m["uri"]; has_uri {
			if s, sok := uv.(json.String); sok {
				if string(s) == ctx.virtual_uri {
					m["uri"] = json.String(ctx.original_uri)
					local = true
				} else if strings.has_suffix(string(s), ".odin") {
					local = false
				}
			}
		}
		if tv, has_tu := m["targetUri"]; has_tu {
			if s, sok := tv.(json.String); sok {
				if string(s) == ctx.virtual_uri {
					m["targetUri"] = json.String(ctx.original_uri)
					local = true
				}
			}
		}
		if line_val, has_line := m["line"]; has_line && local {
			#partial switch l in line_val {
			case json.Integer: m["line"] = json.Integer(int(l) + ctx.delta)
			case json.Float:   m["line"] = json.Integer(int(l) + ctx.delta)
			}
		}
		for k, child in m {
			m[k] = lsp_rewrite_value(child, ctx, local)
		}
		return json.Value(m)
	case json.Array:
		a := x
		for i in 0..<len(a) {
			a[i] = lsp_rewrite_value(a[i], ctx, in_doc)
		}
		return json.Value(a)
	}
	return v
}

// ---------------------------------------------------------------------------
// Client/server state & protocol helpers
// ---------------------------------------------------------------------------

LSP_Pending :: struct {
	original_uri: string,
	virtual_uri:  string,
	delta:        int,
}

LSP_State :: struct {
	cfg:          Project_Config,
	sdk:          string,
	docs:         map[string]^LSP_Doc,
	by_virtual:   map[string]^LSP_Doc,
	pending:      map[string]LSP_Pending,
	init_id:      string,
	has_backend:  bool,
	ols_in:       ^os.File,
	ols_out:      ^os.File,
	ols_proc:     os.Process,
	ols_reader:   ^thread.Thread,
	mutex:        sync.Mutex,
	components:        map[string]^Component_Info,
	components_loaded: bool,
}

g_lsp_state: ^LSP_State

lsp_state_put_doc :: proc(state: ^LSP_State, doc: ^LSP_Doc) {
	sync.mutex_lock(&state.mutex)
	state.docs[doc.original_uri] = doc
	if doc.has_script && len(doc.virtual_uri) > 0 {
		state.by_virtual[doc.virtual_uri] = doc
	}
	sync.mutex_unlock(&state.mutex)
}

lsp_state_get_doc_by_uri :: proc(state: ^LSP_State, uri: string) -> ^LSP_Doc {
	sync.mutex_lock(&state.mutex)
	doc := state.docs[uri]
	sync.mutex_unlock(&state.mutex)
	return doc
}

lsp_send_result :: proc(id: json.Value, result: json.Value) {
	msg := make(json.Object, 3)
	msg["jsonrpc"] = json.String("2.0")
	msg["id"] = id
	msg["result"] = result
	s := lsp_json_object_string(msg)
	if len(s) > 0 do lsp_send_client(s)
}

lsp_send_error :: proc(id: json.Value, code: int, message: string) {
	msg := make(json.Object, 3)
	msg["jsonrpc"] = json.String("2.0")
	msg["id"] = id
	err_obj := make(json.Object, 2)
	err_obj["code"] = json.Integer(code)
	err_obj["message"] = json.String(message)
	msg["error"] = json.Value(err_obj)
	s := lsp_json_object_string(msg)
	if len(s) > 0 do lsp_send_client(s)
}

lsp_send_local_result :: proc(method: string, id: json.Value) {
	switch method {
	case "textDocument/completion":
		obj := make(json.Object, 2)
		obj["isIncomplete"] = json.Boolean(false)
		items := make([dynamic]json.Value)
		obj["items"] = json.Value(json.Array(items))
		lsp_send_result(id, json.Value(obj))
	case "textDocument/hover", "textDocument/definition", "textDocument/references",
	     "textDocument/documentSymbol", "textDocument/signatureHelp",
	     "textDocument/declaration", "textDocument/typeDefinition",
	     "textDocument/implementation", "textDocument/rename":
		lsp_send_result(id, json.Null(nil))
	case:
		lsp_send_result(id, json.Null(nil))
	}
}

lsp_write_backend :: proc(state: ^LSP_State, body: string) -> bool {
	if !state.has_backend || state.ols_in == nil do return false
	return lsp_write_frame(state.ols_in, body)
}

lsp_forward_backend :: proc(state: ^LSP_State, body: string) -> bool {
	return lsp_write_backend(state, body)
}

lsp_send_virtual_notification :: proc(state: ^LSP_State, method: string, params: json.Object) {
	msg := make(json.Object, 3)
	msg["jsonrpc"] = json.String("2.0")
	msg["method"] = json.String(method)
	msg["params"] = json.Value(params)
	s := lsp_json_object_string(msg)
	if len(s) > 0 do _ = lsp_write_backend(state, s)
}

lsp_send_virtual_did_open :: proc(state: ^LSP_State, doc: ^LSP_Doc) {
	td := make(json.Object, 4)
	td["uri"] = json.String(doc.virtual_uri)
	td["languageId"] = json.String("odin")
	td["version"] = json.Integer(doc.version)
	td["text"] = json.String(doc.virtual_text)
	params := make(json.Object, 1)
	params["textDocument"] = json.Value(td)
	lsp_send_virtual_notification(state, "textDocument/didOpen", params)
}

lsp_send_virtual_did_change :: proc(state: ^LSP_State, doc: ^LSP_Doc) {
	td := make(json.Object, 2)
	td["uri"] = json.String(doc.virtual_uri)
	td["version"] = json.Integer(doc.version)
	change := make(json.Object, 1)
	change["text"] = json.String(doc.virtual_text)
	changes := make([dynamic]json.Value, 1)
	changes[0] = json.Value(change)
	params := make(json.Object, 2)
	params["textDocument"] = json.Value(td)
	params["contentChanges"] = json.Value(json.Array(changes))
	lsp_send_virtual_notification(state, "textDocument/didChange", params)
}

lsp_send_virtual_did_close :: proc(state: ^LSP_State, doc: ^LSP_Doc) {
	td := make(json.Object, 1)
	td["uri"] = json.String(doc.virtual_uri)
	params := make(json.Object, 1)
	params["textDocument"] = json.Value(td)
	lsp_send_virtual_notification(state, "textDocument/didClose", params)
}

apply_content_changes :: proc(old_source: string, changes: json.Array) -> string {
	cur := strings.clone(old_source)
	for ch_val in changes {
		ch, ok := ch_val.(json.Object)
		if !ok do continue
		text, tok := ch["text"].(json.String)
		if !tok do continue
		if range_val, has_range := ch["range"]; has_range {
			ro, rok := range_val.(json.Object)
			if rok {
				sl, slok := json_get_int(ro, "start")
				_ = sl
				_ = slok
				start_obj, sok := ro["start"].(json.Object)
				end_obj, eok := ro["end"].(json.Object)
				if sok && eok {
					sl, _ := json_get_int(start_obj, "line")
					sc, _ := json_get_int(start_obj, "character")
					el, _ := json_get_int(end_obj, "line")
					ec, _ := json_get_int(end_obj, "character")
					start_off := lsp_offset_at(cur, sl, sc)
					end_off := lsp_offset_at(cur, el, ec)
					if start_off > len(cur) do start_off = len(cur)
					if end_off > len(cur) do end_off = len(cur)
					if end_off < start_off do end_off = start_off
					cur = strings.concatenate([]string{cur[:start_off], string(text), cur[end_off:]}, context.allocator)
					continue
				}
			}
		}
		cur = strings.clone(string(text), context.allocator)
	}
	return cur
}

lsp_offset_at :: proc(s: string, line, character: int) -> int {
	if line <= 0 do return clamp(character, 0, len(s))
	cur_line := 0
	i := 0
	for i < len(s) && cur_line < line {
		if s[i] == '\n' do cur_line += 1
		i += 1
	}
	col := clamp(character, 0, len(s) - i)
	return i + col
}

// ---------------------------------------------------------------------------
// OLS backend process + reader thread
// ---------------------------------------------------------------------------

lsp_handle_backend_message :: proc(state: ^LSP_State, body: string) {
	root, ok := lsp_parse_message(body)
	if !ok {
		lsp_send_client(body)
		return
	}
	if method, has_method := json_get_string(root, "method"); has_method {
		if method == "textDocument/publishDiagnostics" {
			if params, pok := root["params"].(json.Object); pok {
				if uri, uok := json_get_string(params, "uri"); uok {
					sync.mutex_lock(&state.mutex)
					doc := state.by_virtual[uri]
					original_uri := ""
					delta := 0
					if doc != nil {
						original_uri = doc.original_uri
						delta = doc.content_start_line - doc.prelude_lines
					}
					sync.mutex_unlock(&state.mutex)
					if doc != nil {
						ctx := LSP_Rewrite_Ctx{original_uri = original_uri, virtual_uri = uri, delta = delta}
						params_rewritten, _ := lsp_rewrite_value(json.Value(params), ctx, true).(json.Object)
						if arr, has_diags := params_rewritten["diagnostics"].(json.Array); has_diags {
							local_tpl := collect_template_diagnostics(doc)
							for d in local_tpl do append(&arr, d)
							params_rewritten["diagnostics"] = json.Value(arr)
						}
						root["params"] = json.Value(params_rewritten)
						out := lsp_json_object_string(root)
						if len(out) > 0 do lsp_send_client(out)
						return
					}
				}
			}
		}
		lsp_send_client(body)
		return
	}
	if idv, has_id := root["id"]; has_id {
		key := json_value_key(idv)
		sync.mutex_lock(&state.mutex)
		is_init := len(state.init_id) > 0 && key == state.init_id
		if is_init do state.init_id = ""
		sync.mutex_unlock(&state.mutex)
		if is_init {
			if res, rok := root["result"].(json.Object); rok {
				if caps, cok := res["capabilities"].(json.Object); cok {
					caps["textDocumentSync"] = json.Integer(1)
					res["capabilities"] = caps
					root["result"] = json.Value(res)
				}
			}
			out := lsp_json_object_string(root)
			if len(out) > 0 do lsp_send_client(out)
			return
		}
		sync.mutex_lock(&state.mutex)
		pending, exists := state.pending[key]
		if exists do delete_key(&state.pending, key)
		sync.mutex_unlock(&state.mutex)
		if exists {
			if result, has_result := root["result"]; has_result {
				ctx := LSP_Rewrite_Ctx{original_uri = pending.original_uri, virtual_uri = pending.virtual_uri, delta = pending.delta}
				root["result"] = lsp_rewrite_value(result, ctx, true)
			}
			out := lsp_json_object_string(root)
			if len(out) > 0 do lsp_send_client(out)
			return
		}
	}
	lsp_send_client(body)
}

lsp_ols_reader_proc :: proc(t: ^thread.Thread) {
	state := g_lsp_state
	if state == nil do return
	reader := new(LSP_Reader)
	defer free(reader)
	reader.file = state.ols_out
	for {
		body, ok := lsp_read_message(reader)
		if !ok do break
		lsp_handle_backend_message(state, body)
		delete(body)
	}
}

lsp_start_backend :: proc(state: ^LSP_State, ols_path: string) -> bool {
	in_r, in_w, in_err := os.pipe()
	if in_err != nil do return false
	out_r, out_w, out_err := os.pipe()
	if out_err != nil {
		os.close(in_r)
		os.close(in_w)
		return false
	}
	desc := os.Process_Desc{
		working_dir = state.cfg.dir,
		command     = []string{ols_path},
		stdin       = in_r,
		stdout      = out_w,
		stderr      = os.stderr,
	}
	proc_handle, perr := os.process_start(desc)
	if perr != nil {
		os.close(in_r)
		os.close(in_w)
		os.close(out_r)
		os.close(out_w)
		return false
	}
	os.close(in_r)
	os.close(out_w)
	state.ols_in = in_w
	state.ols_out = out_r
	state.ols_proc = proc_handle
	state.has_backend = true
	t := thread.create(lsp_ols_reader_proc)
	state.ols_reader = t
	thread.start(t)
	return true
}

lsp_stop_backend :: proc(state: ^LSP_State) {
	if !state.has_backend do return
	if state.ols_in != nil {
		os.close(state.ols_in)
		state.ols_in = nil
	}
	_ = os.process_kill(state.ols_proc)
	_, _ = os.process_wait(state.ols_proc)
	if state.ols_reader != nil {
		thread.join(state.ols_reader)
		thread.destroy(state.ols_reader)
		state.ols_reader = nil
	}
	if state.ols_out != nil {
		os.close(state.ols_out)
		state.ols_out = nil
	}
}

// ---------------------------------------------------------------------------
// Client message handling
// ---------------------------------------------------------------------------

lsp_json_text :: proc(obj: json.Object, key: string) -> (string, bool) {
	return json_get_string(obj, key)
}

lsp_handle_client_message :: proc(state: ^LSP_State, body: string) -> (should_exit: bool) {
	root, ok := lsp_parse_message(body)
	if !ok {
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}
	method, has_method := json_get_string(root, "method")
	idv, has_id := root["id"]
	if !has_method {
		// Response from client to an OLS request.
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}
	params, has_params := root["params"].(json.Object)

	if method == "initialize" {
		if state.has_backend {
			if has_id {
				key := json_value_key(idv)
				sync.mutex_lock(&state.mutex)
				state.init_id = key
				sync.mutex_unlock(&state.mutex)
			}
			_ = lsp_forward_backend(state, body)
		} else if has_id {
			caps := make(json.Object, 1)
			caps["textDocumentSync"] = json.Integer(1)
			res := make(json.Object, 1)
			res["capabilities"] = json.Value(caps)
			lsp_send_result(idv, json.Value(res))
		}
		return false
	}
	if method == "shutdown" {
		if state.has_backend {
			_ = lsp_forward_backend(state, body)
		} else if has_id {
			lsp_send_result(idv, json.Null(nil))
		}
		return false
	}
	if method == "exit" {
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return true
	}
	if method == "textDocument/didOpen" && has_params {
		if td, tdok := params["textDocument"].(json.Object); tdok {
			uri, uok := json_get_string(td, "uri")
			text, tok := json_get_string(td, "text")
			if uok && tok && strings.has_suffix(uri, ".hg") {
				version, _ := json_get_int(td, "version")
				doc := build_virtual_doc(state, uri, text, version)
				if doc.has_script do write_virtual_doc_file(doc)
				lsp_state_put_doc(state, doc)
				if state.has_backend {
					if doc.has_script do lsp_send_virtual_did_open(state, doc)
				} else {
					publish_local_diagnostics(state, doc)
				}
				return false
			}
		}
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}
	if method == "textDocument/didChange" && has_params {
		if td, tdok := params["textDocument"].(json.Object); tdok {
			uri, uok := json_get_string(td, "uri")
			if uok && strings.has_suffix(uri, ".hg") {
				version, _ := json_get_int(td, "version")
				old_doc := lsp_state_get_doc_by_uri(state, uri)
				new_source := ""
				if changes, cok := params["contentChanges"].(json.Array); cok {
					new_source = apply_content_changes(old_doc != nil ? old_doc.source : "", changes)
				} else if old_doc != nil {
					new_source = old_doc.source
				}
				doc := build_virtual_doc(state, uri, new_source, version)
				if doc.has_script do write_virtual_doc_file(doc)
				lsp_state_put_doc(state, doc)
				if state.has_backend {
					if doc.has_script do lsp_send_virtual_did_change(state, doc)
				} else {
					publish_local_diagnostics(state, doc)
				}
				return false
			}
		}
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}
	if method == "textDocument/didSave" && has_params {
		if td, tdok := params["textDocument"].(json.Object); tdok {
			if uri, uok := json_get_string(td, "uri"); uok && strings.has_suffix(uri, ".hg") {
				doc := lsp_state_get_doc_by_uri(state, uri)
				if state.has_backend && doc != nil && doc.has_script {
					vtd := make(json.Object, 1)
					vtd["uri"] = json.String(doc.virtual_uri)
					vparams := make(json.Object, 1)
					vparams["textDocument"] = json.Value(vtd)
					lsp_send_virtual_notification(state, "textDocument/didSave", vparams)
				}
				return false
			}
		}
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}
	if method == "textDocument/didClose" && has_params {
		if td, tdok := params["textDocument"].(json.Object); tdok {
			uri, uok := json_get_string(td, "uri")
			if uok && strings.has_suffix(uri, ".hg") {
				doc := lsp_state_get_doc_by_uri(state, uri)
				if state.has_backend && doc != nil && doc.has_script {
					lsp_send_virtual_did_close(state, doc)
				}
				if !state.has_backend {
					empty := make([]json.Value, 0)
					publish_diagnostics(uri, empty)
				}
				sync.mutex_lock(&state.mutex)
				if doc != nil {
					delete_key(&state.docs, uri)
					if doc.has_script do delete_key(&state.by_virtual, doc.virtual_uri)
				}
				sync.mutex_unlock(&state.mutex)
				return false
			}
		}
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}

	// Requests (must have an id).
	if has_id {
		if method == "textDocument/completion" {
			if has_params {
				if td, tdok := params["textDocument"].(json.Object); tdok {
					if uri, uok := json_get_string(td, "uri"); uok && strings.has_suffix(uri, ".hg") {
						doc := lsp_state_get_doc_by_uri(state, uri)
						if doc != nil {
							pos_obj, pok := params["position"].(json.Object)
							line, ch := 0, 0
							if pok {
								line, _ = json_get_int(pos_obj, "line")
								ch, _ = json_get_int(pos_obj, "character")
							}
							if !doc_in_script(doc, line) || !doc.has_script {
								items := template_completions(state, doc, line, ch)
								lsp_send_completion(idv, items)
								return false
							}
							script_items, script_handled := script_completions(doc, line, ch)
							if script_handled {
								lsp_send_completion(idv, script_items)
								return false
							}
						}
					}
				}
			}
		}
		if !state.has_backend {
			lsp_send_local_result(method, idv)
			return false
		}
		if has_params {
			if td, tdok := params["textDocument"].(json.Object); tdok {
				if uri, uok := json_get_string(td, "uri"); uok && strings.has_suffix(uri, ".hg") {
					doc := lsp_state_get_doc_by_uri(state, uri)
					if doc != nil {
						if !doc.has_script {
							lsp_send_result(idv, json.Null(nil))
							return false
						}
						td["uri"] = json.String(doc.virtual_uri)
						params["textDocument"] = json.Value(td)
						root["params"] = json.Value(params)
						key := json_value_key(idv)
						pending := LSP_Pending{
							original_uri = doc.original_uri,
							virtual_uri  = doc.virtual_uri,
							delta        = doc.content_start_line - doc.prelude_lines,
						}
						sync.mutex_lock(&state.mutex)
						state.pending[key] = pending
						sync.mutex_unlock(&state.mutex)
						transformed := lsp_json_object_string(root)
						if len(transformed) > 0 do _ = lsp_forward_backend(state, transformed)
						return false
					}
				}
			}
		}
		_ = lsp_forward_backend(state, body)
		return false
	}

	// Other notifications (initialized, didSave, cancel, ...).
	if state.has_backend do _ = lsp_forward_backend(state, body)
	return false
}

// ---------------------------------------------------------------------------
// Entry point: huginc lsp [project_dir] [--sdk <dir>] [--ols <path>] [--no-ols]
// ---------------------------------------------------------------------------

LSP_Options :: struct {
	dir:      string,
	sdk:      string,
	ols:      string,
	no_ols:   bool,
	print_virtual: string,
}

parse_lsp_options :: proc(args: []string) -> (opts: LSP_Options, ok: bool) {
	opts.dir = "."
	have_dir := false
	for i := 2; i < len(args); i += 1 {
		a := args[i]
		if a == "--sdk" && i + 1 < len(args) {
			opts.sdk = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--sdk=") {
			opts.sdk = a[6:]
		} else if a == "--ols" && i + 1 < len(args) {
			opts.ols = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--ols=") {
			opts.ols = a[6:]
		} else if a == "--no-ols" {
			opts.no_ols = true
		} else if a == "--print-virtual" && i + 1 < len(args) {
			opts.print_virtual = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--print-virtual=") {
			opts.print_virtual = a[len("--print-virtual="):]
		} else if strings.has_prefix(a, "-") {
			fmt.eprintfln("huginc lsp: unknown argument %q", a)
			return opts, false
		} else if !have_dir {
			opts.dir = a
			have_dir = true
		} else {
			fmt.eprintfln("huginc lsp: unexpected argument %q", a)
			return opts, false
		}
	}
	return opts, true
}

run_lsp :: proc(args: []string) -> bool {
	opts, pok := parse_lsp_options(args)
	if !pok do return false
	cfg, cok := load_project_config(opts.dir)
	if !cok do return false
	if !resolve_project_dependencies(&cfg, opts.sdk) do return false
	sdk, sok := resolve_sdk_path(cfg, opts.sdk)
	if !sok do return false
	_ = ensure_ols_config(cfg, sdk)

	state := new(LSP_State)
	state.cfg = cfg
	state.sdk = sdk
	state.docs = make(map[string]^LSP_Doc)
	state.by_virtual = make(map[string]^LSP_Doc)
	state.pending = make(map[string]LSP_Pending)
	g_lsp_state = state

	if len(opts.print_virtual) > 0 {
		data, rerr := os.read_entire_file(opts.print_virtual, context.allocator)
		if rerr != nil {
			fmt.eprintfln("huginc lsp: cannot read %s: %v", opts.print_virtual, rerr)
			return false
		}
		doc := build_virtual_doc(state, path_to_uri(opts.print_virtual), string(data), 1)
		fmt.print(doc.virtual_text)
		return true
	}

	no_backend := opts.no_ols
	if !no_backend {
		ols_path := opts.ols
		if len(ols_path) == 0 do ols_path = os.get_env("HUGINN_OLS", context.allocator)
		if len(ols_path) == 0 do ols_path = "ols"
		if !lsp_start_backend(state, ols_path) {
			fmt.eprintfln("huginc lsp: OLS backend %q not available; running with local .hg diagnostics only", ols_path)
			no_backend = true
			state.has_backend = false
		}
	}

	reader := new(LSP_Reader)
	defer free(reader)
	reader.file = os.stdin
	for {
		body, ok := lsp_read_message(reader)
		if !ok do break
		exit := lsp_handle_client_message(state, body)
		delete(body)
		if exit do break
	}
	lsp_stop_backend(state)
	return true
}
