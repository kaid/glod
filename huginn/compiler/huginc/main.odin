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

import sfc "../sfc"
import "core:fmt"
import "core:os"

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
