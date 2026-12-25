// Dev watch loop, source fingerprinting, and server restart.

package main

import sfc "../sfc"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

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
				expanded, xok := expand_hg_includes(e.fullpath, context.allocator)
				text := xok ? expanded : string(data)
				if xok do defer delete(expanded, context.allocator)
				comp, serr := sfc.split_component(text)
				if len(serr) == 0 {
					fp.code = fnv_mix(fp.code, transmute([]u8)e.name)
					fp.code = fnv_mix(fp.code, transmute([]u8)comp.script)
					fp.code = fnv_mix(fp.code, transmute([]u8)comp.template)
					fp.css = fnv_mix(fp.css, transmute([]u8)e.name)
					fp.css = fnv_mix(fp.css, transmute([]u8)comp.style)
				} else {
					fp.code = fnv_mix(fp.code, transmute([]u8)e.name)
					fp.code = fnv_mix(fp.code, transmute([]u8)text)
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
	src_dir, out_dir, out_bin, port, core_import, dom_import, driver_js_import, sdk_dir, collection_name, app_collection, app_dir, runes_bin, runes_content, component_paths, extra_collections, runes_theme: string, runes_safelist := "", runes_theme_packages := "", extensions: []Extension_Spec = nil,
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
	if !build_project(src_dir, out_dir, out_bin, core_import, dom_import, driver_js_import, true, sdk_dir, collection_name, app_collection, app_dir, runes_bin, runes_content, component_paths, extra_collections, runes_theme, runes_safelist, runes_theme_packages, extensions) {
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
		if !build_project(src_dir, out_dir, out_bin, core_import, dom_import, driver_js_import, true, sdk_dir, collection_name, app_collection, app_dir, runes_bin, runes_content, component_paths, extra_collections, runes_theme, runes_safelist, runes_theme_packages, extensions) {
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
		if !stage_project_assets(cfg) do os.exit(1)
		run_dev_loop(src_dir, out_dir, out_bin, fmt.aprintf("%d", port), core_import, dom_import, driver_js_import, sdk, cfg.collection, cfg.app_collection, app_dir, resolve_runes_bin(cfg), resolve_runes_content(cfg), resolve_path_list(cfg, cfg.component_paths), resolve_extra_collections(cfg), resolve_runes_theme(cfg), resolve_runes_safelist(cfg), resolve_path_list(cfg, cfg.runes_theme_packages), cfg.extensions[:cfg.extension_count])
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

