// Static asset discovery, compression, and WASM post-processing.

package main

import minify "../minify"
import "core:compress/deflate"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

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
			data: []u8
			if strings.has_suffix(strings.to_lower(e.name, context.temp_allocator), ".js") || strings.has_suffix(strings.to_lower(e.name, context.temp_allocator), ".mjs") {
				expanded, xok := expand_js_includes(e.fullpath, allocator)
				if !xok do os.exit(1)
				data = expanded
			} else {
				raw_data, rerr := os.read_entire_file(e.fullpath, allocator)
				if rerr != nil {
					fmt.eprintfln("huginc: cannot read %s: %v", e.fullpath, rerr)
					os.exit(1)
				}
				data = raw_data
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


// JS build-time includes: `// @include "./partial.js"` recursively inlines
// sibling source files so large scripts can stay modular on disk while the
// served/minified asset remains one classic script (same scope/order).
@(private = "file")
js_include_target :: proc(line: string) -> (rel: string, ok: bool) {
	trimmed := strings.trim_space(line)
	if !strings.has_prefix(trimmed, "// @include") do return "", false
	rest := strings.trim_space(trimmed[len("// @include"):])
	if len(rest) < 2 do return "", false
	quote := rest[0]
	if quote != '"' && quote != '\'' do return "", false
	end := strings.index_byte(rest[1:], quote)
	if end < 0 do return "", false
	rel = rest[1:1 + end]
	return rel, len(rel) > 0
}

@(private = "file")
expand_js_file :: proc(path: string, depth: int, allocator: runtime.Allocator) -> (out: []u8, ok: bool) {
	if depth > 16 {
		fmt.eprintfln("huginc: JS @include nesting too deep at %s", path)
		return nil, false
	}
	data, rerr := os.read_entire_file(path, allocator)
	if rerr != nil {
		fmt.eprintfln("huginc: cannot read JS include %s: %v", path, rerr)
		return nil, false
	}
	defer delete(data, allocator)
	src := string(data)
	b := make([dynamic]u8, 0, len(data) + 128, allocator)
	pos := 0
	for pos < len(src) {
		end := strings.index_byte(src[pos:], '\n')
		line_end := end < 0 ? len(src) : pos + end + 1
		line := src[pos:line_end]
		if rel, hit := js_include_target(line); hit {
			parent := parent_dir_path(path)
			inc_path := len(parent) > 0 ? join_path(parent, rel) : rel
			inc, iok := expand_js_file(inc_path, depth + 1, allocator)
			if !iok do return nil, false
			append(&b, ..inc)
			if len(inc) == 0 || inc[len(inc) - 1] != '\n' do append(&b, '\n')
			delete(inc, allocator)
		} else {
			append(&b, ..transmute([]u8)line)
		}
		pos = line_end
	}
	return b[:], true
}

expand_js_includes :: proc(path: string, allocator := context.allocator) -> (out: []u8, ok: bool) {
	return expand_js_file(path, 0, allocator)
}
