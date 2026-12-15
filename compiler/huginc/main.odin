// huginc — Huginn SFC compiler CLI (MVP)
//
//   huginc <input.hg> <out_dir> <package_name> <core_import> <dom_import> [driver_js_import]
//   huginc project <src_dir> <out_dir> <core_import> <dom_import> [driver_js_import]
//
// Example (from repo root):
//   odin run compiler/huginc -file -- examples/sfc_counter/counter.hg \
//       examples/sfc_counter/gen components ../../../core ../../../dom ../../../drivers/js
//   odin run compiler/huginc -file -- project examples/sfc_compose/components \
//       examples/sfc_compose/gen ../../../core ../../../dom ../../../drivers/js
package main

import "core:fmt"
import "core:os"
import "core:slice"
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

Project_Comp :: struct {
	stem:   string,
	name:   string,
	file:   string,
}

run_project :: proc(args: []string) {
	if len(args) < 6 || len(args) > 7 {
		fmt.eprintln("usage: huginc project <src_dir> <out_dir> <core_import> <dom_import> [driver_js_import]")
		os.exit(1)
	}
	src_dir := args[2]
	out_dir := args[3]
	core_import := args[4]
	dom_import := args[5]
	driver_js_import := ""
	if len(args) >= 7 do driver_js_import = args[6]

	entries, derr := os.read_all_directory_by_path(src_dir, context.allocator)
	if derr != nil {
		fmt.eprintfln("huginc: cannot read %s: %v", src_dir, derr)
		os.exit(1)
	}
	defer os.file_info_slice_delete(entries, context.allocator)

	names := make([dynamic]string, context.allocator)
	defer delete(names)
	for e in entries {
		if strings.has_suffix(e.name, ".hg") do append(&names, e.name)
	}
	slice.sort(names[:])
	if len(names) == 0 {
		fmt.eprintfln("huginc: no .hg files in %s", src_dir)
		os.exit(1)
	}

	comps := make([dynamic]Project_Comp, context.allocator)
	defer delete(comps)
	for name in names {
		stem := make_stem(strip_hg(name))
		append(&comps, Project_Comp{
			stem = stem,
			name = make_component_name(stem),
			file = join_path(src_dir, name),
		})
	}

	for c in comps {
		children := make([dynamic]sfc.Child_Descriptor, context.allocator)
		for other in comps {
			if other.stem == c.stem do continue
			append(&children, sfc.Child_Descriptor{
				tag         = other.name,
				alias       = other.stem,
				import_path = strings.concatenate([]string{"../", other.stem}, context.allocator),
			})
		}
		src, rerr := os.read_entire_file(c.file, context.allocator)
		if rerr != nil {
			fmt.eprintfln("huginc: cannot read %s: %v", c.file, rerr)
			os.exit(1)
		}
		files, err := sfc.compile(string(src), sfc.Compile_Options{
			component_name  = c.name,
			file_stem       = c.stem,
			package_name    = c.stem,
			core_import     = strings.concatenate([]string{"../", core_import}, context.allocator),
			dom_import      = strings.concatenate([]string{"../", dom_import}, context.allocator),
			driver_js_import = len(driver_js_import) > 0 ? strings.concatenate([]string{"../", driver_js_import}, context.allocator) : "",
			children        = children[:],
		})
		delete(src)
		for ch in children do delete(ch.import_path)
		delete(children)
		if len(err) > 0 {
			fmt.eprintfln("huginc: %s: %s", c.file, err)
			os.exit(1)
		}
		pkg_dir := join_path(out_dir, c.stem)
		if !os.exists(pkg_dir) {
			if mkerr := os.make_directory_all(pkg_dir); mkerr != nil {
				fmt.eprintfln("huginc: cannot create %s: %v", pkg_dir, mkerr)
				os.exit(1)
			}
		}
		for f in files {
			path := join_path(pkg_dir, f.name)
			if werr := os.write_entire_file(path, f.content); werr != nil {
				fmt.eprintfln("huginc: cannot write %s: %v", path, werr)
				os.exit(1)
			}
			fmt.println("generated", path)
			delete(f.name)
			delete(f.content)
		}
		delete(files)
	}
}

main :: proc() {
	if len(os.args) >= 2 && os.args[1] == "project" {
		run_project(os.args)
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
