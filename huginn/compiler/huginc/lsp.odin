package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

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
