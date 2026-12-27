// Source discovery, route path parsing, and generated import helpers.

package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

collect_sources :: proc(dir, rel_dir: string, out: ^[dynamic]Project_Source, allocator := context.allocator, external := false, extension_name := "") {
	entries, derr := os.read_all_directory_by_path(dir, allocator)
	if derr != nil {
		fmt.eprintfln("huginc: cannot read %s: %v", dir, derr)
		os.exit(1)
	}
	defer os.file_info_slice_delete(entries, allocator)
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
	for e in entries {
		if e.type == .Directory {
			if strings.has_prefix(e.name, ".") || e.name == "gen" do continue
			sub_rel := len(rel_dir) == 0 ? strings.clone(e.name, allocator) : strings.concatenate([]string{rel_dir, "/", e.name}, allocator)
			defer delete(sub_rel, allocator)
			child_rel := strings.clone(sub_rel, allocator)
			// child_rel is owned by the stored sources (short-lived compiler process)
			collect_sources(join_path(dir, e.name), child_rel, out, allocator, external, extension_name)
		} else if strings.has_suffix(e.name, ".hg") || strings.has_suffix(e.name, ".server.odin") {
			append(out, Project_Source{
				rel_dir        = strings.clone(rel_dir, allocator),
				name           = strings.clone(e.name, allocator),
				file           = join_path(dir, e.name),
				is_server      = strings.has_suffix(e.name, ".server.odin"),
				is_external    = external,
				extension_name = strings.clone(extension_name, allocator),
			})
		}
	}
}

route_syntax_ok :: proc(path: string) -> bool {
	star := strings.index(path, "*")
	q := strings.index(path, "?")
	if star >= 0 && q >= 0 do return false
	if star >= 0 && strings.index(path[star:], "/") >= 0 do return false
	if q >= 0 {
		if strings.index(path[q + 1:], "?") >= 0 do return false
		if strings.index(path[q + 1:], "/") >= 0 do return false
	}
	return true
}

optional_prefix_len :: proc(path: string) -> int {
	q := strings.index(path, "?")
	return q < 0 ? 0 : q
}

catchall_prefix_len :: proc(path: string) -> int {
	star := strings.index(path, "*")
	return star < 0 ? 0 : star
}

path_depth :: proc(s: string) -> int {
	if len(s) == 0 do return 0
	d := 1
	for i in 0..<len(s) do if s[i] == '/' do d += 1
	return d
}

dir_is_ancestor :: proc(anc, dir: string) -> bool {
	if len(anc) == 0 do return true
	if dir == anc do return true
	return len(dir) > len(anc) && dir[:len(anc)] == anc && dir[len(anc)] == '/'
}

// Route group directories like "(marketing)" organize layouts/code without
// contributing a URL segment.
// Convert one route directory/file segment to a URL pattern segment:
// [id] -> :id, [...slug] -> *slug, [[lang]] -> ?lang.
write_url_segment :: proc(b: ^strings.Builder, part: string) {
	if len(part) >= 5 && part[:2] == "[[" && part[len(part) - 2:] == "]]" {
		strings.write_byte(b, '?')
		strings.write_string(b, part[2:len(part) - 2])
	} else if len(part) >= 6 && part[:4] == "[..." && part[len(part) - 1] == ']' {
		strings.write_byte(b, '*')
		strings.write_string(b, part[4:len(part) - 1])
	} else if len(part) >= 3 && part[0] == '[' && part[len(part) - 1] == ']' {
		strings.write_byte(b, ':')
		strings.write_string(b, part[1:len(part) - 1])
	} else {
		strings.write_string(b, part)
	}
}

url_rel_dir :: proc(rel_dir: string) -> string {
	if len(rel_dir) == 0 do return ""
	parts := strings.split(rel_dir, "/", context.temp_allocator)
	b := strings.builder_make()
	first := true
	for part in parts {
		if len(part) == 0 do continue
		if len(part) >= 3 && part[0] == '(' && part[len(part) - 1] == ')' do continue
		if !first do strings.write_byte(&b, '/')
		write_url_segment(&b, part)
		first = false
	}
	return strings.to_string(b)
}

select_route_error :: proc(comps: []Project_Comp, route_dir: string) -> (best: Project_Comp, ok: bool) {
	best_depth := -1
	for c in comps {
		if !c.is_error do continue
		if !dir_is_ancestor(c.rel_dir, route_dir) do continue
		d := path_depth(c.rel_dir)
		if d > best_depth {
			best = c
			best_depth = d
			ok = true
		}
	}
	return best, ok
}

is_odin_keyword :: proc(name: string) -> bool {
	switch name {
	case "asm", "auto_cast", "bit_field", "bit_set", "break", "case", "cast", "catch",
	     "context", "continue", "defer", "distinct", "do", "else", "enum", "fallthrough",
	     "false", "for", "foreign", "goto", "if", "import", "in", "map", "matrix", "nil",
	     "not_in", "or_else", "or_return", "package", "proc", "return", "struct", "switch",
	     "transmute", "true", "typeid", "union", "using", "when", "where", "while", "undefined":
		return true
	}
	return false
}

safe_odin_stem :: proc(stem: string, allocator := context.allocator) -> string {
	if is_odin_keyword(stem) do return strings.concatenate([]string{stem, "_comp"}, allocator)
	return stem
}

sanitize_stem :: proc(base: string) -> string {
	b := strings.builder_make()
	prev_us := false
	for i in 0..<len(base) {
		c := base[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
		if ok {
			if c >= 'A' && c <= 'Z' do c = c - 'A' + 'a'
			strings.write_byte(&b, c)
			prev_us = false
		} else if !prev_us {
			strings.write_byte(&b, '_')
			prev_us = true
		}
	}
	res := strings.to_string(b)
	for len(res) > 0 && res[len(res) - 1] == '_' {
		res = res[:len(res) - 1]
	}
	return res
}

parse_route_path :: proc(base: string) -> string {
	if base == "index" do return "/"
	// Split on '.' only outside [...] so catch-all names like [...slug] stay intact.
	b := strings.builder_make()
	depth := 0
	start := 0
	for i in 0..=len(base) {
		at_end := i == len(base)
		if !at_end {
			c := base[i]
			if c == '[' {
				depth += 1
				continue
			}
			if c == ']' && depth > 0 {
				depth -= 1
				continue
			}
			if !(c == '.' && depth == 0) do continue
		}
		seg := base[start:i]
		strings.write_byte(&b, '/')
		if len(seg) >= 5 && seg[:2] == "[[" && seg[len(seg) - 2:] == "]]" {
			strings.write_byte(&b, '?')
			strings.write_string(&b, seg[2:len(seg) - 2])
		} else if len(seg) >= 6 && seg[:4] == "[..." && seg[len(seg) - 1] == ']' {
			strings.write_byte(&b, '*')
			strings.write_string(&b, seg[4:len(seg) - 1])
		} else if len(seg) >= 3 && seg[0] == '[' && seg[len(seg) - 1] == ']' {
			strings.write_byte(&b, ':')
			strings.write_string(&b, seg[1:len(seg) - 1])
		} else {
			strings.write_string(&b, seg)
		}
		start = i + 1
	}
	return strings.to_string(b)
}

strip_leading_underscore :: proc(s: string) -> string {
	i := 0
	for i < len(s) && s[i] == '_' do i += 1
	return s[i:]
}

import_collection_index :: proc(path: string) -> int {
	for i in 0..<len(path) {
		if path[i] == ':' do return i
	}
	return -1
}

is_collection_import :: proc(path: string) -> bool {
	idx := import_collection_index(path)
	return idx > 0 && idx + 1 < len(path)
}

import_collection_name :: proc(path: string) -> string {
	idx := import_collection_index(path)
	if idx > 0 do return path[:idx]
	return ""
}

parent_dir_path :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' do return path[:i]
	}
	return ""
}

// Sibling packages of the core import live next to core in the same root:
// relative "../../../core" -> "../../../server"; collection "huginn:core" ->
// "huginn:server".
sibling_package_from :: proc(core_import, rel: string) -> string {
	if is_collection_import(core_import) {
		idx := import_collection_index(core_import)
		return strings.concatenate([]string{core_import[:idx + 1], rel}, context.allocator)
	}
	parent := parent_dir_path(core_import)
	if len(parent) > 0 do return strings.concatenate([]string{parent, "/", rel}, context.allocator)
	return rel
}

server_package_from_core :: proc(core_import: string) -> string {
	return sibling_package_from(core_import, "server")
}

// Imports written by generated packages live one directory below the gen root
// (e.g. gen/contact/*.gen.odin), so relative imports need one extra "../".
// Collection imports resolve from the collection root and are used verbatim.
prefix_import :: proc(p: string) -> string {
	if is_collection_import(p) do return p
	return strings.concatenate([]string{"../", p}, context.allocator)
}

embed_import_path :: proc(p, rel: string) -> string {
	if is_collection_import(p) do return strings.concatenate([]string{p, "/", rel}, context.allocator)
	return strings.concatenate([]string{"../", p, "/", rel}, context.allocator)
}


// .hg source includes: `// @include "relative.odinpart"` inside <script> or
// `<!-- @include "relative.hgpart" -->` inside <template>. Fragments are
// ordinary project files (not .hg routes) expanded before SFC compilation.
@(private = "file")
hg_include_target :: proc(line: string) -> (rel: string, ok: bool) {
	trimmed := strings.trim_space(line)
	rest := ""
	if strings.has_prefix(trimmed, "// @include") {
		rest = strings.trim_space(trimmed[len("// @include"):])
	} else if strings.has_prefix(trimmed, "<!-- @include") {
		rest = strings.trim_space(trimmed[len("<!-- @include"):])
		end_comment := strings.index(rest, "-->")
		if end_comment >= 0 do rest = strings.trim_space(rest[:end_comment])
		// A comment include completes the whole statement; signal via sentinel
		// handled by caller when line starts with '<!--'.
	} else {
		return "", false
	}
	if len(rest) < 2 do return "", false
	quote := rest[0]
	if quote != '"' && quote != '\'' do return "", false
	end := strings.index_byte(rest[1:], quote)
	if end < 0 do return "", false
	rel = rest[1:1 + end]
	return rel, len(rel) > 0
}

@(private = "file")
expand_hg_file :: proc(path: string, depth: int, allocator: runtime.Allocator) -> (out: string, ok: bool) {
	if depth > 16 {
		fmt.eprintfln("huginc: .hg @include nesting too deep at %s", path)
		return "", false
	}
	data, rerr := os.read_entire_file(path, allocator)
	if rerr != nil {
		fmt.eprintfln("huginc: cannot read .hg include %s: %v", path, rerr)
		return "", false
	}
	defer delete(data, allocator)
	src := string(data)
	b := strings.builder_make(allocator)
	pos := 0
	for pos < len(src) {
		end := strings.index_byte(src[pos:], '\n')
		line_end := end < 0 ? len(src) : pos + end + 1
		line := src[pos:line_end]
		if rel, hit := hg_include_target(line); hit {
			parent := parent_dir_path(path)
			inc_path := len(parent) > 0 ? join_path(parent, rel) : rel
			inc, iok := expand_hg_file(inc_path, depth + 1, allocator)
			if !iok do return "", false
			strings.write_string(&b, inc)
			if len(inc) == 0 || inc[len(inc) - 1] != '\n' do strings.write_byte(&b, '\n')
			delete(inc, allocator)
		} else {
			strings.write_string(&b, line)
		}
		pos = line_end
	}
	return strings.to_string(b), true
}

expand_hg_includes :: proc(path: string, allocator := context.allocator) -> (out: string, ok: bool) {
	return expand_hg_file(path, 0, allocator)
}
