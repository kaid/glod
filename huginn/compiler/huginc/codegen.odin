// Small generated-code writer helpers and Props field parser.

package main

import "core:fmt"
import "core:os"
import "core:strings"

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


parse_const_string :: proc(text, name: string) -> (string, bool) {
	for raw_line in strings.split_lines(text) {
		line := strings.trim_space(raw_line)
		if !strings.has_prefix(line, name) do continue
		rest := strings.trim_space(line[len(name):])
		if !strings.has_prefix(rest, "::") do continue
		rest = strings.trim_space(rest[2:])
		if strings.has_prefix(rest, "=") do rest = strings.trim_space(rest[1:])
		if len(rest) < 2 || rest[0] != '"' do continue
		for end in 1..<len(rest) {
			if rest[end] == '"' do return strings.clone(rest[1:end], context.allocator), true
		}
	}
	return "", false
}

parse_const_int :: proc(text, name: string) -> (int, bool) {
	for raw_line in strings.split_lines(text) {
		line := strings.trim_space(raw_line)
		if !strings.has_prefix(line, name) do continue
		rest := strings.trim_space(line[len(name):])
		if !strings.has_prefix(rest, "::") do continue
		rest = strings.trim_space(rest[2:])
		if strings.has_prefix(rest, "=") do rest = strings.trim_space(rest[1:])
		if len(rest) == 0 do continue
		neg := false
		i := 0
		if rest[0] == '-' {
			neg = true
			i = 1
		}
		if i >= len(rest) do continue
		v := 0
		ok := true
		for ; i < len(rest); i += 1 {
			c := rest[i]
			if c < '0' || c > '9' {
				ok = false
				break
			}
			v = v * 10 + int(c - '0')
		}
		if ok {
			if neg do v = -v
			return v, true
		}
	}
	return 0, false
}
