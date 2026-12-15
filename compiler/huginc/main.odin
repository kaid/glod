// huginc — Huginn SFC compiler CLI (MVP)
//
//   huginc <input.hg> <out_dir> <package_name> <core_import> <dom_import> [driver_js_import]
//
// Example (from repo root):
//   odin run compiler/huginc -file -- examples/sfc_counter/counter.hg \
//       examples/sfc_counter/gen components ../../../core ../../../dom ../../../drivers/js
package main

import "core:fmt"
import "core:os"
import "core:strings"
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

main :: proc() {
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
