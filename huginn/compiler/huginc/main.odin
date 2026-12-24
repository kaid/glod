// huginc — Huginn SFC compiler CLI (MVP)
//
//   huginc init <project_dir> [--name <name>] [--sdk <sdk_dir>] [--vendor]
//   huginc build [project_dir] [--sdk <sdk_dir>]
//   huginc dev [project_dir] [--port <port>] [--sdk <sdk_dir>]
//   huginc lsp [project_dir] [--sdk <sdk_dir>] [--ols <path>] [--no-ols]
//               [--print-virtual <file.hg>]
//
// Legacy explicit-path forms:
//   huginc <input.hg> <out_dir> <package_name> <core_import> <dom_import> [driver_js_import]
//   huginc project <src_dir> <out_dir> <core_import> <dom_import> [driver_js_import]
//   huginc build <src_dir> <out_dir> <out_bin> <core_import> <dom_import> [driver_js_import]
//   huginc dev <src_dir> <out_dir> <out_bin> <port> <core_import> <dom_import> [driver_js_import]
//
// Example (from repo root):
//   odin run compiler/huginc -file -- examples/sfc_counter/counter.hg \
//       examples/sfc_counter/gen components ../../../core ../../../dom ../../../drivers/js
//   odin run compiler/huginc -file -- project examples/sfc_compose/components \
//       examples/sfc_compose/gen ../../../core ../../../dom ../../../drivers/js
package main

import minify "../minify"
import "core:fmt"
import "core:compress/deflate"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"
import sfc "../sfc"

base_name :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' do return path[i + 1:]
	}
	return path
}

strip_hg :: proc(name: string) -> string {
	if strings.has_suffix(name, ".hg") do return name[:len(name) - 3]
	return name
}

make_stem :: proc(name: string) -> string {
	b := strings.builder_make()
	for i in 0..<len(name) {
		c := name[i]
		if c == '-' do c = '_'
		if c >= 'A' && c <= 'Z' do c = c - 'A' + 'a'
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

make_component_name :: proc(stem: string) -> string {
	b := strings.builder_make()
	upper_next := true
	for i in 0..<len(stem) {
		c := stem[i]
		if c == '_' {
			upper_next = true
			continue
		}
		if upper_next {
			if c >= 'a' && c <= 'z' do c = c - 'a' + 'A'
			upper_next = false
		}
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

join_path :: proc(dir, name: string) -> string {
	if len(dir) > 0 && dir[len(dir) - 1] == '/' do return strings.concatenate([]string{dir, name})
	return strings.concatenate([]string{dir, "/", name})
}

Project_Comp :: struct {
	stem:      string,
	name:      string,
	file:      string,
	rel_dir:   string,
	is_route:  bool,
	is_layout: bool,
	is_error:  bool,
	route_path: string,
	has_load:  bool,
	has_actions: bool,
	has_slot:        bool,
	has_title:       bool,
	has_page_head:   bool,
	has_form_action: bool,
	fragment_refresh: bool,
	interactive:     bool,
	has_on_mount:    bool,
	has_on_destroy:  bool,
}

Project_Source :: struct {
	rel_dir:     string,
	name:        string,
	file:        string,
	is_server:   bool,
	is_external: bool,
}

Project_Endpoint :: struct {
	pkg:        string,
	file:       string,
	rel_dir:    string,
	route_path: string,
}

strip_server_odin :: proc(name: string) -> string {
	suffix := ".server.odin"
	if strings.has_suffix(name, suffix) do return name[:len(name) - len(suffix)]
	return name
}

// Build-time asset minification (JS/CSS/SVG/WASM/PNG/JPEG). Disabled for dev builds.
g_minify: bool = true
// Drop generated code/CSS for components unreachable from routes, layouts and errors.
g_tree_shake: bool = true

Project_Asset :: struct {
	url:          string,
	content_type: string,
	load_path:    string,
	etag:         string,
	version:      string,
	compressible: bool,
}

asset_content_type :: proc(name: string) -> string {
	ext := ""
	for i := len(name) - 1; i >= 0; i -= 1 {
		if name[i] == '.' {
			ext = name[i + 1:]
			break
		}
	}
	e := strings.builder_make()
	for i in 0..<len(ext) {
		c := ext[i]
		if c >= 'A' && c <= 'Z' do c = c - 'A' + 'a'
		strings.write_byte(&e, c)
	}
	suffix := strings.to_string(e)
	switch suffix {
	case "css": return "text/css; charset=utf-8"
	case "js", "mjs": return "application/javascript; charset=utf-8"
	case "json": return "application/json; charset=utf-8"
	case "html", "htm": return "text/html; charset=utf-8"
	case "txt": return "text/plain; charset=utf-8"
	case "svg": return "image/svg+xml"
	case "png": return "image/png"
	case "jpg", "jpeg": return "image/jpeg"
	case "gif": return "image/gif"
	case "webp": return "image/webp"
	case "ico": return "image/x-icon"
	case "wasm": return "application/wasm"
	case "woff": return "font/woff"
	case "woff2": return "font/woff2"
	case "ttf": return "font/ttf"
	case "otf": return "font/otf"
	case "xml": return "application/xml"
	case "pdf": return "application/pdf"
	}
	return "application/octet-stream"
}

asset_compressible :: proc(name: string) -> bool {
	ext := ""
	for i := len(name) - 1; i >= 0; i -= 1 {
		if name[i] == '.' {
			ext = strings.to_lower(name[i + 1:], context.allocator)
			break
		}
	}
	switch ext {
	case "js", "mjs", "cjs", "css", "svg", "html", "htm", "json", "xml", "txt", "map", "wasm":
		return true
	}
	return false
}

gzip_bytes :: proc(data: []u8, allocator := context.allocator) -> (out: []u8, ok: bool) {
	buf := make([dynamic]u8, 0, len(data) / 2 + 64, allocator)
	err := deflate.compress_gzip_to_dynamic(&buf, data, .Default, {}, allocator)
	if err != nil do return nil, false
	return buf[:], true
}

collect_public_assets :: proc(
	src_dir: string,
	out_assets_dir: string,
	rel_dir: string,
	out: ^[dynamic]Project_Asset,
	allocator := context.allocator,
) {
	entries, derr := os.read_all_directory_by_path(src_dir, allocator)
	if derr != nil {
		fmt.eprintfln("huginc: cannot read public dir %s: %v", src_dir, derr)
		os.exit(1)
	}
	defer os.file_info_slice_delete(entries, allocator)
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
	for e in entries {
		if strings.has_prefix(e.name, ".") do continue
		if e.type == .Directory {
			sub_rel := len(rel_dir) == 0 ? strings.clone(e.name, allocator) : strings.concatenate([]string{rel_dir, "/", e.name}, allocator)
			defer delete(sub_rel, allocator)
			collect_public_assets(e.fullpath, out_assets_dir, sub_rel, out, allocator)
		} else {
			rel_file := len(rel_dir) == 0 ? strings.clone(e.name, allocator) : strings.concatenate([]string{rel_dir, "/", e.name}, allocator)
			url := strings.concatenate([]string{"/", rel_file}, allocator)
			data, rerr := os.read_entire_file(e.fullpath, allocator)
			if rerr != nil {
				fmt.eprintfln("huginc: cannot read %s: %v", e.fullpath, rerr)
				os.exit(1)
			}
			raw := data
			raw_owned := false
			if g_minify {
				raw = minify.asset(e.name, data, allocator)
				raw_owned = true
			}
			hash := u64(1469598103934665603)
			for b in raw {
				hash ~= u64(b)
				hash *= 1099511628211
			}
			version_raw := fmt.tprintf("%08x%08x", u32(hash >> 32), u32(hash & 0xffffffff))
			version := strings.clone(version_raw, allocator)
			etag_raw := fmt.tprintf("\"%s\"", version)
			etag := strings.clone(etag_raw, allocator)
			load_path := strings.concatenate([]string{"../assets/", rel_file, ".gen.odin"}, allocator)
			out_data := raw
			out_owned := false
			compressible := g_minify && asset_compressible(e.name)
			if compressible {
				gz, gok := gzip_bytes(raw, allocator)
				if gok {
					load_path = strings.concatenate([]string{"../assets/", rel_file, ".gen.gz"}, allocator)
					out_data = gz
					out_owned = true
				} else {
					compressible = false
				}
			}
			if !compressible {
				load_path = strings.concatenate([]string{"../assets/", rel_file, ".gen.odin"}, allocator)
				out_data = raw
				out_owned = false
			}
			dst_rel := compressible ? strings.concatenate([]string{rel_file, ".gen.gz"}, allocator) : strings.concatenate([]string{rel_file, ".gen.odin"}, allocator)
			dst := join_path(out_assets_dir, dst_rel)
			pdir := parent_dir_path(dst)
			if len(pdir) > 0 && !os.exists(pdir) {
				if mkerr := os.make_directory_all(pdir); mkerr != nil {
					fmt.eprintfln("huginc: cannot create %s: %v", pdir, mkerr)
					os.exit(1)
				}
			}
			append(out, Project_Asset{
				url          = url,
				content_type = asset_content_type(e.name),
				load_path    = load_path,
				etag         = etag,
				version      = version,
				compressible = compressible,
			})
			if werr := os.write_entire_file(dst, out_data); werr != nil {
				fmt.eprintfln("huginc: cannot write %s: %v", dst, werr)
				os.exit(1)
			}
			if out_owned do delete(out_data, allocator)
			if raw_owned do delete(raw, allocator)
			delete(data, allocator)
		}
	}
}

collect_sources :: proc(dir, rel_dir: string, out: ^[dynamic]Project_Source, allocator := context.allocator, external := false) {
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
			collect_sources(join_path(dir, e.name), child_rel, out, allocator, external)
		} else if strings.has_suffix(e.name, ".hg") || strings.has_suffix(e.name, ".server.odin") {
			append(out, Project_Source{
				rel_dir     = strings.clone(rel_dir, allocator),
				name        = strings.clone(e.name, allocator),
				file        = join_path(dir, e.name),
				is_server   = strings.has_suffix(e.name, ".server.odin"),
				is_external = external,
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

write_meta_ssr :: proc(sb: ^strings.Builder) {
	strings.write_string(sb, "\tif len(page_meta.description) > 0 {\n\t\tstrings.write_string(&html, \"<meta data-huginn-head=\\\"description\\\" name=\\\"description\\\" content=\\\"\")\n\t\t_write_html_escaped(&html, page_meta.description)\n\t\tstrings.write_string(&html, \"\\\">\")\n\t}\n")
	strings.write_string(sb, "\tif len(page_meta.canonical) > 0 {\n\t\tstrings.write_string(&html, \"<link data-huginn-head=\\\"canonical\\\" rel=\\\"canonical\\\" href=\\\"\")\n\t\t_write_html_escaped(&html, page_meta.canonical)\n\t\tstrings.write_string(&html, \"\\\">\")\n\t}\n")
	strings.write_string(sb, "\tstrings.write_string(&html, \"<meta data-huginn-head=\\\"og:title\\\" property=\\\"og:title\\\" content=\\\"\")\n\t_write_html_escaped(&html, title)\n\tstrings.write_string(&html, \"\\\">\")\n")
	strings.write_string(sb, "\tif len(page_meta.description) > 0 {\n\t\tstrings.write_string(&html, \"<meta data-huginn-head=\\\"og:description\\\" property=\\\"og:description\\\" content=\\\"\")\n\t\t_write_html_escaped(&html, page_meta.description)\n\t\tstrings.write_string(&html, \"\\\">\")\n\t}\n")
	strings.write_string(sb, "\tif len(page_meta.image) > 0 {\n\t\tstrings.write_string(&html, \"<meta data-huginn-head=\\\"og:image\\\" property=\\\"og:image\\\" content=\\\"\")\n\t\t_write_html_escaped(&html, page_meta.image)\n\t\tstrings.write_string(&html, \"\\\">\")\n\t\tstrings.write_string(&html, \"<meta data-huginn-head=\\\"twitter:card\\\" name=\\\"twitter:card\\\" content=\\\"summary_large_image\\\">\")\n\t}\n")
}

split_package_decl :: proc(src: string) -> (before_package, after_package: string, has_package: bool) {
	i := 0
	for i < len(src) {
		start := i
		j := i
		for j < len(src) && src[j] != '\n' do j += 1
		trimmed := strings.trim_space(src[start:j])
		if len(trimmed) == 0 || strings.has_prefix(trimmed, "//") || strings.has_prefix(trimmed, "/*") || strings.has_prefix(trimmed, "#") {
			i = j < len(src) ? j + 1 : j
			continue
		}
		if trimmed == "package" || strings.has_prefix(trimmed, "package ") {
			after := j < len(src) ? j + 1 : j
			return src[:start], src[after:], true
		}
		break
	}
	return "", src, false
}

write_middleware_file :: proc(out_dir, src_dir, core_import: string) -> bool {
	mw_path := join_path(src_dir, "middleware.odin")
	snippet := ""
	has_file := os.exists(mw_path)
	if has_file {
		data, rerr := os.read_entire_file(mw_path, context.allocator)
		if rerr != nil {
			fmt.eprintfln("huginc: cannot read %s: %v", mw_path, rerr)
			return false
		}
		snippet = string(data)
	}
	has_before := strings.contains(snippet, "before_request :: proc")
	has_after := strings.contains(snippet, "after_response :: proc")
	uses_hg := strings.contains(snippet, "hg.")
	server_base := server_package_from_core(core_import)
	before_package, after_package, explicit_package := split_package_decl(snippet)

	b := strings.builder_make()
	strings.write_string(&b, "#+build !js\npackage main\n\n")
	strings.write_string(&b, "import huginn_ext ")
	write_odin_string(&b, prefix_import(sibling_package_from(core_import, "ext")))
	strings.write_string(&b, "\n")
	if explicit_package {
		strings.write_string(&b, before_package)
		strings.write_string(&b, after_package)
		strings.write_string(&b, "\n\n")
	} else {
		if uses_hg {
			strings.write_string(&b, "import hg ")
			write_odin_string(&b, prefix_import(core_import))
			strings.write_string(&b, "\n")
		}
		strings.write_string(&b, "import server ")
		write_odin_string(&b, prefix_import(server_base))
		strings.write_string(&b, "\n\n")
		if len(snippet) > 0 {
			strings.write_string(&b, snippet)
			strings.write_string(&b, "\n\n")
		}
	}
	strings.write_string(&b, "_mw_before :: proc(req: ^server.Request, res: ^server.Response) -> bool {\n")
	strings.write_string(&b, "\tif huginn_ext.before_request(req, res) do return true\n")
	if has_before {
		strings.write_string(&b, "\treturn before_request(req, res)\n")
	} else {
		strings.write_string(&b, "\t_ = req\n\t_ = res\n\treturn false\n")
	}
	strings.write_string(&b, "}\n\n_mw_after :: proc(req: ^server.Request, res: ^server.Response) {\n")
	if has_after {
		strings.write_string(&b, "\tafter_response(req, res)\n")
	} else {
		strings.write_string(&b, "\t_ = req\n\t_ = res\n")
	}
	strings.write_string(&b, "\thuginn_ext.after_response(req, res)\n")
	strings.write_string(&b, "}\n")
	app_dir := join_path(out_dir, "app")
	path := join_path(app_dir, "middleware.gen.odin")
	if werr := os.write_entire_file(path, strings.to_string(b)); werr != nil {
		fmt.eprintfln("huginc: cannot write %s: %v", path, werr)
		return false
	}
	return true
}

write_extensions_file :: proc(out_dir: string, extensions: []Extension_Spec) -> bool {
	app_dir := join_path(out_dir, "app")
	b := strings.builder_make()
	strings.write_string(&b, "#+build !js\npackage main\n\n")
	for ext in extensions {
		collection := extension_collection_name(ext.name)
		alias := extension_import_alias(ext.name)
		strings.write_string(&b, "import ")
		strings.write_string(&b, alias)
		strings.write_byte(&b, ' ')
		write_odin_string(&b, strings.concatenate([]string{collection, ":", ext.pkg}, context.allocator))
		strings.write_string(&b, "\n")
	}
	strings.write_string(&b, "\n_extensions_register :: proc() {\n")
	if len(extensions) == 0 {
		strings.write_string(&b, "\t// No compile-time extensions configured.\n")
	}
	for ext in extensions {
		strings.write_string(&b, "\t")
		strings.write_string(&b, extension_import_alias(ext.name))
		strings.write_string(&b, ".register()\n")
	}
	strings.write_string(&b, "}\n")
	path := join_path(app_dir, "extensions.gen.odin")
	if werr := os.write_entire_file(path, strings.to_string(b)); werr != nil {
		fmt.eprintfln("huginc: cannot write %s: %v", path, werr)
		return false
	}
	fmt.println("generated", path)
	return true
}

gen_project_app :: proc(out_dir: string, comps: []Project_Comp, endpoints: []Project_Endpoint, assets: []Project_Asset, core_import: string, dom_import: string, driver_js_import: string, dom_source_dir := "") {
	server_base := server_package_from_core(core_import)
	server_native_base := sibling_package_from(core_import, "server/native")
	driver_native_base := sibling_package_from(core_import, "drivers/native")
	djs := len(driver_js_import) > 0 ? driver_js_import : sibling_package_from(core_import, "drivers/js")
	runes_path := join_path(out_dir, "runes.css")
	runes_embed := "../runes.css"
	runes_embed_gz := false
	has_runes := os.exists(runes_path)
	runes_etag := ""
	runes_gz_etag := ""
	runes_v := ""
	if has_runes {
		if data, rerr := os.read_entire_file(runes_path, context.allocator); rerr == nil {
			emitted := data
			if g_minify {
				text := string(data)
				mined := minify.css(text, context.allocator)
				emitted = transmute([]u8)mined
				_ = os.write_entire_file(join_path(out_dir, "runes.min.css"), emitted)
			}
			h := u64(1469598103934665603)
			for b in emitted {
				h ~= u64(b)
				h *= 1099511628211
			}
			runes_v = fmt.tprintf("%08x%08x", u32(h >> 32), u32(h & 0xffffffff))
			runes_etag = fmt.tprintf("\"%s\"", runes_v)
			if g_minify {
				if gz, gok := gzip_bytes(emitted, context.allocator); gok {
					_ = os.write_entire_file(join_path(out_dir, "runes.css.gz"), gz)
					runes_embed = "../runes.css.gz"
					runes_embed_gz = true
					gh := u64(1469598103934665603)
					for b in gz {
						gh ~= u64(b)
						gh *= 1099511628211
					}
					runes_gz_etag = fmt.tprintf("\"%08x%08x\"", u32(gh >> 32), u32(gh & 0xffffffff))
				} else {
					fmt.eprintln("huginc: failed to gzip runes.css")
					os.exit(1)
				}
			}
			delete(data)
		}
	}

	// huginn.js: build-time minify + pre-gzip so production embeds/serves the
	// compressed bytes directly instead of gzipping per request. Dev builds keep
	// the raw #load path (for debugging) when --no-minify is active.
	js_source_path := len(dom_source_dir) > 0 ? join_path(dom_source_dir, "huginn.js") : join_path(join_path(out_dir, dom_import), "huginn.js")
	js_load_path := embed_import_path(dom_import, "huginn.js")
	js_embed_gz := false
	js_v := ""
	js_gz_etag := ""
	js_raw_etag := ""
	if js_data, js_err := os.read_entire_file(js_source_path, context.allocator); js_err != nil {
		fmt.eprintfln("huginc: cannot read %s: %v", js_source_path, js_err)
		os.exit(1)
	} else {
		js_raw := js_data
		if g_minify {
			mined_js := minify.js(string(js_data), context.allocator)
			js_raw = transmute([]u8)mined_js
		}
		js_h := u64(1469598103934665603)
		for b in js_raw {
			js_h ~= u64(b)
			js_h *= 1099511628211
		}
		js_v = fmt.tprintf("%08x%08x", u32(js_h >> 32), u32(js_h & 0xffffffff))
		js_raw_etag = fmt.tprintf("\"%s\"", js_v)
		if g_minify {
			if gz, gok := gzip_bytes(js_raw, context.allocator); gok {
				_ = os.write_entire_file(join_path(out_dir, "huginn.js.gz"), gz)
				js_load_path = "../huginn.js.gz"
				js_embed_gz = true
				gh := u64(1469598103934665603)
				for b in gz {
					gh ~= u64(b)
					gh *= 1099511628211
				}
				js_gz_etag = fmt.tprintf("\"%08x%08x\"", u32(gh >> 32), u32(gh & 0xffffffff))
			} else {
				fmt.eprintln("huginc: failed to gzip huginn.js")
				os.exit(1)
			}
		}
	}

	asset_map_builder := strings.builder_make()
	strings.write_string(&asset_map_builder, "<script>window.__HUGINN_ASSETS={")
	for a, i in assets {
		if i > 0 do strings.write_byte(&asset_map_builder, ',')
		strings.write_byte(&asset_map_builder, '"')
		strings.write_string(&asset_map_builder, a.url)
		strings.write_string(&asset_map_builder, "\":\"")
		strings.write_string(&asset_map_builder, a.url)
		strings.write_string(&asset_map_builder, "?v=")
		strings.write_string(&asset_map_builder, a.version)
		strings.write_byte(&asset_map_builder, '"')
	}
	strings.write_string(&asset_map_builder, "};</script>")
	asset_map_js := strings.to_string(asset_map_builder)

	app_dir := join_path(out_dir, "app")
	if !os.exists(app_dir) {
		if err := os.make_directory_all(app_dir); err != nil {
			fmt.eprintfln("huginc: cannot create %s: %v", app_dir, err)
			os.exit(1)
		}
	}

	// ---------------- SSR main (native) ----------------
	ssr := strings.builder_make()
	strings.write_string(&ssr, "#+build !js\npackage main\n\n")
	strings.write_string(&ssr, "import \"core:fmt\"\nimport \"core:mem\"\nimport \"core:net\"\nimport \"core:os\"\nimport \"core:strings\"\n")
	strings.write_string(&ssr, "import hg ")
	write_odin_string(&ssr, prefix_import(core_import))
	strings.write_string(&ssr, "\nimport server ")
	write_odin_string(&ssr, prefix_import(server_base))
	strings.write_string(&ssr, "\nimport server_native ")
	write_odin_string(&ssr, prefix_import(server_native_base))
	strings.write_string(&ssr, "\nimport driver_native ")
	write_odin_string(&ssr, prefix_import(driver_native_base))
	strings.write_string(&ssr, "\nimport telemetry ")
	write_odin_string(&ssr, prefix_import(sibling_package_from(core_import, "telemetry")))
	strings.write_string(&ssr, "\n")
	for c in comps {
		strings.write_string(&ssr, "import c_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, " ")
		write_odin_string(&ssr, strings.concatenate([]string{"../", c.stem}))
		strings.write_string(&ssr, "\n")
	}
	for ep in endpoints {
		strings.write_string(&ssr, "import ")
		strings.write_string(&ssr, ep.pkg)
		strings.write_string(&ssr, " ")
		write_odin_string(&ssr, strings.concatenate([]string{"../", ep.pkg}))
		strings.write_string(&ssr, "\n")
	}
	// Ensure the precompressed wasm asset exists for #load at generation time; a
	// production build overwrites it with the real gzip stream before compiling
	// the native binary, while dev keeps a harmless placeholder.
	wasm_gz_path := join_path(out_dir, "app.wasm.gz")
	if !os.exists(wasm_gz_path) {
		_ = os.write_entire_file(wasm_gz_path, []u8{0})
	}
	strings.write_string(&ssr, "\n@(private=\"file\")\n_EMBED_JS_BYTES :: #load(")
	write_odin_string(&ssr, js_load_path)
	strings.write_string(&ssr, ")\n@(private=\"file\")\nJS_EMBED_GZIP :: ")
	strings.write_string(&ssr, js_embed_gz ? "true" : "false")
	strings.write_string(&ssr, "\n@(private=\"file\")\n_EMBED_WASM_GZ :: #load(")
	write_odin_string(&ssr, "../app.wasm.gz")
	strings.write_string(&ssr, ")\n@(private=\"file\")\n_EMBED_RUNES_CSS_BYTES :: ")
	if has_runes {
		strings.write_string(&ssr, "#load(")
		write_odin_string(&ssr, runes_embed)
		strings.write_string(&ssr, ")")
	} else {
		strings.write_string(&ssr, "\"\"")
	}
	strings.write_string(&ssr, "\n@(private=\"file\")\nRUNES_EMBED_GZIP :: ")
	strings.write_string(&ssr, runes_embed_gz ? "true" : "false")
	strings.write_string(&ssr, "\n@(private=\"file\")\n_JS_VERSION :: ")
	write_odin_string(&ssr, js_v)
	strings.write_string(&ssr, "\n@(private=\"file\")\n_JS_RAW_ETAG :: ")
	write_odin_string(&ssr, js_raw_etag)
	strings.write_string(&ssr, "\n@(private=\"file\")\n_JS_GZ_ETAG :: ")
	write_odin_string(&ssr, js_embed_gz ? js_gz_etag : js_raw_etag)
	strings.write_string(&ssr, "\n@(private=\"file\")\n_RUNES_CSS_VERSION :: ")
	write_odin_string(&ssr, runes_v)
	strings.write_string(&ssr, "\n@(private=\"file\")\n_runes_css_etag :: ")
	write_odin_string(&ssr, runes_etag)
	strings.write_string(&ssr, "\n@(private=\"file\")\n_RUNES_CSS_GZ_ETAG :: ")
	write_odin_string(&ssr, runes_embed_gz ? runes_gz_etag : runes_etag)
	strings.write_string(&ssr, "\n@(private=\"file\")\nHUGINN_ASSET_MAP_JS :: ")
	write_odin_string(&ssr, asset_map_js)
	strings.write_string(&ssr, "\nrunes_css_gz_headers := [5]server.Header{{name = \"Content-Type\", value = \"text/css; charset=utf-8\"}, {name = \"Content-Encoding\", value = \"gzip\"}, {name = \"Cache-Control\", value = \"no-cache\"}, {name = \"ETag\", value = _RUNES_CSS_GZ_ETAG}, {name = \"Vary\", value = \"Accept-Encoding\"}}\nrunes_css_gz_long_headers := [5]server.Header{{name = \"Content-Type\", value = \"text/css; charset=utf-8\"}, {name = \"Content-Encoding\", value = \"gzip\"}, {name = \"Cache-Control\", value = \"public, max-age=31536000, immutable\"}, {name = \"ETag\", value = _RUNES_CSS_GZ_ETAG}, {name = \"Vary\", value = \"Accept-Encoding\"}}\nrunes_css_raw_headers := [4]server.Header{{name = \"Content-Type\", value = \"text/css; charset=utf-8\"}, {name = \"Cache-Control\", value = \"no-cache\"}, {name = \"ETag\", value = _runes_css_etag}, {name = \"Vary\", value = \"Accept-Encoding\"}}\nrunes_css_raw_long_headers := [4]server.Header{{name = \"Content-Type\", value = \"text/css; charset=utf-8\"}, {name = \"Cache-Control\", value = \"public, max-age=31536000, immutable\"}, {name = \"ETag\", value = _runes_css_etag}, {name = \"Vary\", value = \"Accept-Encoding\"}}\n")
	strings.write_string(&ssr, "js_gz_headers := [5]server.Header{{name = \"Content-Type\", value = \"application/javascript; charset=utf-8\"}, {name = \"Content-Encoding\", value = \"gzip\"}, {name = \"Cache-Control\", value = \"no-cache\"}, {name = \"ETag\", value = _JS_GZ_ETAG}, {name = \"Vary\", value = \"Accept-Encoding\"}}\njs_gz_long_headers := [5]server.Header{{name = \"Content-Type\", value = \"application/javascript; charset=utf-8\"}, {name = \"Content-Encoding\", value = \"gzip\"}, {name = \"Cache-Control\", value = \"public, max-age=31536000, immutable\"}, {name = \"ETag\", value = _JS_GZ_ETAG}, {name = \"Vary\", value = \"Accept-Encoding\"}}\njs_raw_headers := [4]server.Header{{name = \"Content-Type\", value = \"application/javascript; charset=utf-8\"}, {name = \"Cache-Control\", value = \"no-cache\"}, {name = \"ETag\", value = _JS_RAW_ETAG}, {name = \"Vary\", value = \"Accept-Encoding\"}}\njs_raw_long_headers := [4]server.Header{{name = \"Content-Type\", value = \"application/javascript; charset=utf-8\"}, {name = \"Cache-Control\", value = \"public, max-age=31536000, immutable\"}, {name = \"ETag\", value = _JS_RAW_ETAG}, {name = \"Vary\", value = \"Accept-Encoding\"}}\n")
	for a, i in assets {
		strings.write_string(&ssr, "@(private=\"file\")\n_asset_")
		strings.write_string(&ssr, fmt.tprintf("%d", i))
		strings.write_string(&ssr, " :: #load(")
		write_odin_string(&ssr, a.load_path)
		strings.write_string(&ssr, ")\n")
		strings.write_string(&ssr, "@(private=\"file\")\n_asset_etag_")
		strings.write_string(&ssr, fmt.tprintf("%d", i))
		strings.write_string(&ssr, " :: ")
		write_odin_string(&ssr, a.etag)
		strings.write_string(&ssr, "\n@(private=\"file\")\n_asset_version_")
		strings.write_string(&ssr, fmt.tprintf("%d", i))
		strings.write_string(&ssr, " :: ")
		write_odin_string(&ssr, a.version)
		strings.write_string(&ssr, "\n")
		if a.compressible {
			strings.write_string(&ssr, "_asset_headers_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, " := [4]server.Header{{name = \"Content-Type\", value = ")
			write_odin_string(&ssr, a.content_type)
			strings.write_string(&ssr, "}, {name = \"Cache-Control\", value = \"no-cache\"}, {name = \"ETag\", value = _asset_etag_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, "}, {name = \"Vary\", value = \"Accept-Encoding\"}}\n_asset_long_headers_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, " := [4]server.Header{{name = \"Content-Type\", value = ")
			write_odin_string(&ssr, a.content_type)
			strings.write_string(&ssr, "}, {name = \"Cache-Control\", value = \"public, max-age=31536000, immutable\"}, {name = \"ETag\", value = _asset_etag_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, "}, {name = \"Vary\", value = \"Accept-Encoding\"}}\n")
		} else {
			strings.write_string(&ssr, "_asset_headers_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, " := [3]server.Header{{name = \"Content-Type\", value = ")
			write_odin_string(&ssr, a.content_type)
			strings.write_string(&ssr, "}, {name = \"Cache-Control\", value = \"no-cache\"}, {name = \"ETag\", value = _asset_etag_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, "}}\n_asset_long_headers_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, " := [3]server.Header{{name = \"Content-Type\", value = ")
			write_odin_string(&ssr, a.content_type)
			strings.write_string(&ssr, "}, {name = \"Cache-Control\", value = \"public, max-age=31536000, immutable\"}, {name = \"ETag\", value = _asset_etag_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, "}}\n")
		}
	}
	build_id := os.get_env("HUGINN_BUILD_ID", context.allocator)
	if len(build_id) == 0 do build_id = "dev"
	dev_mode := os.get_env("HUGINN_DEV_MODE", context.allocator)
	if len(dev_mode) == 0 do dev_mode = "full"
	reload_token := strings.concatenate([]string{build_id, "|", dev_mode}, context.allocator)
	strings.write_string(&ssr, "HUGINN_DEV :: #config(HUGINN_DEV, false)\nDEV_RELOAD_TOKEN :: ")
	write_odin_string(&ssr, reload_token)
	strings.write_string(&ssr, "\nDEV_HMR_EVENT :: ")
	hmr_event := strings.concatenate([]string{"retry: 250\ndata: ", reload_token, "\n\n"}, context.allocator)
	write_odin_string(&ssr, hmr_event)
	delete(hmr_event, context.allocator)
	interactive_js := strings.builder_make()
	strings.write_byte(&interactive_js, '[')
	first_interactive := true
	for c in comps {
		if !c.interactive do continue
		if !first_interactive do strings.write_byte(&interactive_js, ',')
		strings.write_byte(&interactive_js, '\'')
		strings.write_string(&interactive_js, c.name)
		strings.write_byte(&interactive_js, '\'')
		first_interactive = false
	}
	strings.write_byte(&interactive_js, ']')
	strings.write_string(&ssr, "\nHUGINN_INTERACTIVE_JS :: ")
	write_odin_string(&ssr, strings.to_string(interactive_js))
	strings.write_string(&ssr, "\n")
	strings.write_string(&ssr, `
App :: struct {
	net: hg.Net_Capability,
	table: server.Action_Table,
}

html_headers := [1]server.Header{{name = "Content-Type", value = "text/html; charset=utf-8"}}
wasm_headers := [3]server.Header{{name = "Content-Type", value = "application/wasm"}, {name = "Cache-Control", value = "no-cache"}, {name = "Vary", value = "Accept-Encoding"}}
wasm_gz_headers := [4]server.Header{{name = "Content-Type", value = "application/wasm"}, {name = "Content-Encoding", value = "gzip"}, {name = "Vary", value = "Accept-Encoding"}, {name = "Cache-Control", value = "no-cache"}}

@(private="file")
_js_raw_cache: []u8
@(private="file")
_runes_css_raw_cache: []u8
@(private="file")
_wasm_etag: string
@(private="file")
_wasm_gz_etag: string
@(private="file")
_wasm_v: string
@(private="file")
_etags_ready: bool

@(private="file")
_static_hash :: proc(data: []u8) -> string {
	h := u64(1469598103934665603)
	for b in data {
		h ~= u64(b)
		h *= 1099511628211
	}
	return fmt.tprintf("%08x%08x", u32(h >> 32), u32(h & 0xffffffff))
}

@(private="file")
_static_etag :: proc(data: []u8) -> string {
	return strings.concatenate([]string{"\"", _static_hash(data), "\""}, context.allocator)
}

@(private="file")
_get_js_raw :: proc() -> ([]u8, bool) {
	if !JS_EMBED_GZIP do return _EMBED_JS_BYTES, true
	if _js_raw_cache != nil do return _js_raw_cache, true
	raw, ok := server.gunzip_bytes(_EMBED_JS_BYTES, context.allocator)
	if !ok do return nil, false
	_js_raw_cache = raw
	return raw, true
}

@(private="file")
_get_runes_css_raw :: proc() -> ([]u8, bool) {
	if !RUNES_EMBED_GZIP do return _EMBED_RUNES_CSS_BYTES, true
	if _runes_css_raw_cache != nil do return _runes_css_raw_cache, true
	raw, ok := server.gunzip_bytes(_EMBED_RUNES_CSS_BYTES, context.allocator)
	if !ok do return nil, false
	_runes_css_raw_cache = raw
	return raw, true
}

@(private="file")
_ensure_static_etags :: proc() {
	if _etags_ready do return
	_wasm_gz_etag = _static_etag(_EMBED_WASM_GZ)
	raw, ok := server.gunzip_bytes(_EMBED_WASM_GZ)
	if ok {
		_wasm_v = _static_hash(raw)
		_wasm_etag = strings.concatenate([]string{"\"", _wasm_v, "\""}, context.allocator)
		delete(raw)
	} else {
		_wasm_etag = _wasm_gz_etag
	}
	_etags_ready = true
}

@(private="file")
_app_action_fallback :: proc(user: rawptr, req: ^server.Request, res: ^server.Response, name: string, body: []u8, allocator: mem.Allocator) -> (resp: []u8, ok: bool, found: bool) {
	_ = user
	_ = req
	_ = res
	_ = name
	_ = body
	_ = allocator
`)
	for c in comps {
		if !c.has_actions do continue
		strings.write_string(&ssr, "\tif r, o, f := c_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ".huginn_action_fallback(nil, req, res, name, body, allocator); f do return r, o, true\n")
	}
	strings.write_string(&ssr, `	return nil, false, false
}

@(private="file")
_all_styles :: proc() -> string {
	b := strings.builder_make()
`)
	if has_runes {
		strings.write_string(&ssr, "\tstrings.write_string(&b, \"@layer huginn.sfc {\")\n")
	}
	for c in comps {
		strings.write_string(&ssr, "\tstrings.write_string(&b, c_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ".style_")
		strings.write_string(&ssr, c.name)
		strings.write_string(&ssr, "())\n")
	}
	if has_runes {
		strings.write_string(&ssr, "\tstrings.write_string(&b, \"}\")\n")
	}
	strings.write_string(&ssr, "\treturn strings.to_string(b)\n}\n\n")
	strings.write_string(&ssr, `@(private="file")
_write_html_escaped :: proc(sb: ^strings.Builder, s: string) {
	for i in 0..<len(s) {
		c := s[i]
		switch c {
		case '&': strings.write_string(sb, "&amp;")
		case '<': strings.write_string(sb, "&lt;")
		case '>': strings.write_string(sb, "&gt;")
		case '"': strings.write_string(sb, "&quot;")
		case:     strings.write_byte(sb, c)
		}
	}
}

`)

	root_error := Project_Comp{}
	has_root_error := false
	for c in comps {
		if c.is_error && len(c.rel_dir) == 0 {
			root_error = c
			has_root_error = true
			break
		}
	}

	for c in comps {
		if !c.is_route do continue
		route_error, route_has_error := select_route_error(comps[:], c.rel_dir)
		route_err_fn := route_has_error ? fmt.tprintf("_render_error_%s", route_error.stem) : ""
		strings.write_string(&ssr, "_Stream_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, " :: struct {\n\tctx: ^c_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ".State,\n\tprops: []u8,\n\tsuffix: string,\n\tchunk: []u8,\n\tpos: int,\n\tstep: int,\n\twaits: int,\n\tpatch_mode: bool,\n}\n\n")
		strings.write_string(&ssr, "_stream_next_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, " :: proc(user: rawptr, allocator: mem.Allocator) -> (chunk: []u8, done: bool, failed: bool) {\n\t_ = allocator\n\tst := cast(^_Stream_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ")user\n\tif st == nil do return nil, true, false\n\tif st.step == 0 && hg.has_pending_fetches() {\n\t\tst.waits += 1\n\t\tif st.waits < 600 do return nil, false, false\n\t}\n\tif st.step == 0 {\n\t\t_page_span := telemetry.begin_child_named(\"page.render\")\n\t\tinner := strings.builder_make()\n\t\tc_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ".ssr_")
		strings.write_string(&ssr, c.name)
		strings.write_string(&ssr, "(&inner, st.ctx)\n\t\tisland := strings.builder_make()\n\t\tserver.render_route_island(&island, ")
		write_odin_string(&ssr, c.name)
		strings.write_string(&ssr, ", st.props, strings.to_string(inner))\n\t\ttelemetry.span_end(_page_span)\n\t\tif st.patch_mode {\n\t\t\t_script := server.island_patch_chunked_script(")
		write_odin_string(&ssr, c.name)
		strings.write_string(&ssr, ", strings.to_string(island))\n\t\t\tst.chunk = transmute([]u8)_script\n\t\t} else {\n\t\t\tst.chunk = transmute([]u8)strings.to_string(island)\n\t\t}\n\t\tst.pos = 0\n\t\tst.step = 1\n\t}\n\tif st.step == 1 {\n\t\tif st.pos < len(st.chunk) {\n\t\t\tend := st.pos + 16384\n\t\t\tif end > len(st.chunk) do end = len(st.chunk)\n\t\t\tchunk = st.chunk[st.pos:end]\n\t\t\tst.pos = end\n\t\t\treturn chunk, false, false\n\t\t}\n\t\tst.step = 2\n\t}\n\tif st.step == 2 {\n\t\tst.step = 3\n\t\treturn transmute([]u8)st.suffix, true, false\n\t}\n\treturn nil, true, false\n}\n\n")
		strings.write_string(&ssr, "_stream_release_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, " :: proc(user: rawptr, allocator: mem.Allocator) {\n\tif user != nil do free(user, allocator)\n}\n\n")
		strings.write_string(&ssr, "render_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, " :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {\n")
		strings.write_string(&ssr, "\tenv := hg.get_env()\n\tscope := env.current_scope\n")
		if c.has_form_action {
			strings.write_string(&ssr, "\tif req.method == .POST {\n\t\tif c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".huginn_form_action(req, res) do return\n\t}\n")
		}
		strings.write_string(&ssr, "\t_response_status := res.status\n")
		if c.has_load {
			strings.write_string(&ssr, "\tpage_load_span := telemetry.begin_child_named(\"page.load\")\n\tlreq := hg.Load_Request{path = req.path, params = params, query = req.query, locals = req.locals}\n\tprops, lerr := c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".load(&lreq)\n\tif len(lerr) > 0 {\n")
			if route_has_error {
				strings.write_string(&ssr, "\t\t")
				strings.write_string(&ssr, route_err_fn)
				strings.write_string(&ssr, "(req, res, params, 500, lerr)\n")
			} else {
				strings.write_string(&ssr, "\t\tres.status = 500\n\t\tres.body = transmute([]u8)lerr\n")
			}
			strings.write_string(&ssr, "\t\ttelemetry.span_end(page_load_span)\n\t\treturn\n\t}\n\ttelemetry.span_end(page_load_span)\n")
		} else {
			strings.write_string(&ssr, "\t_ = req\n\t_ = params\n\tprops := c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".Props{}\n")
		}
		strings.write_string(&ssr, "\tpage_setup_span := telemetry.begin_child_named(\"page.setup\")\n\tctx := new(c_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ".State, hg.allocator(scope))\n\tc_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ".setup(ctx, props)\n")
		strings.write_string(&ssr, "\tw := hg.writer_init()\n\t_ = hg.encode_typed(&w, &props)\n")
		if c.has_page_head {
			strings.write_string(&ssr, "\tpage_meta := c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".page_head(ctx)\n\ttitle := len(page_meta.title) > 0 ? page_meta.title : \"Huginn\"\n")
		} else if c.has_title {
			strings.write_string(&ssr, "\ttitle := c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".head_title(ctx)\n")
		} else {
			strings.write_string(&ssr, "\ttitle := \"Huginn\"\n")
		}
		strings.write_string(&ssr, "\ttelemetry.span_end(page_setup_span)\n\t_frag_requested := false\n\tif _frag, _fok := server.header_get(req.headers, \"X-Huginn-Fragment\"); _fok && _frag == \"1\" { _frag_requested = true }\n")
		route_layouts := make([dynamic]Project_Comp, context.allocator)
		for l in comps {
			if l.is_layout && dir_is_ancestor(l.rel_dir, c.rel_dir) do append(&route_layouts, l)
		}
		slice.sort_by(route_layouts[:], proc(a, b: Project_Comp) -> bool {
			return path_depth(a.rel_dir) > path_depth(b.rel_dir)
		})
		refresh_layouts := false
		for l in route_layouts {
			if l.fragment_refresh do refresh_layouts = true
		}
		layout_names_b := strings.builder_make()
		for l, li in route_layouts {
			if li > 0 do strings.write_byte(&layout_names_b, ',')
			strings.write_string(&layout_names_b, l.name)
		}
		layout_names := strings.to_string(layout_names_b)
		if !refresh_layouts {
			strings.write_string(&ssr, "\tif _frag_requested {\n\t\t_frag_page_span := telemetry.begin_child_named(\"page.render\")\n\t\tinner := strings.builder_make()\n\t\tc_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".ssr_")
			strings.write_string(&ssr, c.name)
			strings.write_string(&ssr, "(&inner, ctx)\n\t\tisland_0 := strings.builder_make()\n\t\tserver.render_route_island(&island_0, ")
			write_odin_string(&ssr, c.name)
			strings.write_string(&ssr, ", hg.writer_bytes(&w), strings.to_string(inner))\n\t\ttelemetry.span_end(_frag_page_span)\n\t\t{\n\t\t\thtml := strings.builder_make()\n\t\t\tstrings.write_string(&html, \"<template data-huginn-head><title>\")\n\t\t\t_write_html_escaped(&html, title)\n\t\t\tstrings.write_string(&html, \"</title>\")\n")
			if c.has_page_head {
				write_meta_ssr(&ssr)
			}
			strings.write_string(&ssr, "\t\t\tstrings.write_string(&html, \"<meta name=\\\"huginn-fragment-layouts\\\" content=\\\"")
			strings.write_string(&ssr, layout_names)
			strings.write_string(&ssr, "\\\">\")\n")
			strings.write_string(&ssr, "\t\t\tstrings.write_string(&html, \"</template>\")\n\t\t\tstrings.write_string(&html, strings.to_string(island_0))\n\t\t\tres.status = _response_status\n\t\t\tserver.set_header(res, \"Content-Type\", \"text/html; charset=utf-8\")\n\t\t\tserver.set_header(res, \"X-Huginn-Fragment\", \"1\")\n\t\t\tserver.set_header(res, \"Vary\", \"X-Huginn-Fragment\")\n\t\t\tres.body = transmute([]u8)strings.to_string(html)\n\t\t\treturn\n\t\t}\n\t}\n")
		}
		for l, li in route_layouts {
			idx := li + 1
			prev := li
			pn := fmt.tprintf("layout_props_%d", li)
			cn := fmt.tprintf("layout_ctx_%d", li)
			wn := fmt.tprintf("layout_w_%d", li)
			inner_n := fmt.tprintf("layout_inner_%d", li)
			island := fmt.tprintf("island_%d", idx)
			layout_load_span := fmt.tprintf("layout_load_span_%d", li)
			layout_render_span := fmt.tprintf("layout_render_span_%d", li)
			strings.write_string(&ssr, "\t")
			strings.write_string(&ssr, layout_load_span)
			strings.write_string(&ssr, " := telemetry.begin_child_named(\"layout.load\")\n\t")
			strings.write_string(&ssr, pn)
			if l.has_load {
				strings.write_string(&ssr, ", layout_err_")
				strings.write_string(&ssr, fmt.tprintf("%d", li))
				strings.write_string(&ssr, " := c_")
				strings.write_string(&ssr, l.stem)
				strings.write_string(&ssr, ".load(&hg.Load_Request{path = req.path, params = params, query = req.query, locals = req.locals})\n")
				strings.write_string(&ssr, "\tif len(layout_err_")
				strings.write_string(&ssr, fmt.tprintf("%d", li))
				strings.write_string(&ssr, ") > 0 {\n")
				if route_has_error {
					strings.write_string(&ssr, "\t\t")
					strings.write_string(&ssr, route_err_fn)
					strings.write_string(&ssr, "(req, res, params, 500, layout_err_")
					strings.write_string(&ssr, fmt.tprintf("%d", li))
					strings.write_string(&ssr, ")\n")
				} else {
					strings.write_string(&ssr, "\t\tres.status = 500\n\t\tres.body = transmute([]u8)layout_err_")
					strings.write_string(&ssr, fmt.tprintf("%d", li))
					strings.write_string(&ssr, ")\n")
				}
				strings.write_string(&ssr, "\t\ttelemetry.span_end(")
				strings.write_string(&ssr, layout_load_span)
				strings.write_string(&ssr, ")\n\t\treturn\n\t}\n\t")
			} else {
				strings.write_string(&ssr, " := c_")
				strings.write_string(&ssr, l.stem)
				strings.write_string(&ssr, ".Props{}\n\t")
			}
			strings.write_string(&ssr, cn)
			strings.write_string(&ssr, " := new(c_")
			strings.write_string(&ssr, l.stem)
			strings.write_string(&ssr, ".State, hg.allocator(scope))\n\tc_")
			strings.write_string(&ssr, l.stem)
			strings.write_string(&ssr, ".setup(")
			strings.write_string(&ssr, cn)
			strings.write_string(&ssr, ", ")
			strings.write_string(&ssr, pn)
			strings.write_string(&ssr, ")\n\t")
			strings.write_string(&ssr, wn)
			strings.write_string(&ssr, " := hg.writer_init()\n\t_ = hg.encode_typed(&")
			strings.write_string(&ssr, wn)
			strings.write_string(&ssr, ", &")
			strings.write_string(&ssr, pn)
			strings.write_string(&ssr, ")\n\ttelemetry.span_end(")
			strings.write_string(&ssr, layout_load_span)
			strings.write_string(&ssr, ")\n\t")
			strings.write_string(&ssr, layout_render_span)
			strings.write_string(&ssr, " := telemetry.begin_child_named(\"layout.render\")\n\t")
			strings.write_string(&ssr, inner_n)
			strings.write_string(&ssr, " := strings.builder_make()\n\tc_")
			strings.write_string(&ssr, l.stem)
			strings.write_string(&ssr, ".ssr_")
			strings.write_string(&ssr, l.name)
			strings.write_string(&ssr, "(&")
			strings.write_string(&ssr, inner_n)
			strings.write_string(&ssr, ", ")
			strings.write_string(&ssr, cn)
			strings.write_string(&ssr, ", ")
			if li == 0 {
				write_odin_string(&ssr, "__HUGINN_ROUTE_SLOT__")
			} else {
				strings.write_string(&ssr, "strings.to_string(island_")
				strings.write_string(&ssr, fmt.tprintf("%d", prev))
				strings.write_string(&ssr, ")")
			}
			strings.write_string(&ssr, ")\n\t")
			strings.write_string(&ssr, island)
			strings.write_string(&ssr, " := strings.builder_make()\n\tserver.render_layout_island(&")
			strings.write_string(&ssr, island)
			strings.write_string(&ssr, ", ")
			write_odin_string(&ssr, l.name)
			strings.write_string(&ssr, ", hg.writer_bytes(&")
			strings.write_string(&ssr, wn)
			strings.write_string(&ssr, "), strings.to_string(")
			strings.write_string(&ssr, inner_n)
			strings.write_string(&ssr, "))\n\ttelemetry.span_end(")
			strings.write_string(&ssr, layout_render_span)
			strings.write_string(&ssr, ")\n")
		}
		outer_idx := len(route_layouts)
		has_layouts := outer_idx > 0
		delete(route_layouts)
		if refresh_layouts {
			strings.write_string(&ssr, "\tif _frag_requested {\n\t\t_frag_page_span := telemetry.begin_child_named(\"page.render\")\n\t\tinner := strings.builder_make()\n\t\tc_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".ssr_")
			strings.write_string(&ssr, c.name)
			strings.write_string(&ssr, "(&inner, ctx)\n\t\troute_island := strings.builder_make()\n\t\tserver.render_route_island(&route_island, ")
			write_odin_string(&ssr, c.name)
			strings.write_string(&ssr, ", hg.writer_bytes(&w), strings.to_string(inner))\n\t\ttelemetry.span_end(_frag_page_span)\n\t\t{\n\t\t\thtml := strings.builder_make()\n\t\t\tstrings.write_string(&html, \"<template data-huginn-head><title>\")\n\t\t\t_write_html_escaped(&html, title)\n\t\t\tstrings.write_string(&html, \"</title>\")\n")
			if c.has_page_head {
				write_meta_ssr(&ssr)
			}
			strings.write_string(&ssr, "\t\t\tstrings.write_string(&html, \"<meta name=\\\"huginn-fragment-layouts\\\" content=\\\"")
			strings.write_string(&ssr, layout_names)
			strings.write_string(&ssr, "\\\">\")\n")
			strings.write_string(&ssr, "\t\t\tstrings.write_string(&html, \"</template>\")\n\t\t\t_frag_outer := strings.to_string(island_")
			strings.write_string(&ssr, fmt.tprintf("%d", outer_idx))
			strings.write_string(&ssr, ")\n\t\t\t_frag_slot := strings.index(_frag_outer, \"__HUGINN_ROUTE_SLOT__\")\n\t\t\tif _frag_slot >= 0 {\n\t\t\t\tstrings.write_string(&html, _frag_outer[:_frag_slot])\n\t\t\t\tstrings.write_string(&html, strings.to_string(route_island))\n\t\t\t\tstrings.write_string(&html, _frag_outer[_frag_slot + len(\"__HUGINN_ROUTE_SLOT__\"):])\n\t\t\t} else {\n\t\t\t\tstrings.write_string(&html, _frag_outer)\n\t\t\t}\n\t\t\tres.status = _response_status\n\t\t\tserver.set_header(res, \"Content-Type\", \"text/html; charset=utf-8\")\n\t\t\tserver.set_header(res, \"X-Huginn-Fragment\", \"1\")\n\t\t\tserver.set_header(res, \"Vary\", \"X-Huginn-Fragment\")\n\t\t\tres.body = transmute([]u8)strings.to_string(html)\n\t\t\treturn\n\t\t}\n\t}\n")
		}
		strings.write_string(&ssr, "\tresponse_prepare_span := telemetry.begin_child_named(\"response.prepare\")\n\thtml := strings.builder_make()\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"<!doctype html><html><head><meta charset=\\\"utf-8\\\"><title>\")\n")
		strings.write_string(&ssr, "\t_write_html_escaped(&html, title)\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"</title>\")\n")
		if c.has_page_head {
			write_meta_ssr(&ssr)
		}
		if has_runes {
			strings.write_string(&ssr, "\tstrings.write_string(&html, \"<link rel=\\\"stylesheet\\\" href=\\\"\")\n")
			strings.write_string(&ssr, "\tstrings.write_string(&html, server.asset_url(\"/runes.css\"))\n")
			strings.write_string(&ssr, "\tstrings.write_string(&html, \"\\\">\")\n")
		}
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"<style data-huginn-styles>\")\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, _all_styles())\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"</style>\")\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, HUGINN_ASSET_MAP_JS)\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"</head>\")\n")
		if has_layouts {
			strings.write_string(&ssr, "\t_outer := strings.to_string(island_")
			strings.write_string(&ssr, fmt.tprintf("%d", outer_idx))
			strings.write_string(&ssr, ")\n\t_slot_idx := strings.index(_outer, \"__HUGINN_ROUTE_SLOT__\")\n\t_body_prefix := _slot_idx >= 0 ? _outer[:_slot_idx] : _outer\n\t_body_suffix := _slot_idx >= 0 ? _outer[_slot_idx + len(\"__HUGINN_ROUTE_SLOT__\"):] : \"\"\n")
		} else {
			strings.write_string(&ssr, "\t_body_prefix := \"\"\n\t_body_suffix := \"\"\n")
		}
		strings.write_string(&ssr, "\tprefix_b := strings.builder_make()\n\tstrings.write_string(&prefix_b, strings.to_string(html))\n\tstrings.write_string(&prefix_b, \"<body>\")\n\tstrings.write_string(&prefix_b, _body_prefix)\n\tstrings.builder_reset(&html)\n\tstrings.write_string(&html, _body_suffix)\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"<script src=\\\"\")\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, server.asset_url(\"/huginn.js\"))\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"\\\"></script><script>Huginn.load(\\\"\")\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, server.asset_url(\"/app.wasm\"))\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"\\\",{interactive:\")\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, HUGINN_INTERACTIVE_JS)\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"});</script>\")\n")
		strings.write_string(&ssr, "\tif HUGINN_DEV {\n\t\tstrings.write_string(&html, \"<script>(function(){function saveHmrState(){try{var d=document,fs=[],eds=[];var ns=d.querySelectorAll('input[name],textarea[name],select[name]');for(var i=0;i<ns.length;i++){var e=ns[i];var f=e.form?e.form.getAttribute('action')||'':'';fs.push({f:f,n:e.name,t:e.type||'',v:e.value||'',c:(e.type==='checkbox'||e.type==='radio')?!!e.checked:null});}var cs=d.querySelectorAll('[contenteditable=true]');for(var j=0;j<cs.length;j++)eds.push(cs[j].innerHTML);sessionStorage.setItem('__huginn_hmr_state',JSON.stringify({u:location.pathname+location.search,fs:fs,eds:eds}));}catch(e){}}function restoreHmrState(){try{var raw=sessionStorage.getItem('__huginn_hmr_state');if(!raw)return;sessionStorage.removeItem('__huginn_hmr_state');var st=JSON.parse(raw);if(!st||st.u!==location.pathname+location.search)return;var ns=document.querySelectorAll('input[name],textarea[name],select[name]');for(var i=0;i<st.fs.length&&i<ns.length;i++){var s=st.fs[i],e=ns[i];if(!s||!e||e.name!==s.n)continue;if(s.c!==null){e.checked=s.c;}else{e.value=s.v;}try{e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));}catch(x){}}var cs=document.querySelectorAll('[contenteditable=true]');for(var j=0;j<st.eds.length&&j<cs.length;j++){cs[j].innerHTML=st.eds[j];try{cs[j].dispatchEvent(new Event('input',{bubbles:true}));}catch(x){}}}catch(e){}}restoreHmrState();var v=null;function refreshCss(token){var links=document.querySelectorAll('link[rel=stylesheet][href]');for(var i=0;i<links.length;i++){var l=links[i];try{var u=new URL(l.getAttribute('href'),location.href);if(u.origin!==location.origin)continue;u.searchParams.set('__huginn_hmr',token);l.setAttribute('href',u.pathname+u.search)}catch(e){}}fetch('/__huginn_styles',{cache:'no-store'}).then(function(r){return r.ok?r.text():''}).then(function(css){var el=document.querySelector('style[data-huginn-styles]');if(!el){el=document.createElement('style');el.setAttribute('data-huginn-styles','');if(document.head)document.head.appendChild(el)}if(el)el.textContent=css}).catch(function(){})}function apply(t){var p=(t||'').split('|');var token=p[0];var mode=p[1]||'full';if(!token)return;if(v===null){v=token;return}if(token===v)return;if(mode==='assets'){v=token;refreshCss(token)}else{saveHmrState();location.reload()}}if(window.EventSource){var es=new EventSource('/__huginn_hmr');es.onmessage=function(e){apply(e.data)}}else{setInterval(function(){fetch('/__huginn_reload',{cache:'no-store'}).then(function(r){return r.text()}).then(apply).catch(function(){})},1000)}})();</script>\")\n\t}\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"</body></html>\")\n")
		strings.write_string(&ssr, "\t_pending := hg.has_pending_fetches()\n\tif _pending {\n\t\t_fb_page_span := telemetry.begin_child_named(\"page.render\")\n\t\t_fb_inner := strings.builder_make()\n\t\tc_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ".ssr_")
		strings.write_string(&ssr, c.name)
		strings.write_string(&ssr, "(&_fb_inner, ctx)\n\t\t_fb_island := strings.builder_make()\n\t\tserver.render_route_island(&_fb_island, ")
		write_odin_string(&ssr, c.name)
		strings.write_string(&ssr, ", hg.writer_bytes(&w), strings.to_string(_fb_inner))\n\t\tstrings.write_string(&prefix_b, strings.to_string(_fb_island))\n\t\ttelemetry.span_end(_fb_page_span)\n\t}\n")
		strings.write_string(&ssr, "\tst := new(_Stream_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ", res.allocator)\n\tst.ctx = ctx\n\tst.props = hg.writer_bytes(&w)\n\tst.suffix = strings.to_string(html)\n\tst.step = 0\n\tst.patch_mode = _pending\n\tserver.respond_html_stream_deferred(req, res, strings.to_string(prefix_b), _response_status, html_headers[:], rawptr(st), _stream_next_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ", _stream_release_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ")\n\ttelemetry.span_end(response_prepare_span)\n}\n\n")
	}

	for ec in comps {
		if !ec.is_error do continue
		fn := fmt.tprintf("_render_error_%s", ec.stem)
		strings.write_string(&ssr, fn)
		strings.write_string(&ssr, " :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param, status: int, message: string) {\n")
		strings.write_string(&ssr, "\tenv := hg.get_env()\n\tscope := env.current_scope\n\t_ = req\n\t_ = params\n")
		strings.write_string(&ssr, "\tprops := c_")
		strings.write_string(&ssr, ec.stem)
		strings.write_string(&ssr, ".Props{status = status, message = message}\n")
		strings.write_string(&ssr, "\tctx := new(c_")
		strings.write_string(&ssr, ec.stem)
		strings.write_string(&ssr, ".State, hg.allocator(scope))\n\tc_")
		strings.write_string(&ssr, ec.stem)
		strings.write_string(&ssr, ".setup(ctx, props)\n")
		strings.write_string(&ssr, "\tw := hg.writer_init()\n\t_ = hg.encode_typed(&w, &props)\n")
		strings.write_string(&ssr, "\tinner := strings.builder_make()\n\tc_")
		strings.write_string(&ssr, ec.stem)
		strings.write_string(&ssr, ".ssr_")
		strings.write_string(&ssr, ec.name)
		strings.write_string(&ssr, "(&inner, ctx)\n")
		strings.write_string(&ssr, "\tisland_0 := strings.builder_make()\n\tserver.render_route_island(&island_0, ")
		write_odin_string(&ssr, ec.name)
		strings.write_string(&ssr, ", hg.writer_bytes(&w), strings.to_string(inner))\n")
		if ec.has_page_head {
			strings.write_string(&ssr, "\tpage_meta := c_")
			strings.write_string(&ssr, ec.stem)
			strings.write_string(&ssr, ".page_head(ctx)\n\ttitle := len(page_meta.title) > 0 ? page_meta.title : \"Huginn\"\n")
		} else if ec.has_title {
			strings.write_string(&ssr, "\ttitle := c_")
			strings.write_string(&ssr, ec.stem)
			strings.write_string(&ssr, ".head_title(ctx)\n")
		} else {
			strings.write_string(&ssr, "\ttitle := \"Huginn\"\n")
		}
		strings.write_string(&ssr, "\tif _frag, _fok := server.header_get(req.headers, \"X-Huginn-Fragment\"); _fok && _frag == \"1\" {\n\t\t{\n\t\t\thtml := strings.builder_make()\n\t\t\tstrings.write_string(&html, \"<template data-huginn-head><title>\")\n\t\t\t_write_html_escaped(&html, title)\n\t\t\tstrings.write_string(&html, \"</title>\")\n")
		if ec.has_page_head {
			write_meta_ssr(&ssr)
		}
		strings.write_string(&ssr, "\t\t\tstrings.write_string(&html, \"</template>\")\n\t\t\tstrings.write_string(&html, strings.to_string(island_0))\n\t\t\tres.status = status\n\t\t\tserver.set_header(res, \"Content-Type\", \"text/html; charset=utf-8\")\n\t\t\tserver.set_header(res, \"X-Huginn-Fragment\", \"1\")\n\t\t\tserver.set_header(res, \"Vary\", \"X-Huginn-Fragment\")\n\t\t\tres.body = transmute([]u8)strings.to_string(html)\n\t\t\treturn\n\t\t}\n\t}\n")
		err_layouts := make([dynamic]Project_Comp, context.allocator)
		for l in comps {
			if l.is_layout && dir_is_ancestor(l.rel_dir, ec.rel_dir) do append(&err_layouts, l)
		}
		slice.sort_by(err_layouts[:], proc(a, b: Project_Comp) -> bool {
			return path_depth(a.rel_dir) > path_depth(b.rel_dir)
		})
		outer_idx := 0
		for l, li in err_layouts {
			idx := li + 1
			prev := li
			pn := fmt.tprintf("layout_props_%d", li)
			cn := fmt.tprintf("layout_ctx_%d", li)
			wn := fmt.tprintf("layout_w_%d", li)
			inner_n := fmt.tprintf("layout_inner_%d", li)
			island := fmt.tprintf("island_%d", idx)
			strings.write_string(&ssr, "\t")
			strings.write_string(&ssr, pn)
			if l.has_load {
				strings.write_string(&ssr, ", layout_err_")
				strings.write_string(&ssr, fmt.tprintf("%d", li))
				strings.write_string(&ssr, " := c_")
				strings.write_string(&ssr, l.stem)
				strings.write_string(&ssr, ".load(&hg.Load_Request{path = req.path, params = params, query = req.query, locals = req.locals})\n\tif len(layout_err_")
				strings.write_string(&ssr, fmt.tprintf("%d", li))
				strings.write_string(&ssr, ") > 0 do ")
				strings.write_string(&ssr, pn)
				strings.write_string(&ssr, " = c_")
				strings.write_string(&ssr, l.stem)
				strings.write_string(&ssr, ".Props{}\n\t")
			} else {
				strings.write_string(&ssr, " := c_")
				strings.write_string(&ssr, l.stem)
				strings.write_string(&ssr, ".Props{}\n\t")
			}
			strings.write_string(&ssr, cn)
			strings.write_string(&ssr, " := new(c_")
			strings.write_string(&ssr, l.stem)
			strings.write_string(&ssr, ".State, hg.allocator(scope))\n\tc_")
			strings.write_string(&ssr, l.stem)
			strings.write_string(&ssr, ".setup(")
			strings.write_string(&ssr, cn)
			strings.write_string(&ssr, ", ")
			strings.write_string(&ssr, pn)
			strings.write_string(&ssr, ")\n\t")
			strings.write_string(&ssr, wn)
			strings.write_string(&ssr, " := hg.writer_init()\n\t_ = hg.encode_typed(&")
			strings.write_string(&ssr, wn)
			strings.write_string(&ssr, ", &")
			strings.write_string(&ssr, pn)
			strings.write_string(&ssr, ")\n\t")
			strings.write_string(&ssr, inner_n)
			strings.write_string(&ssr, " := strings.builder_make()\n\tc_")
			strings.write_string(&ssr, l.stem)
			strings.write_string(&ssr, ".ssr_")
			strings.write_string(&ssr, l.name)
			strings.write_string(&ssr, "(&")
			strings.write_string(&ssr, inner_n)
			strings.write_string(&ssr, ", ")
			strings.write_string(&ssr, cn)
			strings.write_string(&ssr, ", strings.to_string(island_")
			strings.write_string(&ssr, fmt.tprintf("%d", prev))
			strings.write_string(&ssr, "))\n\t")
			strings.write_string(&ssr, island)
			strings.write_string(&ssr, " := strings.builder_make()\n\tserver.render_layout_island(&")
			strings.write_string(&ssr, island)
			strings.write_string(&ssr, ", ")
			write_odin_string(&ssr, l.name)
			strings.write_string(&ssr, ", hg.writer_bytes(&")
			strings.write_string(&ssr, wn)
			strings.write_string(&ssr, "), strings.to_string(")
			strings.write_string(&ssr, inner_n)
			strings.write_string(&ssr, "))\n")
			outer_idx = idx
		}
		delete(err_layouts)
		strings.write_string(&ssr, "\thtml := strings.builder_make()\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"<!doctype html><html><head><meta charset=\\\"utf-8\\\"><title>\")\n")
		strings.write_string(&ssr, "\t_write_html_escaped(&html, title)\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"</title>\")\n")
		if ec.has_page_head {
			write_meta_ssr(&ssr)
		}
		if has_runes {
			strings.write_string(&ssr, "\tstrings.write_string(&html, \"<link rel=\\\"stylesheet\\\" href=\\\"\")\n")
			strings.write_string(&ssr, "\tstrings.write_string(&html, server.asset_url(\"/runes.css\"))\n")
			strings.write_string(&ssr, "\tstrings.write_string(&html, \"\\\">\")\n")
		}
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"<style data-huginn-styles>\")\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, _all_styles())\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"</style>\")\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, HUGINN_ASSET_MAP_JS)\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"</head><body>\")\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, strings.to_string(island_")
		strings.write_string(&ssr, fmt.tprintf("%d", outer_idx))
		strings.write_string(&ssr, "))\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"<script src=\\\"\")\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, server.asset_url(\"/huginn.js\"))\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"\\\"></script><script>Huginn.load(\\\"\")\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, server.asset_url(\"/app.wasm\"))\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"\\\",{interactive:\")\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, HUGINN_INTERACTIVE_JS)\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"});</script>\")\n")
		strings.write_string(&ssr, "\tif HUGINN_DEV {\n\t\tstrings.write_string(&html, \"<script>(function(){function saveHmrState(){try{var d=document,fs=[],eds=[];var ns=d.querySelectorAll('input[name],textarea[name],select[name]');for(var i=0;i<ns.length;i++){var e=ns[i];var f=e.form?e.form.getAttribute('action')||'':'';fs.push({f:f,n:e.name,t:e.type||'',v:e.value||'',c:(e.type==='checkbox'||e.type==='radio')?!!e.checked:null});}var cs=d.querySelectorAll('[contenteditable=true]');for(var j=0;j<cs.length;j++)eds.push(cs[j].innerHTML);sessionStorage.setItem('__huginn_hmr_state',JSON.stringify({u:location.pathname+location.search,fs:fs,eds:eds}));}catch(e){}}function restoreHmrState(){try{var raw=sessionStorage.getItem('__huginn_hmr_state');if(!raw)return;sessionStorage.removeItem('__huginn_hmr_state');var st=JSON.parse(raw);if(!st||st.u!==location.pathname+location.search)return;var ns=document.querySelectorAll('input[name],textarea[name],select[name]');for(var i=0;i<st.fs.length&&i<ns.length;i++){var s=st.fs[i],e=ns[i];if(!s||!e||e.name!==s.n)continue;if(s.c!==null){e.checked=s.c;}else{e.value=s.v;}try{e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));}catch(x){}}var cs=document.querySelectorAll('[contenteditable=true]');for(var j=0;j<st.eds.length&&j<cs.length;j++){cs[j].innerHTML=st.eds[j];try{cs[j].dispatchEvent(new Event('input',{bubbles:true}));}catch(x){}}}catch(e){}}restoreHmrState();var v=null;function refreshCss(token){var links=document.querySelectorAll('link[rel=stylesheet][href]');for(var i=0;i<links.length;i++){var l=links[i];try{var u=new URL(l.getAttribute('href'),location.href);if(u.origin!==location.origin)continue;u.searchParams.set('__huginn_hmr',token);l.setAttribute('href',u.pathname+u.search)}catch(e){}}fetch('/__huginn_styles',{cache:'no-store'}).then(function(r){return r.ok?r.text():''}).then(function(css){var el=document.querySelector('style[data-huginn-styles]');if(!el){el=document.createElement('style');el.setAttribute('data-huginn-styles','');if(document.head)document.head.appendChild(el)}if(el)el.textContent=css}).catch(function(){})}function apply(t){var p=(t||'').split('|');var token=p[0];var mode=p[1]||'full';if(!token)return;if(v===null){v=token;return}if(token===v)return;if(mode==='assets'){v=token;refreshCss(token)}else{saveHmrState();location.reload()}}if(window.EventSource){var es=new EventSource('/__huginn_hmr');es.onmessage=function(e){apply(e.data)}}else{setInterval(function(){fetch('/__huginn_reload',{cache:'no-store'}).then(function(r){return r.text()}).then(apply).catch(function(){})},1000)}})();</script>\")\n\t}\n")
		strings.write_string(&ssr, "\tstrings.write_string(&html, \"</body></html>\")\n")
		strings.write_string(&ssr, "\tserver.respond_html_stream(req, res, strings.to_string(html), status, html_headers[:])\n}\n\n")
	}
	strings.write_string(&ssr, `@(private="file")
_match_route :: proc(pattern: string, path: string, out: []hg.Param) -> (n: int, ok: bool) {
	pi, si := 0, 0
	if pi < len(pattern) && pattern[pi] == '/' do pi += 1
	if si < len(path) && path[si] == '/' do si += 1
	for pi < len(pattern) || si < len(path) {
		pstart := pi
		for pi < len(pattern) && pattern[pi] != '/' do pi += 1
		pseg := pattern[pstart:pi]
		if pi < len(pattern) && pattern[pi] == '/' do pi += 1
		if len(pseg) == 0 do return 0, false
		if pseg[0] == '?' {
			if si >= len(path) {
				return n, true
			}
			sstart := si
			for si < len(path) && path[si] != '/' do si += 1
			if si < len(path) do return 0, false
			if n >= len(out) do return 0, false
			out[n] = hg.Param{name = pseg[1:], value = path[sstart:si]}
			n += 1
			return n, true
		}
		if pseg[0] == '*' {
			if n >= len(out) do return 0, false
			out[n] = hg.Param{name = pseg[1:], value = path[si:]}
			n += 1
			return n, true
		}
		sstart := si
		for si < len(path) && path[si] != '/' do si += 1
		sseg := path[sstart:si]
		if si < len(path) && path[si] == '/' do si += 1
		if pseg[0] == ':' {
			if len(sseg) == 0 || n >= len(out) do return 0, false
			out[n] = hg.Param{name = pseg[1:], value = sseg}
			n += 1
		} else if pseg != sseg {
			return 0, false
		}
	}
	return n, true
}

_app_route :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	app := cast(^App)user
	if req.path == "/huginn.js" {
		_ensure_static_etags()
		long := !HUGINN_DEV && server.asset_version_matches("/huginn.js", req.query)
		if JS_EMBED_GZIP && server.accepts_gzip(req.headers) {
			headers: []server.Header = js_gz_headers[:]
			if long do headers = js_gz_long_headers[:]
			if req.method == .GET || req.method == .HEAD {
				if _inm, _iok := server.header_get(req.headers, "If-None-Match"); _iok && _inm == _JS_GZ_ETAG {
					res.status = 304
					res.headers = headers
					res.body = nil
					return
				}
			}
			res.status = 200
			res.headers = headers
			res.body = _EMBED_JS_BYTES
			return
		}
		raw, ok := _get_js_raw()
		if !ok {
			server.respond_text(res, 500, "script unavailable")
			return
		}
		headers: []server.Header = js_raw_headers[:]
		if long do headers = js_raw_long_headers[:]
		if req.method == .GET || req.method == .HEAD {
			if _inm, _iok := server.header_get(req.headers, "If-None-Match"); _iok && _inm == _JS_RAW_ETAG {
				res.status = 304
				res.headers = headers
				res.body = nil
				return
			}
		}
		res.status = 200
		res.headers = headers
		res.body = raw
		return
	}
	if req.path == "/app.wasm" {
		_ensure_static_etags()
		use_gz := !HUGINN_DEV && server.accepts_gzip(req.headers)
		long := !HUGINN_DEV && server.asset_version_matches("/app.wasm", req.query)
		etag := _wasm_etag
		headers: []server.Header = wasm_headers[:]
		if use_gz {
			etag = _wasm_gz_etag
			headers = wasm_gz_headers[:]
		}
		if req.method == .GET || req.method == .HEAD {
			if _inm, _iok := server.header_get(req.headers, "If-None-Match"); _iok && _inm == etag {
				res.status = 304
				res.headers = headers
				server.set_header(res, "ETag", etag)
				if long do server.set_header(res, "Cache-Control", "public, max-age=31536000, immutable")
				res.body = nil
				return
			}
		}
		if use_gz {
			res.status = 200
			res.headers = headers
			server.set_header(res, "ETag", etag)
			if long do server.set_header(res, "Cache-Control", "public, max-age=31536000, immutable")
			res.body = _EMBED_WASM_GZ
			return
		}
		raw, ok := server.gunzip_bytes(_EMBED_WASM_GZ)
		if !ok {
			server.respond_text(res, 500, "wasm unavailable")
			return
		}
		res.status = 200
		res.headers = wasm_headers[:]
		server.set_header(res, "ETag", _wasm_etag)
		if long do server.set_header(res, "Cache-Control", "public, max-age=31536000, immutable")
		res.body = raw
		return
	}
	if req.path == "/runes.css" {
		if len(_EMBED_RUNES_CSS_BYTES) == 0 {
			server.respond_text(res, 404, "not found")
			return
		}
		long := !HUGINN_DEV && server.asset_version_matches("/runes.css", req.query)
		if RUNES_EMBED_GZIP && server.accepts_gzip(req.headers) {
			headers: []server.Header = runes_css_gz_headers[:]
			if long do headers = runes_css_gz_long_headers[:]
			if req.method == .GET || req.method == .HEAD {
				if _inm, _iok := server.header_get(req.headers, "If-None-Match"); _iok && _inm == _RUNES_CSS_GZ_ETAG {
					res.status = 304
					res.headers = headers
					res.body = nil
					return
				}
			}
			res.status = 200
			res.headers = headers
			res.body = _EMBED_RUNES_CSS_BYTES
			return
		}
		raw, ok := _get_runes_css_raw()
		if !ok {
			server.respond_text(res, 500, "stylesheet unavailable")
			return
		}
		headers: []server.Header = runes_css_raw_headers[:]
		if long do headers = runes_css_raw_long_headers[:]
		if req.method == .GET || req.method == .HEAD {
			if _inm, _iok := server.header_get(req.headers, "If-None-Match"); _iok && _inm == _runes_css_etag {
				res.status = 304
				res.headers = headers
				res.body = nil
				return
			}
		}
		res.status = 200
		res.headers = headers
		res.body = raw
		return
	}
	if HUGINN_DEV && req.path == "/__huginn_hmr" {
		server.set_header(res, "Content-Type", "text/event-stream")
		server.set_header(res, "Cache-Control", "no-cache, no-store")
		server.set_header(res, "X-Accel-Buffering", "no")
		res.stream = true
		res.body = transmute([]u8)string(DEV_HMR_EVENT)
		return
	}
	if HUGINN_DEV && req.path == "/__huginn_reload" {
		server.respond_text(res, 200, DEV_RELOAD_TOKEN)
		return
	}
	if HUGINN_DEV && req.path == "/__huginn_styles" {
		server.respond_text(res, 200, _all_styles(), "text/css; charset=utf-8")
		return
	}
`)
	if len(assets) > 0 {
		strings.write_string(&ssr, "\t_asset_path := hg.url_decode(req.path, context.allocator)\n")
	}
	for a, i in assets {
		strings.write_string(&ssr, "\tif _asset_path == ")
		write_odin_string(&ssr, a.url)
		strings.write_string(&ssr, " {\n\t\t_long := !HUGINN_DEV && server.asset_version_matches(_asset_path, req.query)\n\t\tif _long {\n\t\t\tres.headers = _asset_long_headers_")
		strings.write_string(&ssr, fmt.tprintf("%d", i))
		strings.write_string(&ssr, "[:]\n\t\t} else {\n\t\t\tres.headers = _asset_headers_")
		strings.write_string(&ssr, fmt.tprintf("%d", i))
		strings.write_string(&ssr, "[:]\n\t\t}\n\t\tif (req.method == .GET || req.method == .HEAD) {\n\t\t\tif _inm, _iok := server.header_get(req.headers, \"If-None-Match\"); _iok && _inm == _asset_etag_")
		strings.write_string(&ssr, fmt.tprintf("%d", i))
		strings.write_string(&ssr, " {\n\t\t\t\tres.status = 304\n\t\t\t\tres.body = nil\n\t\t\t\treturn\n\t\t\t}\n\t\t}\n")
		strings.write_string(&ssr, "\t\tres.status = 200\n")
		if a.compressible {
			strings.write_string(&ssr, "\t\tif server.accepts_gzip(req.headers) {\n\t\t\tserver.set_header(res, \"Content-Encoding\", \"gzip\")\n\t\t\tres.body = _asset_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, "\n\t\t} else {\n\t\t\traw, _ok := server.gunzip_bytes(_asset_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, ")\n\t\t\tif !_ok {\n\t\t\t\tserver.respond_text(res, 500, \"asset unavailable\")\n\t\t\t\treturn\n\t\t\t}\n\t\t\tres.body = raw\n\t\t}\n")
		} else {
			strings.write_string(&ssr, "\t\tres.body = _asset_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, "\n")
		}
		strings.write_string(&ssr, "\t\treturn\n\t}\n")
	}
	strings.write_string(&ssr, `	if server.action_table_dispatch(&app.table, req, res) do return
	hg.get_env().net = &app.net
`)
	// Static API endpoints, then dynamic, then catch-all; same for pages.
	for ep in endpoints {
		if strings.index(ep.route_path, ":") >= 0 || strings.index(ep.route_path, "*") >= 0 || strings.index(ep.route_path, "?") >= 0 do continue
		strings.write_string(&ssr, "\tif req.path == ")
		write_odin_string(&ssr, ep.route_path)
		strings.write_string(&ssr, " {\n\t\t")
		strings.write_string(&ssr, ep.pkg)
		strings.write_string(&ssr, ".handle(req, res, nil)\n\t\treturn\n\t}\n")
	}
	for ep in endpoints {
		if strings.index(ep.route_path, "*") >= 0 || strings.index(ep.route_path, "?") >= 0 || strings.index(ep.route_path, ":") < 0 do continue
		strings.write_string(&ssr, "\t{\n\t\t_params: [8]hg.Param\n\t\tif _n, _ok := _match_route(")
		write_odin_string(&ssr, ep.route_path)
		strings.write_string(&ssr, ", req.path, _params[:]); _ok {\n\t\t\t")
		strings.write_string(&ssr, ep.pkg)
		strings.write_string(&ssr, ".handle(req, res, _params[:_n])\n\t\t\treturn\n\t\t}\n\t}\n")
	}
	opt_eps := make([dynamic]Project_Endpoint, context.allocator)
	for ep in endpoints {
		if strings.index(ep.route_path, "?") >= 0 do append(&opt_eps, ep)
	}
	slice.sort_by(opt_eps[:], proc(a, b: Project_Endpoint) -> bool {
		return optional_prefix_len(a.route_path) > optional_prefix_len(b.route_path)
	})
	for ep in opt_eps {
		strings.write_string(&ssr, "\t{\n\t\t_params: [8]hg.Param\n\t\tif _n, _ok := _match_route(")
		write_odin_string(&ssr, ep.route_path)
		strings.write_string(&ssr, ", req.path, _params[:]); _ok {\n\t\t\t")
		strings.write_string(&ssr, ep.pkg)
		strings.write_string(&ssr, ".handle(req, res, _params[:_n])\n\t\t\treturn\n\t\t}\n\t}\n")
	}
	delete(opt_eps)
	catch_eps := make([dynamic]Project_Endpoint, context.allocator)
	for ep in endpoints {
		if strings.index(ep.route_path, "*") >= 0 do append(&catch_eps, ep)
	}
	slice.sort_by(catch_eps[:], proc(a, b: Project_Endpoint) -> bool {
		return catchall_prefix_len(a.route_path) > catchall_prefix_len(b.route_path)
	})
	for ep in catch_eps {
		strings.write_string(&ssr, "\t{\n\t\t_params: [8]hg.Param\n\t\tif _n, _ok := _match_route(")
		write_odin_string(&ssr, ep.route_path)
		strings.write_string(&ssr, ", req.path, _params[:]); _ok {\n\t\t\t")
		strings.write_string(&ssr, ep.pkg)
		strings.write_string(&ssr, ".handle(req, res, _params[:_n])\n\t\t\treturn\n\t\t}\n\t}\n")
	}
	delete(catch_eps)
	for c in comps {
		if !c.is_route do continue
		if strings.index(c.route_path, ":") >= 0 || strings.index(c.route_path, "*") >= 0 || strings.index(c.route_path, "?") >= 0 do continue
		strings.write_string(&ssr, "\tif req.path == ")
		write_odin_string(&ssr, c.route_path)
		strings.write_string(&ssr, " {\n\t\trender_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, "(req, res, nil)\n\t\treturn\n\t}\n")
	}
	for c in comps {
		if !c.is_route do continue
		if strings.index(c.route_path, "*") >= 0 || strings.index(c.route_path, "?") >= 0 || strings.index(c.route_path, ":") < 0 do continue
		strings.write_string(&ssr, "\t{\n\t\t_params: [8]hg.Param\n\t\tif _n, _ok := _match_route(")
		write_odin_string(&ssr, c.route_path)
		strings.write_string(&ssr, ", req.path, _params[:]); _ok {\n\t\t\trender_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, "(req, res, _params[:_n])\n\t\t\treturn\n\t\t}\n\t}\n")
	}
	opt_routes := make([dynamic]Project_Comp, context.allocator)
	for c in comps {
		if c.is_route && strings.index(c.route_path, "?") >= 0 do append(&opt_routes, c)
	}
	slice.sort_by(opt_routes[:], proc(a, b: Project_Comp) -> bool {
		return optional_prefix_len(a.route_path) > optional_prefix_len(b.route_path)
	})
	for c in opt_routes {
		strings.write_string(&ssr, "\t{\n\t\t_params: [8]hg.Param\n\t\tif _n, _ok := _match_route(")
		write_odin_string(&ssr, c.route_path)
		strings.write_string(&ssr, ", req.path, _params[:]); _ok {\n\t\t\trender_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, "(req, res, _params[:_n])\n\t\t\treturn\n\t\t}\n\t}\n")
	}
	delete(opt_routes)
	catch_routes := make([dynamic]Project_Comp, context.allocator)
	for c in comps {
		if c.is_route && strings.index(c.route_path, "*") >= 0 do append(&catch_routes, c)
	}
	slice.sort_by(catch_routes[:], proc(a, b: Project_Comp) -> bool {
		return catchall_prefix_len(a.route_path) > catchall_prefix_len(b.route_path)
	})
	for c in catch_routes {
		strings.write_string(&ssr, "\t{\n\t\t_params: [8]hg.Param\n\t\tif _n, _ok := _match_route(")
		write_odin_string(&ssr, c.route_path)
		strings.write_string(&ssr, ", req.path, _params[:]); _ok {\n\t\t\trender_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, "(req, res, _params[:_n])\n\t\t\treturn\n\t\t}\n\t}\n")
	}
	delete(catch_routes)
	if has_root_error {
		strings.write_string(&ssr, "\t_render_error_")
		strings.write_string(&ssr, root_error.stem)
		strings.write_string(&ssr, "(req, res, nil, 404, \"not found\")\n}\n")
	} else {
		strings.write_string(&ssr, "\tres.status = 404\n\tres.body = transmute([]u8)string(\"not found\")\n}\n")
	}
	strings.write_string(&ssr, "\n@(private=\"file\")\n_register_static_assets :: proc() {\n\t_ensure_static_etags()\n\t_, _ = _get_js_raw()\n\t_, _ = _get_runes_css_raw()\n\tserver.asset_register(\"/huginn.js\", _JS_VERSION)\n\tserver.asset_register(\"/app.wasm\", _wasm_v)\n\tserver.asset_register(\"/runes.css\", _RUNES_CSS_VERSION)\n")
	for a, i in assets {
		strings.write_string(&ssr, "\tserver.asset_register(")
		write_odin_string(&ssr, a.url)
		strings.write_string(&ssr, ", _asset_version_")
		strings.write_string(&ssr, fmt.tprintf("%d", i))
		strings.write_string(&ssr, ")\n")
	}
	strings.write_string(&ssr, "}\n")
	strings.write_string(&ssr, `app_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	if _mw_before(req, res) {
		_mw_after(req, res)
		return
	}
	_route_span := telemetry.begin_child_named("route.dispatch")
	_app_route(user, req, res)
	telemetry.span_end(_route_span)
	_mw_after(req, res)
}

parse_port :: proc(s: string) -> int {
	v := 0
	if len(s) == 0 do return 0
	for i in 0..<len(s) {
		c := s[i]
		if c < '0' || c > '9' do return 0
		v = v * 10 + int(c - '0')
	}
	return v
}

main :: proc() {
	if len(os.args) > 1 && server.cli_run(os.args) do return
	_extensions_register()
	port := 8085
	if env_port := strings.trim_space(os.get_env("HUGINN_PORT", context.allocator)); len(env_port) > 0 {
		if p := parse_port(env_port); p > 0 do port = p
	}
	if len(os.args) > 1 do port = parse_port(os.args[1])
	host := net.IP4_Loopback
	host_text := "127.0.0.1"
	if env_host := strings.trim_space(os.get_env("HUGINN_HOST", context.allocator)); len(env_host) > 0 {
		if parsed, ok := net.parse_ip4_address(env_host); ok {
			host = parsed
			host_text = env_host
		}
	}
	// SSR resources use the nbio capability; progressive route producers wait
	// for pending fetches before rendering the route island.
	app := App{net = driver_native.nbio_net_capability()}
	server.action_table_init(&app.table)
	defer server.action_table_destroy(&app.table)
	server.action_table_set_fallback(&app.table, nil, _app_action_fallback)
	_register_static_assets()
	adapter: server_native.Native_Adapter
	server_native.native_adapter_init(&adapter, net.Endpoint{address = host, port = port}, app_handler, rawptr(&app), context.allocator, compress = !HUGINN_DEV)
	defer server_native.native_adapter_destroy(&adapter)
	fmt.printfln("Huginn app: http://%s:%d/", host_text, port)
	_ = server_native.native_adapter_run(&adapter)
}
`)
	ssr_path := join_path(app_dir, "app_ssr.gen.odin")
	if err := os.write_entire_file(ssr_path, strings.to_string(ssr)); err != nil {
		fmt.eprintfln("huginc: cannot write %s: %v", ssr_path, err)
		os.exit(1)
	}
	fmt.println("generated", ssr_path)
	strings.builder_destroy(&ssr)

	// ---------------- Wasm main (js) ----------------
	wasm := strings.builder_make()
	strings.write_string(&wasm, "#+build js\npackage main\n\n")
	strings.write_string(&wasm, "import \"base:runtime\"\nimport hg ")
	write_odin_string(&wasm, prefix_import(core_import))
	strings.write_string(&wasm, "\nimport dom ")
	write_odin_string(&wasm, prefix_import(dom_import))
	strings.write_string(&wasm, "\nimport driver_js ")
	write_odin_string(&wasm, prefix_import(djs))
	strings.write_string(&wasm, "\n")
	for c in comps {
		if !c.interactive do continue
		strings.write_string(&wasm, "import c_")
		strings.write_string(&wasm, c.stem)
		strings.write_string(&wasm, " ")
		write_odin_string(&wasm, strings.concatenate([]string{"../", c.stem}))
		strings.write_string(&wasm, "\n")
	}
	for c in comps {
		if !c.interactive || !c.has_on_destroy do continue
		strings.write_string(&wasm, "\n@(private=\"file\")\n_destroy_c_")
		strings.write_string(&wasm, c.stem)
		strings.write_string(&wasm, " :: proc(p: rawptr) {\n\tc_")
		strings.write_string(&wasm, c.stem)
		strings.write_string(&wasm, ".on_destroy(cast(^c_")
		strings.write_string(&wasm, c.stem)
		strings.write_string(&wasm, ".State)p)\n}\n")
	}
	strings.write_string(&wasm, `
g_env:          hg.Runtime_Env
g_layout_scope: ^hg.Scope
g_route_scope:  ^hg.Scope
g_net:          hg.Net_Capability
g_ready:        bool
Lifecycle_Entry :: struct {
	ctx: rawptr,
	fn:  proc(rawptr),
}
g_route_lifecycle:  [dynamic]Lifecycle_Entry
g_layout_lifecycle: [dynamic]Lifecycle_Entry

runtime_init :: proc() {
	if g_ready do return
	hg.env_init(&g_env, context.allocator)
	g_net = driver_js.net_capability()
	g_env.net = &g_net
	dom.set_event_context(rawptr(&g_env))
	g_ready = true
}

reset_all_scopes :: proc() {
	for i := len(g_route_lifecycle) - 1; i >= 0; i -= 1 do g_route_lifecycle[i].fn(g_route_lifecycle[i].ctx)
	clear(&g_route_lifecycle)
	for i := len(g_layout_lifecycle) - 1; i >= 0; i -= 1 do g_layout_lifecycle[i].fn(g_layout_lifecycle[i].ctx)
	clear(&g_layout_lifecycle)
	if g_layout_scope != nil do hg.destroy_scope(g_layout_scope)
	if g_route_scope != nil do hg.destroy_scope(g_route_scope)
	g_layout_scope = hg.create_scope(nil, context.allocator)
	g_route_scope = hg.create_scope(nil, context.allocator)
	g_env.current_scope = g_route_scope
}

reset_route_scope :: proc() {
	for i := len(g_route_lifecycle) - 1; i >= 0; i -= 1 do g_route_lifecycle[i].fn(g_route_lifecycle[i].ctx)
	clear(&g_route_lifecycle)
	if g_route_scope != nil do hg.destroy_scope(g_route_scope)
	g_route_scope = hg.create_scope(nil, context.allocator)
	g_env.current_scope = g_route_scope
}

ensure_runtime :: proc() {
	if !g_ready do runtime_init()
	if g_layout_scope == nil || g_route_scope == nil do reset_all_scopes()
}

@(export)
huginn_reset_page :: proc() {
	context = runtime.default_context()
	context.user_ptr = rawptr(&g_env)
	ensure_runtime()
	reset_all_scopes()
}

@(export)
huginn_reset_route :: proc() {
	context = runtime.default_context()
	context.user_ptr = rawptr(&g_env)
	ensure_runtime()
	reset_route_scope()
}

@(export)
huginn_alloc :: proc(size: u32) -> u32 {
	context = runtime.default_context()
	if size == 0 do return 0
	buf := make([]u8, int(size), context.allocator)
	return u32(uintptr(raw_data(buf)))
}

@(export)
huginn_free :: proc(ptr: u32, size: u32) {
	context = runtime.default_context()
	if ptr == 0 || size == 0 do return
	free(rawptr(uintptr(ptr)), context.allocator)
}

@(export)
huginn_hydrate :: proc(root: u32, name_ptr: u32, name_len: u32, props_ptr: u32, props_len: u32, layout_flag: u32) -> u32 {
	context = runtime.default_context()
	context.user_ptr = rawptr(&g_env)
	ensure_runtime()
	if layout_flag != 0 {
		g_env.current_scope = g_layout_scope
	} else {
		g_env.current_scope = g_route_scope
	}
	name := ""
	if name_ptr != 0 && name_len > 0 {
		name = string(([^]u8)(uintptr(name_ptr))[:int(name_len)])
	}
	props_bytes: []u8 = nil
	if props_ptr != 0 && props_len > 0 {
		props_bytes = ([^]u8)(uintptr(props_ptr))[:int(props_len)]
	}
	switch name {
`)
	for c in comps {
		if !c.interactive do continue
		strings.write_string(&wasm, "\tcase ")
		write_odin_string(&wasm, c.name)
		strings.write_string(&wasm, ":\n\t\tprops := c_")
		strings.write_string(&wasm, c.stem)
		strings.write_string(&wasm, ".Props{}\n\t\tif len(props_bytes) > 0 {\n\t\t\tr := hg.reader_init(props_bytes)\n\t\t\talloc := hg.allocator(g_env.current_scope)\n")
		if fields, fok := parse_props_fields(c.file); fok {
			for f, fi in fields {
				label := fmt.tprintf("props.%s", f.name)
				switch f.kind {
				case "string":
					strings.write_string(&wasm, "\t\t\t{ _v, _ok := hg.read_string_alloc(&r, alloc); _ = _ok; ")
					strings.write_string(&wasm, label)
					strings.write_string(&wasm, " = _v }\n")
				case "bool":
					strings.write_string(&wasm, "\t\t\t{ _v, _ok := hg.read_bool(&r); _ = _ok; ")
					strings.write_string(&wasm, label)
					strings.write_string(&wasm, " = _v }\n")
				case "int", "i64":
					strings.write_string(&wasm, "\t\t\t{ _v, _ok := hg.read_i64(&r); _ = _ok; ")
					strings.write_string(&wasm, label)
					strings.write_string(&wasm, " = ")
					if f.kind == "int" {
						strings.write_string(&wasm, "int(_v)")
					} else {
						strings.write_string(&wasm, "_v")
					}
					strings.write_string(&wasm, " }\n")
				case "i32", "i16", "i8", "u64", "u32", "u16", "u8":
					strings.write_string(&wasm, "\t\t\t{ _v, _ok := hg.read_u64(&r); _ = _ok; ")
					strings.write_string(&wasm, label)
					strings.write_string(&wasm, " = ")
					strings.write_string(&wasm, f.kind)
					strings.write_string(&wasm, "(_v) }\n")
				case "f32", "f64":
					strings.write_string(&wasm, "\t\t\t{ _v, _ok := hg.read_u64(&r); _ = _ok; ")
					strings.write_string(&wasm, label)
					strings.write_string(&wasm, " = transmute(")
					strings.write_string(&wasm, f.kind)
					strings.write_string(&wasm, ")(u32(_v)) }\n")
				}
				_ = fi
			}
		} else {
			strings.write_string(&wasm, "\t\t\t_ = hg.decode_typed(&r, &props, alloc)\n")
		}
		strings.write_string(&wasm, "\t\t}\n\t\tctx := new(c_")
		strings.write_string(&wasm, c.stem)
		strings.write_string(&wasm, ".State, hg.allocator(g_env.current_scope))\n\t\tc_")
		strings.write_string(&wasm, c.stem)
		strings.write_string(&wasm, ".setup(ctx, props)\n\t\tc_")
		strings.write_string(&wasm, c.stem)
		strings.write_string(&wasm, ".hydrate_")
		strings.write_string(&wasm, c.name)
		strings.write_string(&wasm, "(dom.DOM_Node(root), ctx)\n")
		if c.has_on_mount {
			strings.write_string(&wasm, "\t\tc_")
			strings.write_string(&wasm, c.stem)
			strings.write_string(&wasm, ".on_mount(ctx)\n")
		}
		if c.has_on_destroy {
			strings.write_string(&wasm, "\t\t_entry := Lifecycle_Entry{ctx = rawptr(ctx), fn = _destroy_c_")
			strings.write_string(&wasm, c.stem)
			strings.write_string(&wasm, "}\n\t\tif layout_flag != 0 {\n\t\t\tappend(&g_layout_lifecycle, _entry)\n\t\t} else {\n\t\t\tappend(&g_route_lifecycle, _entry)\n\t\t}\n")
		}
		strings.write_string(&wasm, "\t\treturn 1\n")
	}
	strings.write_string(&wasm, `}
	return 0
}

main :: proc() {}
`)
	wasm_path := join_path(app_dir, "app_wasm.gen.odin")
	if err := os.write_entire_file(wasm_path, strings.to_string(wasm)); err != nil {
		fmt.eprintfln("huginc: cannot write %s: %v", wasm_path, err)
		os.exit(1)
	}
	fmt.println("generated", wasm_path)
	strings.builder_destroy(&wasm)
}

write_odin_string :: proc(sb: ^strings.Builder, s: string) {
	strings.write_byte(sb, '"')
	for i in 0..<len(s) {
		c := s[i]
		switch c {
		case '\\': strings.write_string(sb, "\\\\")
		case '"':  strings.write_string(sb, "\\\"")
		case '\n': strings.write_string(sb, "\\n")
		case '\r': strings.write_string(sb, "\\r")
		case '\t': strings.write_string(sb, "\\t")
		case:     strings.write_byte(sb, c)
		}
	}
	strings.write_byte(sb, '"')
}


Dep_Spec :: struct {
	name:     string,
	source:   string,
	tag:      string,
	rev:      string,
	version:  string,
	checksum: string,
}

Dep_Override :: struct {
	name: string,
	path: string,
}

Extension_Spec :: struct {
	name:    string,
	path:    string,
	pkg:     string,
}

Project_Config :: struct {
	dir:        string,
	name:       string,
	src:        string,
	gen:        string,
	bin:        string,
	collection:     string,
	app_collection: string,
	app_path:       string,
	runes_bin:      string,
	runes_content:  string,
	runes_theme:    string,
	runes_safelist: string,
	component_paths: string,
	collections:    string,
	sdk:            string,
	port:           int,
	deps:           [16]Dep_Spec,
	dep_count:      int,
	overrides:      [16]Dep_Override,
	override_count: int,
	extensions:     [16]Extension_Spec,
	extension_count: int,
}

absolute_path :: proc(p: string) -> string {
	if filepath.is_abs(p) do return p
	abs, err := filepath.abs(p)
	if err != nil do return p
	return abs
}

path_under :: proc(dir, p: string) -> string {
	if filepath.is_abs(p) do return p
	return absolute_path(join_path(dir, p))
}

parse_unsigned_int :: proc(s: string) -> int {
	v := 0
	if len(s) == 0 do return 0
	for i in 0..<len(s) {
		c := s[i]
		if c < '0' || c > '9' do return 0
		v = v * 10 + int(c - '0')
	}
	return v
}

valid_collection_name :: proc(name: string) -> bool {
	if len(name) == 0 do return false
	for i in 0..<len(name) {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
		if !ok do return false
	}
	return true
}

config_unquote :: proc(raw: string) -> string {
	v := strings.trim_space(raw)
	if len(v) == 0 do return v
	if v[0] == '"' || v[0] == '\'' {
		quote := v[0]
		for i in 1..<len(v) {
			if v[i] == quote do return v[1:i]
		}
		return v[1:]
	}
	for i in 0..<len(v) {
		if v[i] == '#' do return strings.trim_space(v[:i])
	}
	return v
}


// Tree shaking: keep only components reachable from routes, layouts and error
// pages. Unreferenced components (unused library widgets, demo leftovers) get no
// generated code and no CSS at all.
component_tag_used :: proc(text, name: string, allocator := context.allocator) -> bool {
	if len(name) == 0 do return false
	needle := strings.concatenate([]string{"<", name}, allocator)
	defer delete(needle, allocator)
	pos := 0
	for pos < len(text) {
		idx := strings.index(text[pos:], needle)
		if idx < 0 do return false
		after := pos + idx + len(needle)
		if after >= len(text) do return true
		next := text[after]
		if next == '>' || next == '/' || next == ' ' || next == '\n' || next == '\r' || next == '\t' do return true
		pos = after
	}
	return false
}

prune_unreachable_components :: proc(comps: ^[dynamic]Project_Comp) {
	if len(comps) <= 1 do return
	reachable := make(map[string]bool)
	defer delete(reachable)
	for c in comps {
		if c.is_route || c.is_layout || c.is_error do reachable[c.stem] = true
	}
	changed := true
	for changed {
		changed = false
		for c in comps {
			if !reachable[c.stem] do continue
			data, err := os.read_entire_file(c.file, context.allocator)
			if err != nil do continue
			text := string(data)
			for other in comps {
				if reachable[other.stem] do continue
				if component_tag_used(text, other.name) {
					reachable[other.stem] = true
					changed = true
				}
			}
			delete(data)
		}
	}
	kept := make([dynamic]Project_Comp, 0, len(comps))
	for c in comps {
		if reachable[c.stem] do append(&kept, c)
	}
	dropped := len(comps) - len(kept)
	if dropped > 0 {
		fmt.printfln("huginc: tree-shook %d unreachable component(s)", dropped)
	}
	comps^ = kept
}

dep_add :: proc(cfg: ^Project_Config, dep: Dep_Spec) {
	if cfg.dep_count >= len(cfg.deps) do return
	cfg.deps[cfg.dep_count] = dep
	cfg.dep_count += 1
}

extension_collection_name :: proc(name: string) -> string {
	return strings.concatenate([]string{"ext_", name}, context.allocator)
}

extension_import_alias :: proc(name: string) -> string {
	return extension_collection_name(name)
}

extension_add :: proc(cfg: ^Project_Config, spec: Extension_Spec) {
	if cfg.extension_count >= len(cfg.extensions) do return
	cfg.extensions[cfg.extension_count] = spec
	cfg.extension_count += 1
}

parse_extension_inline_table :: proc(raw: string) -> (spec: Extension_Spec, ok: bool) {
	inner := strings.trim_space(raw)
	if len(inner) < 2 || inner[0] != '{' || inner[len(inner) - 1] != '}' do return spec, false
	inner = strings.trim_space(inner[1:len(inner) - 1])
	parts := strings.split(inner, ",", context.allocator)
	defer delete(parts)
	for part in parts {
		entry := strings.trim_space(part)
		if len(entry) == 0 do continue
		eq := strings.index_byte(entry, '=')
		if eq <= 0 do continue
		k := strings.trim_space(entry[:eq])
		v := config_unquote(entry[eq + 1:])
		switch k {
		case "path": spec.path = strings.clone(v, context.allocator)
		case "package": spec.pkg = strings.clone(v, context.allocator)
		}
	}
	if len(spec.pkg) == 0 do spec.pkg = "ext"
	return spec, len(spec.path) > 0
}

extension_name_valid :: proc(name: string) -> bool {
	if len(name) == 0 do return false
	for i in 0..<len(name) {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
		if !ok do return false
	}
	return true
}

parse_dep_inline_table :: proc(raw: string) -> (dep: Dep_Spec, ok: bool) {
	inner := strings.trim_space(raw)
	if len(inner) < 2 || inner[0] != '{' || inner[len(inner) - 1] != '}' do return dep, false
	inner = strings.trim_space(inner[1:len(inner) - 1])
	parts := strings.split(inner, ",", context.allocator)
	defer delete(parts)
	for part in parts {
		entry := strings.trim_space(part)
		if len(entry) == 0 do continue
		eq := strings.index_byte(entry, '=')
		if eq <= 0 do continue
		k := strings.trim_space(entry[:eq])
		v := config_unquote(entry[eq + 1:])
		switch k {
		case "source": dep.source = strings.clone(v, context.allocator)
		case "tag": dep.tag = strings.clone(v, context.allocator)
		case "rev": dep.rev = strings.clone(v, context.allocator)
		case "version": dep.version = strings.clone(v, context.allocator)
		case "checksum": dep.checksum = strings.clone(v, context.allocator)
		}
	}
	return dep, len(dep.source) > 0 || len(dep.rev) > 0 || len(dep.tag) > 0 || len(dep.version) > 0
}

override_find :: proc(cfg: ^Project_Config, name: string) -> string {
	for i in 0..<cfg.override_count {
		if cfg.overrides[i].name == name do return cfg.overrides[i].path
	}
	return ""
}

override_set :: proc(cfg: ^Project_Config, name, path: string) {
	for i in 0..<cfg.override_count {
		if cfg.overrides[i].name == name {
			cfg.overrides[i].path = path
			return
		}
	}
	if cfg.override_count >= len(cfg.overrides) do return
	cfg.overrides[cfg.override_count] = Dep_Override{name = name, path = path}
	cfg.override_count += 1
}

load_local_overrides :: proc(cfg: ^Project_Config) {
	if cfg == nil do return
	path := join_path(cfg.dir, "huginn.local.toml")
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil do return
	defer delete(data)
	lines, _ := strings.split_lines(string(data))
	defer delete(lines)
	section := ""
	for line in lines {
		s := strings.trim_space(line)
		if len(s) == 0 || s[0] == '#' do continue
		if s[0] == '[' {
			close := strings.index_byte(s, ']')
			if close > 0 do section = strings.trim_space(s[1:close])
			continue
		}
		if section != "overrides" do continue
		eq := strings.index_byte(s, '=')
		if eq <= 0 do continue
		name := strings.trim_space(s[:eq])
		val := config_unquote(s[eq + 1:])
		if len(name) > 0 && len(val) > 0 do override_set(cfg, strings.clone(name, context.allocator), strings.clone(val, context.allocator))
	}
}

load_project_config :: proc(project_dir: string) -> (cfg: Project_Config, ok: bool) {
	cfg = Project_Config{
		dir        = absolute_path(project_dir),
		name       = base_name(absolute_path(project_dir)),
		src        = "src",
		gen        = "gen",
		bin        = "build/app",
		collection     = "huginn",
		app_collection = "",
		app_path       = ".",
		runes_bin       = "",
		runes_content   = "",
		runes_theme     = "",
		runes_safelist  = "",
		component_paths = "",
		collections     = "",
		port           = 8085,
	}
	if len(cfg.name) == 0 || cfg.name == "." || cfg.name == ".." do cfg.name = "huginn-app"
	path := join_path(project_dir, "huginn.toml")
	data, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil {
		fmt.eprintfln("huginc: cannot read %s: %v", path, rerr)
		return cfg, false
	}
	defer delete(data)
	lines, _ := strings.split_lines(string(data))
	defer delete(lines)
	section := ""
	for line in lines {
		s := strings.trim_space(line)
		if len(s) == 0 || s[0] == '#' do continue
		if s[0] == '[' {
			close := strings.index_byte(s, ']')
			if close > 0 do section = strings.trim_space(s[1:close])
			continue
		}
		eq := strings.index_byte(s, '=')
		if eq < 0 do continue
		key := strings.trim_space(s[:eq])
		raw_val := strings.trim_space(s[eq + 1:])
		if section == "deps" {
			if dep, dok := parse_dep_inline_table(raw_val); dok {
				dep.name = strings.clone(key, context.allocator)
				dep_add(&cfg, dep)
			}
			continue
		}
		if section == "extensions" {
			if !extension_name_valid(key) {
				fmt.eprintfln("huginc: %s: invalid extension name %q", path, key)
				return cfg, false
			}
			if spec, sok := parse_extension_inline_table(raw_val); sok {
				spec.name = strings.clone(key, context.allocator)
				extension_add(&cfg, spec)
			} else {
				fmt.eprintfln("huginc: %s: extension %q requires { path = \"...\", package = \"...\" }", path, key)
				return cfg, false
			}
			continue
		}
		val := config_unquote(raw_val)
		switch key {
		case "name":
			if len(val) > 0 do cfg.name = strings.clone(val, context.allocator)
		case "src":
			cfg.src = strings.clone(val, context.allocator)
		case "gen":
			cfg.gen = strings.clone(val, context.allocator)
		case "bin":
			if section == "runes" {
				cfg.runes_bin = strings.clone(val, context.allocator)
			} else {
				cfg.bin = strings.clone(val, context.allocator)
			}
		case "port":
			port := parse_unsigned_int(val)
			if port <= 0 || port > 65535 {
				fmt.eprintfln("huginc: %s: invalid port %q", path, val)
				return cfg, false
			}
			cfg.port = port
		case "collection":
			cfg.collection = strings.clone(val, context.allocator)
		case "app_collection":
			cfg.app_collection = strings.clone(val, context.allocator)
		case "app_path":
			cfg.app_path = strings.clone(val, context.allocator)
		case "runes_bin":
			cfg.runes_bin = strings.clone(val, context.allocator)
		case "content":
			if section == "runes" {
				cfg.runes_content = strings.clone(val, context.allocator)
			}
		case "runes_content":
			cfg.runes_content = strings.clone(val, context.allocator)
		case "theme":
			if section == "runes" {
				cfg.runes_theme = strings.clone(val, context.allocator)
			}
		case "safelist":
			if section == "runes" {
				cfg.runes_safelist = strings.clone(val, context.allocator)
			}
		case "component_paths":
			cfg.component_paths = strings.clone(val, context.allocator)
		case "collections":
			cfg.collections = strings.clone(val, context.allocator)
		case "sdk":
			cfg.sdk = strings.clone(val, context.allocator)
		}
	}
	if len(cfg.src) == 0 || len(cfg.gen) == 0 || len(cfg.bin) == 0 {
		fmt.eprintfln("huginc: %s: src/gen/bin must not be empty", path)
		return cfg, false
	}
	if !valid_collection_name(cfg.collection) {
		fmt.eprintfln("huginc: %s: invalid collection name %q", path, cfg.collection)
		return cfg, false
	}
	if len(cfg.app_collection) > 0 && !valid_collection_name(cfg.app_collection) {
		fmt.eprintfln("huginc: %s: invalid app collection name %q", path, cfg.app_collection)
		return cfg, false
	}
	load_local_overrides(&cfg)
	return cfg, true
}

resolve_sdk_path :: proc(cfg: Project_Config, cli_sdk: string) -> (string, bool) {
	sdk := ""
	if len(cli_sdk) > 0 {
		sdk = absolute_path(cli_sdk)
	} else if env_sdk := os.get_env("HUGINN_HOME", context.allocator); len(env_sdk) > 0 {
		sdk = absolute_path(env_sdk)
	} else if len(cfg.sdk) > 0 {
		sdk = path_under(cfg.dir, cfg.sdk)
	}
	if len(sdk) == 0 {
		fmt.eprintln("huginc: Huginn SDK not found: pass --sdk <sdk_dir>, set HUGINN_HOME, or set sdk in huginn.toml")
		return "", false
	}
	if !os.exists(join_path(sdk, "core")) || !os.exists(join_path(sdk, "dom")) {
		fmt.eprintfln("huginc: %s does not look like a Huginn SDK (missing core/ or dom/)", sdk)
		return "", false
	}
	return sdk, true
}

resolve_runes_theme :: proc(cfg: Project_Config) -> string {
	if len(cfg.runes_theme) == 0 do return ""
	if filepath.is_abs(cfg.runes_theme) do return cfg.runes_theme
	return path_under(cfg.dir, cfg.runes_theme)
}

resolve_runes_safelist :: proc(cfg: Project_Config) -> string {
	if len(cfg.runes_safelist) == 0 do return ""
	parts := strings.split(cfg.runes_safelist, ",", context.allocator)
	defer delete(parts)
	b := strings.builder_make()
	for part in parts {
		f := strings.trim_space(part)
		if len(f) == 0 do continue
		resolved := path_under(cfg.dir, f)
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, resolved)
	}
	return strings.to_string(b)
}

resolve_path_list :: proc(cfg: Project_Config, raw: string) -> string {
	if len(raw) == 0 do return ""
	parts := strings.split(raw, ",", context.allocator)
	defer delete(parts)
	b := strings.builder_make()
	for part in parts {
		dir := strings.trim_space(part)
		if len(dir) == 0 do continue
		resolved := path_under(cfg.dir, dir)
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, resolved)
	}
	return strings.to_string(b)
}

// Parse `name=path,name2=path2` collections relative to the project directory
// into `name=absolute_path,...`.
resolve_extra_collections :: proc(cfg: Project_Config) -> string {
	if len(cfg.collections) == 0 do return ""
	parts := strings.split(cfg.collections, ",", context.allocator)
	defer delete(parts)
	b := strings.builder_make()
	for part in parts {
		entry := strings.trim_space(part)
		if len(entry) == 0 do continue
		eq := strings.index_byte(entry, '=')
		if eq <= 0 do continue
		name := strings.trim_space(entry[:eq])
		dir := strings.trim_space(entry[eq + 1:])
		if !valid_collection_name(name) || len(dir) == 0 do continue
		resolved := path_under(cfg.dir, dir)
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, name)
		strings.write_byte(&b, '=')
		strings.write_string(&b, resolved)
	}
	return strings.to_string(b)
}

resolve_project_extensions :: proc(cfg: ^Project_Config) -> bool {
	for i in 0..<cfg.extension_count {
		ext := &cfg.extensions[i]
		if len(ext.path) == 0 do continue
		root := path_under(cfg.dir, ext.path)
		ext.path = root
		pkg_dir := join_path(root, ext.pkg)
		if !os.exists(pkg_dir) {
			fmt.eprintfln("huginc: extension %q package directory does not exist: %s", ext.name, pkg_dir)
			return false
		}
		collection := extension_collection_name(ext.name)
		cfg.collections = csv_append(cfg.collections, strings.concatenate([]string{collection, "=", root}, context.allocator))
	}
	return true
}

resolve_runes_bin :: proc(cfg: Project_Config) -> string {
	if len(cfg.runes_bin) == 0 do return ""
	if filepath.is_abs(cfg.runes_bin) do return cfg.runes_bin
	return path_under(cfg.dir, cfg.runes_bin)
}

resolve_runes_content :: proc(cfg: Project_Config) -> string {
	if len(cfg.runes_content) == 0 do return ""
	parts := strings.split(cfg.runes_content, ",", context.allocator)
	defer delete(parts)
	b := strings.builder_make()
	for part in parts {
		dir := strings.trim_space(part)
		if len(dir) == 0 do continue
		resolved := path_under(cfg.dir, dir)
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, resolved)
	}
	return strings.to_string(b)
}

// ---------------------------------------------------------------------------
// Manifest dependencies: git/cache resolution, lockfile, local overrides
// ---------------------------------------------------------------------------

Lock_Dep :: struct {
	name:     string,
	source:   string,
	tag:      string,
	rev:      string,
	checksum: string,
}

Lock_File :: struct {
	entries: [32]Lock_Dep,
	count:   int,
}

lock_find :: proc(lock: ^Lock_File, name: string) -> ^Lock_Dep {
	for i in 0..<lock.count {
		if lock.entries[i].name == name do return &lock.entries[i]
	}
	return nil
}

lock_ensure :: proc(lock: ^Lock_File, name: string) -> ^Lock_Dep {
	if p := lock_find(lock, name); p != nil do return p
	if lock.count >= len(lock.entries) do return nil
	idx := lock.count
	lock.count += 1
	lock.entries[idx] = Lock_Dep{name = strings.clone(name, context.allocator)}
	return &lock.entries[idx]
}

load_lockfile :: proc(project_dir: string) -> Lock_File {
	lock := Lock_File{}
	path := join_path(project_dir, "huginn.lock")
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil do return lock
	defer delete(data)
	lines, _ := strings.split_lines(string(data))
	defer delete(lines)
	cur: ^Lock_Dep = nil
	for line in lines {
		s := strings.trim_space(line)
		if len(s) == 0 || s[0] == '#' do continue
		if s[0] == '[' {
			close := strings.index_byte(s, ']')
			cur = nil
			if close > 1 {
				sec := strings.trim_space(s[1:close])
				if strings.has_prefix(sec, "dep.") {
					name := strings.trim_space(sec[4:])
					if len(name) > 0 do cur = lock_ensure(&lock, name)
				}
			}
			continue
		}
		if cur == nil do continue
		eq := strings.index_byte(s, '=')
		if eq <= 0 do continue
		key := strings.trim_space(s[:eq])
		val := config_unquote(s[eq + 1:])
		switch key {
		case "source": cur.source = strings.clone(val, context.allocator)
		case "tag": cur.tag = strings.clone(val, context.allocator)
		case "rev": cur.rev = strings.clone(val, context.allocator)
		case "checksum": cur.checksum = strings.clone(val, context.allocator)
		}
	}
	return lock
}

save_lockfile :: proc(project_dir: string, lock: Lock_File) -> bool {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "# Generated by huginc. Pin dependency revisions; commit this file.\n")
	for i in 0..<lock.count {
		e := lock.entries[i]
		if len(e.name) == 0 do continue
		strings.write_string(&b, "\n[dep.")
		strings.write_string(&b, e.name)
		strings.write_string(&b, "]\n")
		strings.write_string(&b, "source = ")
		config_write_string(&b, e.source)
		strings.write_string(&b, "\n")
		if len(e.tag) > 0 {
			strings.write_string(&b, "tag = ")
			config_write_string(&b, e.tag)
			strings.write_string(&b, "\n")
		}
		if len(e.rev) > 0 {
			strings.write_string(&b, "rev = ")
			config_write_string(&b, e.rev)
			strings.write_string(&b, "\n")
		}
		if len(e.checksum) > 0 {
			strings.write_string(&b, "checksum = ")
			config_write_string(&b, e.checksum)
			strings.write_string(&b, "\n")
		}
	}
	if err := os.write_entire_file(join_path(project_dir, "huginn.lock"), transmute([]u8)strings.to_string(b)); err != nil {
		fmt.eprintfln("huginc: cannot write huginn.lock: %v", err)
		return false
	}
	return true
}

run_cmd_capture :: proc(cmd: []string, working_dir := "", quiet := false) -> (output: string, ok: bool) {
	desc := os.Process_Desc{command = cmd, working_dir = working_dir}
	state, stdout, stderr, err := os.process_exec(desc, context.allocator)
	defer {
		delete(stdout)
		delete(stderr)
	}
	if err != nil {
		if !quiet do fmt.eprintfln("huginc: failed to run %s: %v", cmd[0], err)
		return "", false
	}
	if !state.success {
		if !quiet && len(stderr) > 0 do fmt.eprint(string(stderr))
		if !quiet do fmt.eprintfln("huginc: command failed (exit %d): %s", state.exit_code, cmd[0])
		return "", false
	}
	return strings.clone(string(stdout), context.allocator), true
}

is_hex40 :: proc(s: string) -> bool {
	if len(s) != 40 do return false
	for i in 0..<len(s) {
		c := s[i]
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !ok do return false
	}
	return true
}

git_ls_remote_rev :: proc(url, ref: string) -> (rev: string, ok: bool) {
	out, rok := run_cmd_capture([]string{"git", "ls-remote", url, ref}, "", true)
	if !rok do return "", false
	lines, _ := strings.split_lines(out)
	defer delete(lines)
	for line in lines {
		t := strings.trim_space(line)
		if len(t) >= 40 && is_hex40(t[:40]) do return strings.clone(t[:40], context.allocator), true
	}
	return "", false
}

resolve_git_revision :: proc(url: string, dep: Dep_Spec) -> (rev: string, ok: bool) {
	if len(dep.rev) > 0 do return strings.clone(strings.trim_space(dep.rev), context.allocator), true
	if len(dep.tag) > 0 {
		tag := strings.trim_space(dep.tag)
		specs := [4]string{
			strings.concatenate([]string{"refs/tags/", tag, "^{}"}, context.allocator),
			strings.concatenate([]string{"refs/tags/", tag}, context.allocator),
			strings.concatenate([]string{"refs/heads/", tag}, context.allocator),
			tag,
		}
		for spec in specs {
			if r, rok := git_ls_remote_rev(url, spec); rok do return r, true
		}
	}
	return git_ls_remote_rev(url, "HEAD")
}

ensure_dep_cached :: proc(project_dir: string, dep: Dep_Spec, lock: ^Lock_File, lock_dirty: ^bool) -> (root: string, ok: bool) {
	url := dep.source
	if strings.has_prefix(url, "git+") {
		url = url[4:]
	} else if !strings.has_prefix(url, "http") && !strings.has_prefix(url, "file:") && !strings.has_prefix(url, "git@") && !strings.has_prefix(url, "/") && !strings.has_prefix(url, ".") {
		fmt.eprintfln("huginc: dependency %q has unsupported source %q (use git+<url> or path:<dir>)", dep.name, dep.source)
		return "", false
	}
	rev := ""
	if e := lock_find(lock, dep.name); e != nil {
		same_source := e.source == dep.source || (len(e.source) == 0)
		same_tag := len(dep.tag) == 0 || len(e.tag) == 0 || e.tag == dep.tag
		if same_source && same_tag && len(e.rev) > 0 do rev = e.rev
	}
	if len(rev) == 0 {
		resolved, rok := resolve_git_revision(url, dep)
		if !rok || len(resolved) == 0 {
			fmt.eprintfln("huginc: cannot resolve %s dependency from %s", dep.name, url)
			return "", false
		}
		rev = resolved
	}
	huginn_dir := join_path(project_dir, ".huginn")
	cache_root := join_path(huginn_dir, "cache")
	dep_root := join_path(cache_root, dep.name)
	root = join_path(dep_root, rev)
	if !os.exists(join_path(root, ".git")) {
		if os.exists(root) do _ = os.remove_all(root)
		if !os.exists(dep_root) {
			if mkerr := os.make_directory_all(dep_root); mkerr != nil {
				fmt.eprintfln("huginc: cannot create %s: %v", dep_root, mkerr)
				return "", false
			}
		}
		_, cok := run_cmd_capture([]string{"git", "clone", "--quiet", url, root}, "", false)
		if !cok {
			_ = os.remove_all(root)
			return "", false
		}
		_, okco := run_cmd_capture([]string{"git", "-C", root, "checkout", "--quiet", rev}, "", false)
		if !okco {
			return "", false
		}
	}
	out, vok := run_cmd_capture([]string{"git", "-C", root, "rev-parse", "HEAD"}, "", true)
	if !vok || strings.trim_space(out) != rev {
		fmt.eprintfln("huginc: cached %s checkout %s does not match locked rev %s", dep.name, root, rev)
		return "", false
	}
	entry := lock_ensure(lock, dep.name)
	if entry != nil {
		changed := false
		if entry.source != dep.source { entry.source = dep.source; changed = true }
		if entry.tag != dep.tag { entry.tag = dep.tag; changed = true }
		if entry.rev != rev { entry.rev = rev; changed = true }
		if entry.checksum != dep.checksum { entry.checksum = dep.checksum; changed = true }
		if changed do lock_dirty^ = true
	}
	return root, true
}

csv_append :: proc(base, item: string) -> string {
	a := strings.trim_space(base)
	b := strings.trim_space(item)
	if len(b) == 0 do return base
	if len(a) == 0 do return strings.clone(b, context.allocator)
	return strings.concatenate([]string{a, ",", b}, context.allocator)
}

resolve_runes_bin_for_root :: proc(cfg: ^Project_Config, root: string) -> (bin: string, ok: bool) {
	candidate := join_path(root, "bin/rune")
	if os.exists(candidate) do return candidate, true
	huginn_dir := join_path(cfg.dir, ".huginn")
	out_dir := join_path(huginn_dir, "bin")
	if !os.exists(out_dir) {
		if mkerr := os.make_directory_all(out_dir); mkerr != nil {
			fmt.eprintfln("huginc: cannot create %s: %v", out_dir, mkerr)
			return "", false
		}
	}
	bin = join_path(out_dir, "rune")
	if os.exists(bin) do return bin, true
	out_arg := strings.concatenate([]string{"-out:", bin}, context.allocator)
	_, bok := run_cmd_capture([]string{"odin", "build", "cli", out_arg}, root, false)
	if !bok {
		fmt.eprintfln("huginc: cannot build runes CLI from %s", root)
		return "", false
	}
	return bin, true
}

apply_dep_root :: proc(cfg: ^Project_Config, name, root: string) -> bool {
	if !os.exists(root) {
		fmt.eprintfln("huginc: dependency %q path does not exist: %s", name, root)
		return false
	}
	switch name {
	case "huginn":
		if !os.exists(join_path(root, "core")) || !os.exists(join_path(root, "dom")) {
			fmt.eprintfln("huginc: %s does not look like a Huginn SDK (missing core/ or dom/)", root)
			return false
		}
		cfg.sdk = root
	case "runes":
		bin, bok := resolve_runes_bin_for_root(cfg, root)
		if !bok do return false
		cfg.runes_bin = bin
		cfg.collections = csv_append(cfg.collections, strings.concatenate([]string{"runes=", root}, context.allocator))
	case "andvari":
		components := join_path(root, "components")
		if !os.exists(components) {
			fmt.eprintfln("huginc: Andvari dependency %s is missing components/", root)
			return false
		}
		cfg.component_paths = csv_append(cfg.component_paths, components)
		cfg.collections = csv_append(cfg.collections, strings.concatenate([]string{name, "=", root}, context.allocator))
		if os.exists(join_path(root, "andvari")) do cfg.runes_content = csv_append(cfg.runes_content, join_path(root, "andvari"))
		cfg.runes_content = csv_append(cfg.runes_content, components)
	case:
		fmt.eprintfln("huginc: unsupported dependency %q", name)
		return false
	}
	return true
}

resolve_project_dependencies :: proc(cfg: ^Project_Config, cli_sdk := "") -> bool {
	if cfg.dep_count == 0 do return true
	lock := load_lockfile(cfg.dir)
	lock_dirty := false
	ok := true
	for i in 0..<cfg.dep_count {
		dep := cfg.deps[i]
		if dep.name == "huginn" {
			if len(cli_sdk) > 0 {
				cfg.sdk = absolute_path(cli_sdk)
				continue
			}
			if env_sdk := strings.trim_space(os.get_env("HUGINN_HOME", context.allocator)); len(env_sdk) > 0 {
				cfg.sdk = absolute_path(env_sdk)
				continue
			}
		}
		if ov := override_find(cfg, dep.name); len(ov) > 0 {
			root := path_under(cfg.dir, ov)
			if !apply_dep_root(cfg, dep.name, root) { ok = false; break }
			continue
		}
		if strings.has_prefix(dep.source, "path:") || strings.has_prefix(dep.source, "path+") {
			cut := strings.has_prefix(dep.source, "path:") ? 5 : 5
			root := path_under(cfg.dir, dep.source[cut:])
			if !apply_dep_root(cfg, dep.name, root) { ok = false; break }
			continue
		}
		huginn_dir := join_path(cfg.dir, ".huginn")
		vendor_root := join_path(join_path(huginn_dir, "vendor"), dep.name)
		if os.exists(vendor_root) {
			if !apply_dep_root(cfg, dep.name, vendor_root) { ok = false; break }
			continue
		}
		root, rok := ensure_dep_cached(cfg.dir, dep, &lock, &lock_dirty)
		if !rok { ok = false; break }
		if !apply_dep_root(cfg, dep.name, root) { ok = false; break }
	}
	if !ok do return false
	if lock_dirty && !save_lockfile(cfg.dir, lock) do return false
	return true
}

copy_tree :: proc(src, dst: string) -> bool {
	entries, derr := os.read_all_directory_by_path(src, context.allocator)
	if derr != nil {
		fmt.eprintfln("huginc: cannot read directory %s: %v", src, derr)
		return false
	}
	defer os.file_info_slice_delete(entries, context.allocator)
	if !os.exists(dst) {
		if mkerr := os.make_directory_all(dst); mkerr != nil {
			fmt.eprintfln("huginc: cannot create %s: %v", dst, mkerr)
			return false
		}
	}
	for e in entries {
		if e.name == ".git" || e.name == ".huginn" || e.name == ".DS_Store" do continue
		target := join_path(dst, e.name)
		if e.type == .Directory {
			if !copy_tree(e.fullpath, target) do return false
		} else {
			data, rerr := os.read_entire_file(e.fullpath, context.allocator)
			if rerr != nil {
				fmt.eprintfln("huginc: cannot read %s: %v", e.fullpath, rerr)
				return false
			}
			werr := os.write_entire_file(target, data)
			delete(data)
			if werr != nil {
				fmt.eprintfln("huginc: cannot write %s: %v", target, werr)
				return false
			}
		}
	}
	return true
}

// `huginc vendor [project_dir]` copies resolved dependency trees into
// .huginn/vendor/<name> so offline/air-gapped builds can skip git/cache.
run_vendor :: proc(args: []string) -> bool {
	project_dir := "."
	for i := 2; i < len(args); i += 1 {
		a := args[i]
		if strings.has_prefix(a, "--") do continue
		project_dir = a
		break
	}
	cfg, cok := load_project_config(project_dir)
	if !cok do return false
	if cfg.dep_count == 0 {
		fmt.println("huginc: no dependencies declared in huginn.toml")
		return true
	}
	if !resolve_project_dependencies(&cfg) do return false
	lock := load_lockfile(cfg.dir)
	for i in 0..<cfg.dep_count {
		dep := cfg.deps[i]
		root := ""
		if ov := override_find(&cfg, dep.name); len(ov) > 0 {
			root = path_under(cfg.dir, ov)
		} else if strings.has_prefix(dep.source, "path:") || strings.has_prefix(dep.source, "path+") {
			root = path_under(cfg.dir, dep.source[5:])
		} else {
			if e := lock_find(&lock, dep.name); e != nil && len(e.rev) > 0 {
				cache_parent := join_path(join_path(cfg.dir, ".huginn"), "cache")
				root = join_path(join_path(cache_parent, dep.name), e.rev)
			}
		}
		if len(root) == 0 || !os.exists(root) {
			fmt.eprintfln("huginc: cannot locate resolved dependency %q for vendoring", dep.name)
			return false
		}
		vendor_base := join_path(join_path(cfg.dir, ".huginn"), "vendor")
		dst := join_path(vendor_base, dep.name)
		if os.exists(dst) do _ = os.remove_all(dst)
		if !copy_tree(root, dst) do return false
		fmt.printfln("vendored %s <- %s", dst, root)
	}
	return true
}

// `huginc link [name=]path ...` updates gitignored huginn.local.toml overrides.
run_link :: proc(args: []string) -> bool {
	project_dir := "."
	pairs := make([dynamic]string, context.allocator)
	defer delete(pairs)
	i := 2
	for i < len(args) {
		a := args[i]
		if a == "--project" && i + 1 < len(args) {
			project_dir = args[i + 1]
			i += 2
			continue
		}
		if strings.has_prefix(a, "--project=") {
			project_dir = a[len("--project="):]
			i += 1
			continue
		}
		append(&pairs, a)
		i += 1
	}
	cfg := Project_Config{dir = absolute_path(project_dir)}
	load_local_overrides(&cfg)
	if len(pairs) == 0 {
		if cfg.override_count == 0 {
			fmt.println("huginc: no local overrides")
			return true
		}
		for oi in 0..<cfg.override_count {
			fmt.printfln("%s = %s", cfg.overrides[oi].name, cfg.overrides[oi].path)
		}
		return true
	}
	for pair in pairs {
		name := ""
		path := ""
		eq := strings.index_byte(pair, '=')
		if eq > 0 {
			name = strings.trim_space(pair[:eq])
			path = strings.trim_space(pair[eq + 1:])
		} else {
			path = strings.trim_space(pair)
			trimmed := strings.trim_right(path, "/")
			name = base_name(trimmed)
		}
		if len(name) == 0 || len(path) == 0 || !valid_collection_name(name) {
			fmt.eprintfln("huginc: link expects [name=]path, got %q", pair)
			return false
		}
		override_set(&cfg, strings.clone(name, context.allocator), strings.clone(path, context.allocator))
	}
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "# Local development overrides (gitignored).\n[overrides]\n")
	for oi in 0..<cfg.override_count {
		strings.write_string(&b, cfg.overrides[oi].name)
		strings.write_string(&b, " = ")
		config_write_string(&b, cfg.overrides[oi].path)
		strings.write_string(&b, "\n")
	}
	path := join_path(cfg.dir, "huginn.local.toml")
	if err := os.write_entire_file(path, transmute([]u8)strings.to_string(b)); err != nil {
		fmt.eprintfln("huginc: cannot write %s: %v", path, err)
		return false
	}
	fmt.printfln("huginc: linked %s", path)
	return true
}

run_runes_build :: proc(runes_bin, src_dir, out_dir, extra_content, theme_path: string, safelist_paths := "") -> bool {
	if !os.exists(out_dir) {
		if err := os.make_directory_all(out_dir); err != nil {
			fmt.eprintfln("huginc: cannot create %s: %v", out_dir, err)
			return false
		}
	}
	cmd := make([dynamic]string, context.allocator)
	defer delete(cmd)
	append(&cmd, runes_bin, "build", "--content", src_dir)
	if len(extra_content) > 0 {
		for part in strings.split(extra_content, ",", context.allocator) {
			dir := strings.trim_space(part)
			if len(dir) > 0 do append(&cmd, "--content", dir)
		}
	}
	append(&cmd, "--out", join_path(out_dir, "runes.css"))
	append(&cmd, "--unlayered-utilities")
	if len(theme_path) > 0 do append(&cmd, "--theme", theme_path)
	if len(safelist_paths) > 0 {
		for sf in strings.split(safelist_paths, ",", context.allocator) {
			f := strings.trim_space(sf)
			if len(f) > 0 do append(&cmd, "--safelist", f)
		}
	}
	return run_cmd(cmd[:])
}

Prop_Field :: struct {
	name: string,
	kind: string,
}

// Parse the simple scalar Props struct fields from a component source. Used to
// generate a direct field-by-field wasm prop decoder so the reflection-based
// core:binary RTTI codec can be dropped from wasm (huge size/code win).
parse_props_fields :: proc(path: string) -> ([]Prop_Field, bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil do return nil, false
	defer delete(data, context.allocator)
	text := string(data)
	p := strings.index(text, "Props :: struct")
	if p < 0 do return nil, false
	brace := strings.index_byte(text[p:], '{')
	if brace < 0 do return nil, false
	start := p + brace + 1
	depth := 1
	end := -1
	for i := start; i < len(text); i += 1 {
		if text[i] == '{' do depth += 1
		else if text[i] == '}' {
			depth -= 1
			if depth == 0 { end = i; break }
		}
	}
	if end < 0 do return nil, false
	body := text[start:end]
	fields := make([dynamic]Prop_Field, 0, 8)
	// Split on newlines/commas; Props fields in this codebase are flat scalars.
	i := 0
	for i < len(body) {
		j := i
		for j < len(body) && body[j] != '\n' && body[j] != ',' do j += 1
		seg := strings.trim_space(body[i:j])
		if ci := strings.index(seg, "//"); ci >= 0 do seg = strings.trim_space(seg[:ci])
		if len(seg) > 0 {
			colon := strings.index_byte(seg, ':')
			if colon <= 0 do return nil, false
			name := strings.trim_space(seg[:colon])
			typ := strings.trim_space(seg[colon + 1:])
			if len(name) == 0 || len(typ) == 0 do return nil, false
			// Reject nested/compound types; caller falls back to RTTI decoder.
			if strings.contains(typ, "{") || strings.contains(typ, "}") || strings.contains(typ, "[") || strings.contains(typ, "^") || strings.has_prefix(typ, "map") || strings.has_prefix(typ, "struct") do return nil, false
			if typ != "string" && typ != "bool" && typ != "int" && typ != "i64" && typ != "i32" && typ != "i16" && typ != "i8" && typ != "u64" && typ != "u32" && typ != "u16" && typ != "u8" && typ != "f32" && typ != "f64" do return nil, false
			append(&fields, Prop_Field{name = strings.clone(name, context.allocator), kind = strings.clone(typ, context.allocator)})
		}
		i = j + 1
	}
	return fields[:], true
}

config_build_project :: proc(cfg: Project_Config, sdk: string, dev: bool) -> bool {
	src_dir := path_under(cfg.dir, cfg.src)
	out_dir := path_under(cfg.dir, cfg.gen)
	out_bin := path_under(cfg.dir, cfg.bin)
	core_import := strings.concatenate([]string{cfg.collection, ":core"}, context.allocator)
	dom_import := strings.concatenate([]string{cfg.collection, ":dom"}, context.allocator)
	driver_js_import := strings.concatenate([]string{cfg.collection, ":drivers/js"}, context.allocator)
	app_dir := ""
	if len(cfg.app_collection) > 0 {
		app_path := len(cfg.app_path) > 0 ? cfg.app_path : "."
		app_dir = path_under(cfg.dir, app_path)
	}
	exts := cfg.extensions
	return build_project(src_dir, out_dir, out_bin, core_import, dom_import, driver_js_import, dev, sdk, cfg.collection, cfg.app_collection, app_dir, resolve_runes_bin(cfg), resolve_runes_content(cfg), resolve_path_list(cfg, cfg.component_paths), resolve_extra_collections(cfg), resolve_runes_theme(cfg), resolve_runes_safelist(cfg), exts[:cfg.extension_count])
}

Project_CLI :: struct {
	dir:  string,
	sdk:  string,
	port: int,
}

parse_project_cli :: proc(args: []string, allow_port: bool) -> (opts: Project_CLI, ok: bool) {
	opts.dir = "."
	have_dir := false
	for i := 2; i < len(args); i += 1 {
		a := args[i]
		if a == "--no-minify" {
			g_minify = false
			continue
		}
		if a == "--no-tree-shake" {
			g_tree_shake = false
			continue
		}
		if a == "--sdk" {
			if i + 1 >= len(args) {
				fmt.eprintln("huginc: --sdk requires a directory")
				return opts, false
			}
			opts.sdk = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--sdk=") {
			opts.sdk = a[6:]
		} else if a == "--project" {
			if i + 1 >= len(args) {
				fmt.eprintln("huginc: --project requires a directory")
				return opts, false
			}
			opts.dir = args[i + 1]
			have_dir = true
			i += 1
		} else if strings.has_prefix(a, "--project=") {
			opts.dir = a[10:]
			have_dir = true
		} else if allow_port && a == "--port" {
			if i + 1 >= len(args) {
				fmt.eprintln("huginc: --port requires a number")
				return opts, false
			}
			p := parse_unsigned_int(args[i + 1])
			if p <= 0 || p > 65535 {
				fmt.eprintfln("huginc: invalid port %q", args[i + 1])
				return opts, false
			}
			opts.port = p
			i += 1
		} else if allow_port && strings.has_prefix(a, "--port=") {
			p := parse_unsigned_int(a[7:])
			if p <= 0 || p > 65535 {
				fmt.eprintfln("huginc: invalid port %q", a[7:])
				return opts, false
			}
			opts.port = p
		} else if !strings.has_prefix(a, "-") && !have_dir {
			opts.dir = a
			have_dir = true
		} else {
			fmt.eprintfln("huginc: unknown argument %q", a)
			return opts, false
		}
	}
	return opts, true
}

write_project_file :: proc(path, content: string) -> bool {
	if werr := os.write_entire_file(path, content); werr != nil {
		fmt.eprintfln("huginc: cannot write %s: %v", path, werr)
		return false
	}
	return true
}

config_write_string :: proc(sb: ^strings.Builder, value: string) {
	strings.write_byte(sb, '"')
	for i in 0..<len(value) {
		c := value[i]
		if c == '\\' || c == '"' do strings.write_byte(sb, '\\')
		strings.write_byte(sb, c)
	}
	strings.write_byte(sb, '"')
}

STARTER_LAYOUT_HG :: `<script lang="odin">
State :: struct {
	visits: ^hg.Signal(int),
}

Props :: struct {}

setup :: proc(ctx: ^State, props: Props) {
	_ = props
	ctx.visits = hg.create_signal(0)
}

visit :: proc(ctx: ^State) {
	hg.set(ctx.visits, hg.get(ctx.visits) + 1)
}
</script>
<template>
	<div class="shell">
		<link rel="stylesheet" href="/app.css" />
		<header class="top">
			<a class="brand" href="/">Huginn</a>
			<span class="visit"><button class="visit_btn" @click={visit}>visit</button> <span class="visits">{hg.get(ctx.visits)}</span></span>
		</header>
		<main><slot /></main>
	</div>
</template>
<style>
.shell { min-height: 100vh; }
</style>
`

STARTER_INDEX_HG :: `<script lang="odin">
State :: struct {}

Props :: struct {}

setup :: proc(ctx: ^State, props: Props) {
	_ = ctx
	_ = props
}

page_head :: proc(ctx: ^State) -> hg.Head {
	_ = ctx
	return hg.Head{title = "Huginn App", description = "A full-stack Huginn app"}
}
</script>
<template>
	<section class="hero">
		<h1>Huginn</h1>
		<p>Signals, islands, routes and forms in one binary.</p>
	</section>
</template>
<style>
.hero { padding: 2rem; }
</style>
`

STARTER_ERROR_HG :: `<script lang="odin">
State :: struct {
	status:  int,
	message: string,
}

Props :: struct {
	status:  int,
	message: string,
}

setup :: proc(ctx: ^State, props: Props) {
	ctx.status = props.status
	ctx.message = props.message
}
</script>
<template>
	<div class="error_page">
		<h1>{ctx.status}</h1>
		<p>{ctx.message}</p>
		<a href="/">Home</a>
	</div>
</template>
<style>
.error_page { padding: 2rem; }
</style>
`

STARTER_API_SERVER_ODIN :: `package api

import hg "huginn:core"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = req
	_ = params
	server.respond_json(res, 200, "{\"message\":\"hello from Huginn\"}")
}
`

STARTER_CSS :: `body { margin: 0; font-family: ui-sans-serif, system-ui, sans-serif; color: #1f2933; background: #fbfbf8; }
.top { display: flex; justify-content: space-between; align-items: center; padding: 1rem 2rem; border-bottom: 1px solid #e4e7eb; }
.brand { color: inherit; text-decoration: none; font-weight: 700; letter-spacing: 0.04em; }
.visit { display: inline-flex; gap: 0.5rem; align-items: center; }
.visit_btn { padding: 0.4rem 0.8rem; border: 1px solid #cbd2d9; border-radius: 6px; background: #fff; cursor: pointer; }
.visits { font-variant-numeric: tabular-nums; }
main { padding: 2rem; }
h1 { margin-top: 0; }
`

copy_sdk_collection :: proc(sdk, dst_root: string) -> bool {
	runtime := []string{"core", "server", "dom", "drivers", "runtime"}
	for name in runtime {
		src := join_path(sdk, name)
		dst := join_path(dst_root, name)
		if !os.exists(src) {
			fmt.eprintfln("huginc: SDK %s is missing %s/", sdk, name)
			return false
		}
		if err := os.copy_directory_all(dst, src); err != nil {
			fmt.eprintfln("huginc: cannot copy %s -> %s: %v", src, dst, err)
			return false
		}
	}
	return true
}

run_init :: proc(args: []string) -> bool {
	if len(args) < 3 {
		fmt.eprintln("usage: huginc init <project_dir> [--name <name>] [--sdk <sdk_dir>] [--vendor]")
		return false
	}
	project_dir := args[2]
	name := ""
	sdk_arg := ""
	vendor := false
	for i := 3; i < len(args); i += 1 {
		a := args[i]
		if a == "--vendor" {
			vendor = true
		} else if a == "--name" {
			if i + 1 >= len(args) {
				fmt.eprintln("huginc: --name requires a value")
				return false
			}
			name = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--name=") {
			name = a[7:]
		} else if a == "--sdk" {
			if i + 1 >= len(args) {
				fmt.eprintln("huginc: --sdk requires a directory")
				return false
			}
			sdk_arg = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--sdk=") {
			sdk_arg = a[6:]
		} else {
			fmt.eprintfln("huginc: unknown argument %q", a)
			return false
		}
	}
	if os.exists(join_path(project_dir, "huginn.toml")) {
		fmt.eprintfln("huginc: %s already contains a huginn.toml", project_dir)
		return false
	}
	abs_dir := absolute_path(project_dir)
	if len(name) == 0 {
		name = base_name(abs_dir)
		if len(name) == 0 || name == "." || name == ".." do name = "huginn-app"
	}

	config_sdk := ""
	sdk_for_copy := ""
	if vendor {
		if len(sdk_arg) > 0 {
			sdk_for_copy = absolute_path(sdk_arg)
		} else if env_sdk := os.get_env("HUGINN_HOME", context.allocator); len(env_sdk) > 0 {
			sdk_for_copy = absolute_path(env_sdk)
		}
		if len(sdk_for_copy) == 0 {
			fmt.eprintln("huginc: --vendor requires --sdk <sdk_dir> or HUGINN_HOME")
			return false
		}
		config_sdk = "vendor/huginn"
	} else if len(sdk_arg) > 0 {
		config_sdk = absolute_path(sdk_arg)
	}

	if err := os.make_directory_all(join_path(abs_dir, "src")); err != nil {
		fmt.eprintfln("huginc: cannot create %s: %v", join_path(abs_dir, "src"), err)
		return false
	}
	if err := os.make_directory_all(join_path(abs_dir, "src/public")); err != nil {
		fmt.eprintfln("huginc: cannot create %s: %v", join_path(abs_dir, "src/public"), err)
		return false
	}
	if err := os.make_directory_all(join_path(abs_dir, "src/api")); err != nil {
		fmt.eprintfln("huginc: cannot create %s: %v", join_path(abs_dir, "src/api"), err)
		return false
	}
	if vendor {
		vendor_root := join_path(abs_dir, "vendor/huginn")
		if err := os.make_directory_all(vendor_root); err != nil {
			fmt.eprintfln("huginc: cannot create %s: %v", vendor_root, err)
			return false
		}
		if !copy_sdk_collection(sdk_for_copy, vendor_root) do return false
	}

	cfg := strings.builder_make()
	strings.write_string(&cfg, "# Huginn project configuration\n\n[project]\nname = ")
	config_write_string(&cfg, name)
	strings.write_string(&cfg, "\nsrc = \"src\"\ngen = \"gen\"\nbin = \"build/app\"\nport = 8085\n\n[huginn]\ncollection = \"huginn\"\nsdk = ")
	config_write_string(&cfg, config_sdk)
	strings.write_string(&cfg, "\n")
	if !write_project_file(join_path(abs_dir, "huginn.toml"), strings.to_string(cfg)) do return false
	strings.builder_destroy(&cfg)
	if !write_project_file(join_path(abs_dir, "src/layout.hg"), STARTER_LAYOUT_HG) do return false
	if !write_project_file(join_path(abs_dir, "src/index.hg"), STARTER_INDEX_HG) do return false
	if !write_project_file(join_path(abs_dir, "src/error.hg"), STARTER_ERROR_HG) do return false
	if !write_project_file(join_path(abs_dir, "src/api/hello.server.odin"), STARTER_API_SERVER_ODIN) do return false
	if !write_project_file(join_path(abs_dir, "src/public/app.css"), STARTER_CSS) do return false
	if !write_project_file(join_path(abs_dir, ".gitignore"), "/gen/\n/build/\n/app.wasm\n") do return false
	if len(config_sdk) > 0 {
		sdk_abs := config_sdk
		if !filepath.is_abs(sdk_abs) do sdk_abs = path_under(abs_dir, config_sdk)
		init_cfg := Project_Config{dir = abs_dir, src = "src", gen = "gen", collection = "huginn", sdk = config_sdk}
		_ = ensure_ols_config(init_cfg, sdk_abs)
	}

	fmt.printfln("initialized Huginn project in %s", abs_dir)
	if len(config_sdk) == 0 {
		fmt.println("  SDK: set sdk in huginn.toml, pass --sdk <sdk_dir>, or set HUGINN_HOME")
	}
	fmt.println("  build: huginc build <project_dir> [--sdk <sdk_dir>]")
	fmt.println("  dev:   huginc dev <project_dir> [--port <port>] [--sdk <sdk_dir>]")
	fmt.println("  lsp:   huginc lsp <project_dir> [--ols <path>] [--no-ols]")
	return true
}

// A component needs wasm hydration only if it uses reactive state, two-way
// bindings or event handlers. Purely static islands are SSR-only; removing their
// generated hydrate code from app_wasm avoids shipping dead JS-side code.
component_is_interactive :: proc(src: string) -> bool {
	if strings.contains(src, "create_signal") || strings.contains(src, "Signal") do return true
	if strings.contains(src, "create_resource") || strings.contains(src, "Resource") do return true
	if strings.contains(src, "bind:") do return true
	if strings.contains(src, "@(server_action)") do return true
	if strings.contains(src, "on_mount") || strings.contains(src, "on_destroy") do return true
	for i in 0..<len(src) {
		if src[i] != '@' do continue
		if i + 1 < len(src) && src[i + 1] == '(' do continue
		j := i + 1
		for j < len(src) {
			c := src[j]
			ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.' || c == ':'
			if !ok do break
			j += 1
		}
		if j > i + 1 && j + 1 < len(src) && src[j] == '=' && src[j + 1] == '{' do return true
	}
	return false
}

component_can_render_source :: proc(file: string, comps: []Project_Comp, depth: int = 0) -> bool {
	if depth > 12 do return false
	data, err := os.read_entire_file(file, context.allocator)
	if err != nil do return false
	defer delete(data, context.allocator)
	text := string(data)
	ts := strings.index(text, "<template>")
	te := strings.index(text, "</template>")
	if ts < 0 || te < ts do return false
	tpl := text[ts + len("<template>"):te]
	if strings.contains(tpl, "{#each") || strings.contains(tpl, "{#await") do return false
	for other in comps {
		if other.file == file do continue
		if strings.contains(tpl, strings.concatenate([]string{"<", other.name}, context.allocator)) {
			if !component_can_render_source(other.file, comps, depth + 1) do return false
		}
	}
	return true
}

run_project :: proc(args: []string) -> bool {
	if len(args) < 6 {
		fmt.eprintln("usage: huginc project <src_dir> <out_dir> <core_import> <dom_import> [driver_js_import] [--components <dir>]...")
		return false
	}
	src_dir := args[2]
	out_dir := args[3]
	core_import := args[4]
	dom_import := args[5]
	driver_js_import := ""
	extra_start := 6
	if len(args) >= 7 && !strings.has_prefix(args[6], "--") {
		driver_js_import = args[6]
		extra_start = 7
	}
	component_dirs := make([dynamic]string, context.allocator)
	defer delete(component_dirs)
	dom_source_dir := ""
	ci := extra_start
	for ci < len(args) {
		if args[ci] == "--components" && ci + 1 < len(args) {
			append(&component_dirs, args[ci + 1])
			ci += 2
		} else if args[ci] == "--dom-dir" && ci + 1 < len(args) {
			dom_source_dir = args[ci + 1]
			ci += 2
		} else {
			ci += 1
		}
	}

	sources := make([dynamic]Project_Source, context.allocator)
	defer delete(sources)
	collect_sources(src_dir, "", &sources, context.allocator)
	for cdir in component_dirs {
		collect_sources(cdir, "", &sources, context.allocator, true)
	}
	if len(sources) == 0 {
		fmt.eprintfln("huginc: no .hg files in %s", src_dir)
		return false
	}

	// Embed public assets (and compute their content versions) before compiling
	// components so static asset refs like /icons.svg can be rewritten to their
	// fingerprinted URL at build time instead of becoming JS-side bindings.
	assets := make([dynamic]Project_Asset, context.allocator)
	defer delete(assets)
	public_dir := join_path(src_dir, "public")
	if os.exists(public_dir) {
		out_assets := join_path(out_dir, "assets")
		if !os.exists(out_assets) {
			if mkerr := os.make_directory_all(out_assets); mkerr != nil {
				fmt.eprintfln("huginc: cannot create %s: %v", out_assets, mkerr)
				return false
			}
		}
		collect_public_assets(public_dir, out_assets, "", &assets, context.allocator)
	}
	icon_hashed_url := ""
	for a in assets {
		if a.url == "/icons.svg" {
			icon_hashed_url = fmt.aprintf("/icons.svg?v=%s", a.version)
			break
		}
	}

	comps := make([dynamic]Project_Comp, context.allocator)
	defer delete(comps)
	endpoints := make([dynamic]Project_Endpoint, context.allocator)
	defer delete(endpoints)
	for src in sources {
		if src.is_server {
			if src.is_external do continue
			base_nm := strip_server_odin(src.name)
			dir_prefix := sanitize_stem(src.rel_dir)
			local_stem := strip_leading_underscore(sanitize_stem(base_nm))
			if len(local_stem) == 0 do local_stem = "index"
			stem := len(dir_prefix) > 0 ? strings.concatenate([]string{dir_prefix, "_", local_stem}, context.allocator) : local_stem
			stem = strip_leading_underscore(stem)
			if len(stem) == 0 do stem = "endpoint"
			route_path := ""
			base_part := parse_route_path(base_nm)
			url_dir := url_rel_dir(src.rel_dir)
			if len(url_dir) == 0 {
				route_path = base_part
			} else if base_nm == "index" {
				route_path = strings.concatenate([]string{"/", url_dir}, context.allocator)
			} else {
				route_path = strings.concatenate([]string{"/", url_dir, base_part}, context.allocator)
			}
			if !route_syntax_ok(route_path) {
				fmt.eprintfln("huginc: %s: invalid route pattern (optional/catch-all must be last)", src.file)
				return false
			}
			append(&endpoints, Project_Endpoint{
				pkg        = strings.concatenate([]string{"endpoint_", stem}, context.allocator),
				file       = src.file,
				rel_dir    = src.rel_dir,
				route_path = route_path,
			})
			continue
		}
		base_nm := strip_hg(src.name)
		is_layout := !src.is_external && base_nm == "layout"
		is_error := !src.is_external && base_nm == "error"
		is_route := !src.is_external && !strings.has_prefix(base_nm, "_") && !is_layout && !is_error
		local_stem := is_route ? sanitize_stem(base_nm) : make_stem(strip_leading_underscore(base_nm))
		dir_prefix := src.is_external ? "" : sanitize_stem(src.rel_dir)
		// sanitize_stem on "blog/admin" gives "blog_admin"
		stem := len(dir_prefix) > 0 ? strings.concatenate([]string{dir_prefix, "_", local_stem}, context.allocator) : local_stem
		stem = strip_leading_underscore(stem)
		if len(stem) == 0 do stem = "component"
		stem = safe_odin_stem(stem, context.allocator)
		route_path := ""
		if is_route {
			base_part := parse_route_path(base_nm)
			url_dir := url_rel_dir(src.rel_dir)
			if len(url_dir) == 0 {
				route_path = base_part
			} else if base_nm == "index" {
				route_path = strings.concatenate([]string{"/", url_dir}, context.allocator)
			} else {
				route_path = strings.concatenate([]string{"/", url_dir, base_part}, context.allocator)
			}
		}
		if is_route && !route_syntax_ok(route_path) {
			fmt.eprintfln("huginc: %s: invalid route pattern (optional/catch-all must be last)", src.file)
			return false
		}
		append(&comps, Project_Comp{
			stem       = stem,
			name       = make_component_name(stem),
			file       = src.file,
			rel_dir    = src.rel_dir,
			is_route   = is_route,
			is_layout  = is_layout,
			is_error   = is_error,
			route_path = route_path,
			has_load   = false,
		})
	}

	for i in 0..<len(comps) {
		for j in i + 1..<len(comps) {
			if comps[i].stem == comps[j].stem {
				fmt.eprintfln("huginc: duplicate component %q (%s and %s)", comps[i].stem, comps[i].file, comps[j].file)
				return false
			}
		}
	}

	if g_tree_shake {
		prune_unreachable_components(&comps)
	}

	for c, ci in comps {
		data, rerr := os.read_entire_file(c.file, context.allocator)
		if rerr == nil {
			text := string(data)
			comps[ci].has_slot = strings.contains(text, "<slot")
			comps[ci].interactive = component_is_interactive(text)
			delete(data)
		}
	}

	for c in comps {
		children := make([dynamic]sfc.Child_Descriptor, context.allocator)
		for other in comps {
			if other.stem == c.stem || other.is_layout || other.is_error do continue
			append(&children, sfc.Child_Descriptor{
				tag         = other.name,
				alias       = other.stem,
				import_path = strings.concatenate([]string{"../", other.stem}, context.allocator),
				has_slot    = other.has_slot,
				has_render  = component_can_render_source(other.file, comps[:], 0),
				interactive = other.interactive,
			})
		}
		src, rerr := os.read_entire_file(c.file, context.allocator)
		if rerr != nil {
			fmt.eprintfln("huginc: cannot read %s: %v", c.file, rerr)
			return false
		}
		src_text := string(src)
		src_replaced := false
		if len(icon_hashed_url) > 0 && strings.contains(src_text, "/icons.svg") {
			replaced_text, _ := strings.replace_all(src_text, "/icons.svg", icon_hashed_url)
			src_text = replaced_text
			src_replaced = true
		}
		// update has_load in comps array (range copy)
		for &mc in comps {
			if mc.stem == c.stem {
				mc.has_load = strings.contains(src_text, "load :: proc")
				mc.has_actions = strings.contains(src_text, "@(server_action)")
				mc.has_title = strings.contains(src_text, "head_title :: proc")
				mc.has_page_head = strings.contains(src_text, "page_head :: proc")
				mc.has_form_action = strings.contains(src_text, "@(form_action)")
					mc.fragment_refresh = strings.contains(src_text, "fragment_refresh :: true") || strings.contains(src_text, "fragment_refresh::true")
				mc.interactive = component_is_interactive(src_text)
				mc.has_on_mount = strings.contains(src_text, "on_mount :: proc") || strings.contains(src_text, "on_mount::proc")
				mc.has_on_destroy = strings.contains(src_text, "on_destroy :: proc") || strings.contains(src_text, "on_destroy::proc")
			}
		}
		files, err := sfc.compile(src_text, sfc.Compile_Options{
			minify          = g_minify,
			component_name  = c.name,
			file_stem       = c.stem,
			package_name    = c.stem,
			core_import     = prefix_import(core_import),
			dom_import      = prefix_import(dom_import),
			driver_js_import = len(driver_js_import) > 0 ? prefix_import(driver_js_import) : "",
			children        = children[:],
			is_layout       = c.is_layout,
			inline_static_children = !c.interactive,
			ssr_only        = !c.interactive,
		})
		if src_replaced do delete(src_text)
		delete(src)
		for ch in children do delete(ch.import_path)
		delete(children)
		if len(err) > 0 {
			fmt.eprintfln("huginc: %s: %s", c.file, err)
			return false
		}
		pkg_dir := join_path(out_dir, c.stem)
		if !os.exists(pkg_dir) {
			if mkerr := os.make_directory_all(pkg_dir); mkerr != nil {
				fmt.eprintfln("huginc: cannot create %s: %v", pkg_dir, mkerr)
				return false
			}
		}
		for f in files {
			path := join_path(pkg_dir, f.name)
			if werr := os.write_entire_file(path, f.content); werr != nil {
				fmt.eprintfln("huginc: cannot write %s: %v", path, werr)
				return false
			}
			fmt.println("generated", path)
			delete(f.name)
			delete(f.content)
		}
		delete(files)
	}

	// Generate endpoint packages from .server.odin snippets.
	server_base := server_package_from_core(core_import)
	for ep in endpoints {
		ep_dir := join_path(out_dir, ep.pkg)
		if !os.exists(ep_dir) {
			if mkerr := os.make_directory_all(ep_dir); mkerr != nil {
				fmt.eprintfln("huginc: cannot create %s: %v", ep_dir, mkerr)
				return false
			}
		}
		snippet, rerr := os.read_entire_file(ep.file, context.allocator)
		if rerr != nil {
			fmt.eprintfln("huginc: cannot read %s: %v", ep.file, rerr)
			return false
		}
		before_package, after_package, explicit_package := split_package_decl(string(snippet))
		src := strings.builder_make()
		strings.write_string(&src, "package ")
		strings.write_string(&src, ep.pkg)
		strings.write_string(&src, "\n")
		if explicit_package {
			strings.write_string(&src, before_package)
			strings.write_string(&src, after_package)
			strings.write_string(&src, "\n")
		} else {
			strings.write_string(&src, "import hg ")
			write_odin_string(&src, prefix_import(core_import))
			strings.write_string(&src, "\nimport server ")
			write_odin_string(&src, prefix_import(server_base))
			strings.write_string(&src, "\n\n")
			strings.write_string(&src, string(snippet))
		}
		delete(snippet)
		path := join_path(ep_dir, "handler.gen.odin")
		if werr := os.write_entire_file(path, strings.to_string(src)); werr != nil {
			fmt.eprintfln("huginc: cannot write %s: %v", path, werr)
			return false
		}
		fmt.println("generated", path)
		strings.builder_destroy(&src)
	}
	gen_project_app(out_dir, comps[:], endpoints[:], assets[:], core_import, dom_import, driver_js_import, dom_source_dir)
	if !write_middleware_file(out_dir, src_dir, core_import) do return false
	return true
}

run_cmd :: proc(cmd: []string) -> bool {
	desc := os.Process_Desc{command = cmd}
	state, stdout, stderr, err := os.process_exec(desc, context.allocator)
	defer {
		delete(stdout)
		delete(stderr)
	}
	if err != nil {
		fmt.eprintfln("huginc: failed to run %s: %v", cmd[0], err)
		return false
	}
	if len(stdout) > 0 do fmt.print(string(stdout))
	if len(stderr) > 0 do fmt.eprint(string(stderr))
	if !state.success {
		fmt.eprintfln("huginc: command failed (exit %d): %s", state.exit_code, cmd[0])
		return false
	}
	return true
}

build_project :: proc(
	src_dir, out_dir, out_bin, core_import, dom_import, driver_js_import: string,
	dev: bool,
	sdk_dir := "",
	collection_name := "",
	app_collection := "",
	app_dir := "",
	runes_bin := "",
	runes_content := "",
	component_paths := "",
	extra_collections := "",
	runes_theme := "",
	runes_safelist := "",
	extensions: []Extension_Spec = nil,
) -> bool {
	if len(runes_bin) > 0 {
		if !run_runes_build(runes_bin, src_dir, out_dir, runes_content, runes_theme, runes_safelist) do return false
	}
	p_args := make([dynamic]string, context.allocator)
	append(&p_args, "huginc", "project", src_dir, out_dir, core_import, dom_import)
	if len(driver_js_import) > 0 do append(&p_args, driver_js_import)
	if len(component_paths) > 0 {
		for cdir in strings.split(component_paths, ",", context.allocator) {
			cdir := strings.trim_space(cdir)
			if len(cdir) > 0 {
				append(&p_args, "--components", cdir)
			}
		}
	}
	if len(sdk_dir) > 0 {
		append(&p_args, "--dom-dir", join_path(sdk_dir, "dom"))
	} else if import_collection_name(core_import) != "" {
		if env_sdk := strings.trim_space(os.get_env("HUGINN_HOME", context.allocator)); len(env_sdk) > 0 {
			append(&p_args, "--dom-dir", join_path(absolute_path(env_sdk), "dom"))
		}
	}
	ok := run_project(p_args[:])
	delete(p_args)
	if !ok do return false
	if !write_extensions_file(out_dir, extensions) do return false

	collection := collection_name
	if len(collection) == 0 do collection = import_collection_name(core_import)
	extra_flags := make([dynamic]string, context.allocator)
	defer delete(extra_flags)
	if len(collection) > 0 {
		sdk := sdk_dir
		if len(sdk) == 0 {
			env_sdk := os.get_env("HUGINN_HOME", context.allocator)
			if len(env_sdk) > 0 do sdk = absolute_path(env_sdk)
		}
		if len(sdk) == 0 {
			fmt.eprintln("huginc: collection imports require an SDK: pass --sdk <sdk_dir>, set HUGINN_HOME, or set sdk in huginn.toml")
			return false
		}
		if !os.exists(join_path(sdk, "core")) {
			fmt.eprintfln("huginc: %s does not look like a Huginn SDK (missing core/)", sdk)
			return false
		}
		append(&extra_flags, strings.concatenate([]string{"-collection:", collection, "=", sdk}, context.allocator))
	}
	if len(app_collection) > 0 {
		if len(app_dir) == 0 || !os.exists(app_dir) {
			fmt.eprintfln("huginc: app collection %q path %q does not exist", app_collection, app_dir)
			return false
		}
		append(&extra_flags, strings.concatenate([]string{"-collection:", app_collection, "=", app_dir}, context.allocator))
	}
	if len(extra_collections) > 0 {
		for entry in strings.split(extra_collections, ",", context.allocator) {
			entry := strings.trim_space(entry)
			if len(entry) > 0 {
				append(&extra_flags, strings.concatenate([]string{"-collection:", entry}, context.allocator))
			}
		}
	}

	bin_parent := parent_dir_path(out_bin)
	if len(bin_parent) > 0 && !os.exists(bin_parent) {
		if mkerr := os.make_directory_all(bin_parent); mkerr != nil {
			fmt.eprintfln("huginc: cannot create %s: %v", bin_parent, mkerr)
			return false
		}
	}

	app_dir := join_path(out_dir, "app")
	wasm_path := join_path(out_dir, "app.wasm")
	cmd_wasm := make([dynamic]string, context.allocator)
	defer delete(cmd_wasm)
	append(&cmd_wasm, "odin", "build", app_dir, "-target:js_wasm32", strings.concatenate([]string{"-out:", wasm_path}, context.allocator))
	if !dev do append(&cmd_wasm, "-o:size")
	for f in extra_flags do append(&cmd_wasm, f)
	if !run_cmd(cmd_wasm[:]) do return false
	if g_minify && !strip_wasm_in_place(wasm_path) do return false
	if !precompress_wasm_in_place(wasm_path) do return false

	cmd_native := make([dynamic]string, context.allocator)
	defer delete(cmd_native)
	append(&cmd_native, "odin", "build", app_dir, strings.concatenate([]string{"-out:", out_bin}, context.allocator))
	if !dev do append(&cmd_native, "-o:size")
	if dev do append(&cmd_native, "-define:HUGINN_DEV=true")
	for f in extra_flags do append(&cmd_native, f)
	if !run_cmd(cmd_native[:]) do return false
	return true
}

run_build :: proc(args: []string) {
	legacy := len(args) >= 7 && len(args) <= 8 && !strings.has_prefix(args[2], "-")
	if !legacy {
		opts, ok := parse_project_cli(args, false)
		if !ok do os.exit(1)
		cfg, cok := load_project_config(opts.dir)
		if !cok do os.exit(1)
		if !resolve_project_dependencies(&cfg, opts.sdk) do os.exit(1)
		if !resolve_project_extensions(&cfg) do os.exit(1)
		sdk, sok := resolve_sdk_path(cfg, opts.sdk)
		if !sok do os.exit(1)
		_ = ensure_ols_config(cfg, sdk)
		if !config_build_project(cfg, sdk, false) do os.exit(1)
		out_bin := path_under(cfg.dir, cfg.bin)
		wasm_path := join_path(path_under(cfg.dir, cfg.gen), "app.wasm")
		fmt.printfln("built single binary %s (embedded %s)", out_bin, wasm_path)
		return
	}
	if len(args) < 7 || len(args) > 8 {
		fmt.eprintln("usage: huginc build <src_dir> <out_dir> <out_bin> <core_import> <dom_import> [driver_js_import]")
		fmt.eprintln("   or: huginc build [project_dir] [--sdk <sdk_dir>]")
		os.exit(1)
	}
	src_dir := args[2]
	out_dir := args[3]
	out_bin := args[4]
	core_import := args[5]
	dom_import := args[6]
	driver_js_import := ""
	if len(args) >= 8 do driver_js_import = args[7]

	if !build_project(src_dir, out_dir, out_bin, core_import, dom_import, driver_js_import, false) {
		os.exit(1)
	}
	wasm_path := join_path(out_dir, "app.wasm")
	fmt.printfln("built single binary %s (embedded %s)", out_bin, wasm_path)
}

// Drop WebAssembly custom sections (debug names, tool metadata) in place.
strip_wasm_in_place :: proc(path: string) -> bool {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil do return false
	defer delete(data, context.allocator)
	mined := minify.wasm_bytes(data, context.allocator)
	defer delete(mined, context.allocator)
	if len(mined) == len(data) do return true
	if werr := os.write_entire_file(path, mined); werr != nil {
		fmt.eprintfln("huginc: cannot write minified wasm %s: %v", path, werr)
		return false
	}
	return true
}

// Precompress the built wasm module for production; the generated app embeds the
// gzip bytes and serves them directly when the client accepts gzip.
precompress_wasm_in_place :: proc(path: string) -> bool {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintfln("huginc: cannot read %s for gzip: %v", path, err)
		return false
	}
	defer delete(data, context.allocator)
	buf := make([dynamic]u8, 0, len(data) / 2 + 64, context.allocator)
	defer delete(buf)
	gerr := deflate.compress_gzip_to_dynamic(&buf, data, .Default, {}, context.allocator)
	if gerr != nil {
		fmt.eprintfln("huginc: gzip compression failed for %s", path)
		return false
	}
	gz_path := strings.concatenate([]string{path, ".gz"}, context.allocator)
	defer delete(gz_path, context.allocator)
	if werr := os.write_entire_file(gz_path, buf[:]); werr != nil {
		fmt.eprintfln("huginc: cannot write %s: %v", gz_path, werr)
		return false
	}
	return true
}

fnv_mix :: proc(h: u64, data: []u8) -> u64 {
	x := h
	for b in data {
		x ~= u64(b)
		x *= 1099511628211
	}
	return x
}

Fingerprint :: struct {
	code: u64,
	css:  u64,
}

source_fingerprint_dir :: proc(dir: string, fp: ^Fingerprint, in_public := false) {
	entries, derr := os.read_all_directory_by_path(dir, context.allocator)
	if derr != nil do return
	defer os.file_info_slice_delete(entries, context.allocator)
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
	for e in entries {
		if e.type == .Directory {
			if strings.has_prefix(e.name, ".") || e.name == "gen" do continue
			if e.name == "public" {
				fp.css = fnv_mix(fp.css, transmute([]u8)e.name)
				source_fingerprint_dir(e.fullpath, fp, true)
			} else if in_public {
				fp.css = fnv_mix(fp.css, transmute([]u8)e.name)
				fp.code = fnv_mix(fp.code, transmute([]u8)e.name)
				source_fingerprint_dir(e.fullpath, fp, true)
			} else {
				fp.code = fnv_mix(fp.code, transmute([]u8)e.name)
				source_fingerprint_dir(e.fullpath, fp, false)
			}
		} else {
			if strings.has_prefix(e.name, ".") do continue
			is_hg := strings.has_suffix(e.name, ".hg") && !in_public
			is_mw := !in_public && e.name == "middleware.odin"
			is_css_file := in_public && strings.has_suffix(e.name, ".css")
			is_code_file := (in_public && !is_css_file) || (!in_public && strings.has_suffix(e.name, ".server.odin")) || is_mw
			if !is_hg && !is_css_file && !is_code_file do continue
			data, rerr := os.read_entire_file(e.fullpath, context.allocator)
			if rerr != nil do continue
			if is_hg {
				comp, serr := sfc.split_component(string(data))
				if len(serr) == 0 {
					fp.code = fnv_mix(fp.code, transmute([]u8)e.name)
					fp.code = fnv_mix(fp.code, transmute([]u8)comp.script)
					fp.code = fnv_mix(fp.code, transmute([]u8)comp.template)
					fp.css = fnv_mix(fp.css, transmute([]u8)e.name)
					fp.css = fnv_mix(fp.css, transmute([]u8)comp.style)
				} else {
					fp.code = fnv_mix(fp.code, transmute([]u8)e.name)
					fp.code = fnv_mix(fp.code, data)
				}
			} else if is_css_file {
				fp.css = fnv_mix(fp.css, transmute([]u8)e.name)
				fp.css = fnv_mix(fp.css, data)
			} else {
				fp.code = fnv_mix(fp.code, transmute([]u8)e.name)
				fp.code = fnv_mix(fp.code, data)
			}
			delete(data)
		}
	}
}

source_fingerprint :: proc(src_dir: string) -> Fingerprint {
	fp := Fingerprint{code = 1469598103934665603, css = 1469598103934665603}
	source_fingerprint_dir(src_dir, &fp)
	return fp
}

start_server :: proc(bin, port: string) -> (os.Process, bool) {
	desc := os.Process_Desc{
		command = []string{bin, port},
		stdout  = os.stdout,
		stderr  = os.stderr,
		stdin   = os.stdin,
	}
	child, err := os.process_start(desc)
	if err != nil {
		fmt.eprintfln("huginc dev: cannot start server: %v", err)
		return {}, false
	}
	fmt.printfln("huginc dev: serving http://127.0.0.1:%s/", port)
	return child, true
}

run_dev_loop :: proc(
	src_dir, out_dir, out_bin, port, core_import, dom_import, driver_js_import, sdk_dir, collection_name, app_collection, app_dir, runes_bin, runes_content, component_paths, extra_collections, runes_theme: string, runes_safelist := "", extensions: []Extension_Spec = nil,
) {
	seq := 1
	g_minify = false
	token := fmt.tprintf("dev-%d", seq)
	_ = os.set_env("HUGINN_BUILD_ID", token)
	_ = os.set_env("HUGINN_DEV_MODE", "full")
	last_fp := source_fingerprint(src_dir)
	server: os.Process
	has_server := false

	fmt.printfln("huginc dev: watching %s (build %s)", src_dir, token)
	if !build_project(src_dir, out_dir, out_bin, core_import, dom_import, driver_js_import, true, sdk_dir, collection_name, app_collection, app_dir, runes_bin, runes_content, component_paths, extra_collections, runes_theme, runes_safelist, extensions) {
		fmt.eprintln("huginc dev: initial build failed; waiting for changes")
	} else {
		server, has_server = start_server(out_bin, port)
	}

	for {
		time.sleep(300 * time.Millisecond)
		fp := source_fingerprint(src_dir)
		if fp.code == last_fp.code && fp.css == last_fp.css do continue
		code_changed := fp.code != last_fp.code
		last_fp = fp
		seq += 1
		token = fmt.tprintf("dev-%d", seq)
		mode := code_changed ? "full" : "assets"
		_ = os.set_env("HUGINN_BUILD_ID", token)
		_ = os.set_env("HUGINN_DEV_MODE", mode)
		fmt.printfln("huginc dev: source changed, rebuilding (%s, mode=%s)", token, mode)
		if !build_project(src_dir, out_dir, out_bin, core_import, dom_import, driver_js_import, true, sdk_dir, collection_name, app_collection, app_dir, runes_bin, runes_content, component_paths, extra_collections, runes_theme, runes_safelist, extensions) {
			fmt.eprintln("huginc dev: build failed; keeping previous server")
			continue
		}
		if has_server {
			_ = os.process_kill(server)
			_, _ = os.process_wait(server, 2 * time.Second)
			has_server = false
		}
		time.sleep(100 * time.Millisecond)
		server, has_server = start_server(out_bin, port)
	}
}

run_dev :: proc(args: []string) {
	legacy := len(args) >= 8 && len(args) <= 9 && !strings.has_prefix(args[2], "-")
	if !legacy {
		opts, ok := parse_project_cli(args, true)
		if !ok do os.exit(1)
		cfg, cok := load_project_config(opts.dir)
		if !cok do os.exit(1)
		if !resolve_project_dependencies(&cfg, opts.sdk) do os.exit(1)
		if !resolve_project_extensions(&cfg) do os.exit(1)
		sdk, sok := resolve_sdk_path(cfg, opts.sdk)
		if !sok do os.exit(1)
		_ = ensure_ols_config(cfg, sdk)
		port := cfg.port
		if opts.port > 0 do port = opts.port
		src_dir := path_under(cfg.dir, cfg.src)
		out_dir := path_under(cfg.dir, cfg.gen)
		out_bin := path_under(cfg.dir, cfg.bin)
		core_import := strings.concatenate([]string{cfg.collection, ":core"}, context.allocator)
		dom_import := strings.concatenate([]string{cfg.collection, ":dom"}, context.allocator)
		driver_js_import := strings.concatenate([]string{cfg.collection, ":drivers/js"}, context.allocator)
		app_dir := ""
		if len(cfg.app_collection) > 0 {
			app_path := len(cfg.app_path) > 0 ? cfg.app_path : "."
			app_dir = path_under(cfg.dir, app_path)
		}
		run_dev_loop(src_dir, out_dir, out_bin, fmt.aprintf("%d", port), core_import, dom_import, driver_js_import, sdk, cfg.collection, cfg.app_collection, app_dir, resolve_runes_bin(cfg), resolve_runes_content(cfg), resolve_path_list(cfg, cfg.component_paths), resolve_extra_collections(cfg), resolve_runes_theme(cfg), resolve_runes_safelist(cfg), cfg.extensions[:cfg.extension_count])
		return
	}
	if len(args) < 8 || len(args) > 9 {
		fmt.eprintln("usage: huginc dev <src_dir> <out_dir> <out_bin> <port> <core_import> <dom_import> [driver_js_import]")
		fmt.eprintln("   or: huginc dev [project_dir] [--port <port>] [--sdk <sdk_dir>]")
		os.exit(1)
	}
	src_dir := args[2]
	out_dir := args[3]
	out_bin := args[4]
	port := args[5]
	core_import := args[6]
	dom_import := args[7]
	driver_js_import := ""
	if len(args) >= 9 do driver_js_import = args[8]
	run_dev_loop(src_dir, out_dir, out_bin, port, core_import, dom_import, driver_js_import, "", "", "", "", "", "", "", "", "")
}

main :: proc() {
	if len(os.args) >= 2 && os.args[1] == "init" {
		if !run_init(os.args) do os.exit(1)
		return
	}
	if len(os.args) >= 2 && os.args[1] == "lsp" {
		if !run_lsp(os.args) do os.exit(1)
		return
	}
	if len(os.args) >= 2 && os.args[1] == "project" {
		if !run_project(os.args) do os.exit(1)
		return
	}
	if len(os.args) >= 2 && os.args[1] == "build" {
		run_build(os.args)
		return
	}
	if len(os.args) >= 2 && os.args[1] == "dev" {
		run_dev(os.args)
		return
	}
	if len(os.args) >= 2 && os.args[1] == "link" {
		if !run_link(os.args) do os.exit(1)
		return
	}
	if len(os.args) >= 2 && os.args[1] == "vendor" {
		if !run_vendor(os.args) do os.exit(1)
		return
	}
	if len(os.args) < 6 || len(os.args) > 7 {
		fmt.eprintln("usage: huginc <input.hg> <out_dir> <package_name> <core_import> <dom_import> [driver_js_import]")
		os.exit(1)
	}

	input := os.args[1]
	out_dir := os.args[2]
	package_name := os.args[3]
	core_import := os.args[4]
	dom_import := os.args[5]
	driver_js_import := ""
	if len(os.args) >= 7 do driver_js_import = os.args[6]

	base := strip_hg(base_name(input))
	stem := make_stem(base)
	component_name := make_component_name(stem)

	src, rerr := os.read_entire_file(input, context.allocator)
	if rerr != nil {
		fmt.eprintfln("huginc: cannot read %s: %v", input, rerr)
		os.exit(1)
	}
	defer delete(src)

	files, err := sfc.compile(string(src), sfc.Compile_Options{
		minify         = g_minify,
		component_name = component_name,
		file_stem      = stem,
		package_name   = package_name,
		core_import       = core_import,
		dom_import        = dom_import,
		driver_js_import  = driver_js_import,
	})
	if len(err) > 0 {
		fmt.eprintfln("huginc: %s: %s", input, err)
		os.exit(1)
	}

	if !os.exists(out_dir) {
		if mkerr := os.make_directory_all(out_dir); mkerr != nil {
			fmt.eprintfln("huginc: cannot create %s: %v", out_dir, mkerr)
			os.exit(1)
		}
	}

	for f in files {
		path := join_path(out_dir, f.name)
		werr := os.write_entire_file(path, f.content)
		if werr != nil {
			fmt.eprintfln("huginc: cannot write %s: %v", path, werr)
			os.exit(1)
		}
		fmt.println("generated", path)
		delete(f.content)
	}
	delete(files)
}
