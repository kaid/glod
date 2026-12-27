// Project build orchestration (Huginn project + Runes build).

package main

import sfc "../sfc"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

run_runes_build :: proc(runes_bin, src_dir, out_dir, extra_content, theme_path: string, safelist_paths := "", theme_packages := "") -> bool {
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
	if !run_cmd(cmd[:]) do return false
	if len(theme_packages) > 0 {
		pkg_out_dir := join_path(out_dir, "theme-packages")
		if !os.exists(pkg_out_dir) {
			if mkerr := os.make_directory_all(pkg_out_dir); mkerr != nil {
				fmt.eprintfln("huginc: cannot create %s: %v", pkg_out_dir, mkerr)
				return false
			}
		}
		for root in strings.split(theme_packages, ",", context.allocator) {
			dir := strings.trim_space(root)
			if len(dir) == 0 || !os.exists(dir) do continue
			entries, derr := os.read_all_directory_by_path(dir, context.allocator)
			if derr != nil do continue
			defer os.file_info_slice_delete(entries, context.allocator)
			slice.sort_by(entries, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
			for e in entries {
				if e.type != .Directory do continue
				in_css := join_path(e.fullpath, "theme.css")
				if !os.exists(in_css) do continue
				pcmd := make([dynamic]string, context.allocator)
				append(&pcmd, runes_bin, "build", "--content", src_dir)
				if len(extra_content) > 0 {
					for part in strings.split(extra_content, ",", context.allocator) {
						cdir := strings.trim_space(part)
						if len(cdir) > 0 do append(&pcmd, "--content", cdir)
					}
				}
				append(&pcmd, "--theme-package", "--theme", in_css, "--out", join_path(pkg_out_dir, strings.concatenate([]string{e.name, ".css"}, context.allocator)))
				okp := run_cmd(pcmd[:])
				delete(pcmd)
				if !okp do return false
				// Theme packages may ship their own client script next to theme.css.
				in_js := join_path(e.fullpath, "theme.js")
				if os.exists(in_js) {
					js_data, js_ok := expand_js_includes(in_js, context.allocator)
					if !js_ok do return false
					out_js := join_path(pkg_out_dir, strings.concatenate([]string{e.name, ".js"}, context.allocator))
					werr := os.write_entire_file(out_js, js_data)
					delete(js_data)
					if werr != nil {
						fmt.eprintfln("huginc: cannot write %s: %v", out_js, werr)
						return false
					}
				}
			}
		}
	}
	return true
}


// Stage dependency/extra assets declared in [assets] into gen/project-assets so
// the project generator embeds them like src/public files with their own URL.
stage_project_assets :: proc(cfg: Project_Config) -> bool {
	if cfg.asset_count == 0 do return true
	out_dir := path_under(cfg.dir, cfg.gen)
	base := join_path(out_dir, "project-assets")
	for i in 0..<cfg.asset_count {
		spec := cfg.assets[i]
		src := ""
		if colon := strings.index_byte(spec.source, ':'); colon > 0 {
			dep_name := spec.source[:colon]
			if root, ok := cfg.dep_roots[dep_name]; ok {
				src = path_under(root, spec.source[colon+1:])
			}
		}
		if len(src) == 0 do src = path_under(cfg.dir, spec.source)
		if !os.exists(src) {
			fmt.eprintfln("huginc: [assets] source does not exist for %s: %s", spec.url, src)
			return false
		}
		rel := strings.trim_left(spec.url, "/")
		dst := join_path(base, rel)
		parent := parent_dir_path(dst)
		if len(parent) > 0 && !os.exists(parent) {
			if mkerr := os.make_directory_all(parent); mkerr != nil {
				fmt.eprintfln("huginc: cannot create %s: %v", parent, mkerr)
				return false
			}
		}
		data: []u8
		if strings.has_suffix(strings.to_lower(src, context.temp_allocator), ".js") || strings.has_suffix(strings.to_lower(src, context.temp_allocator), ".mjs") {
			expanded, xok := expand_js_includes(src, context.allocator)
			if !xok do return false
			data = expanded
		} else {
			raw, rerr := os.read_entire_file(src, context.allocator)
			if rerr != nil {
				fmt.eprintfln("huginc: cannot read [assets] source %s: %v", src, rerr)
				return false
			}
			data = raw
		}
		defer delete(data, context.allocator)
		if werr := os.write_entire_file(dst, data); werr != nil {
			fmt.eprintfln("huginc: cannot write [assets] target %s: %v", dst, werr)
			return false
		}
	}
	return true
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
	if !stage_project_assets(cfg) do return false
	return build_project(src_dir, out_dir, out_bin, core_import, dom_import, driver_js_import, dev, sdk, cfg.collection, cfg.app_collection, app_dir, resolve_runes_bin(cfg), resolve_runes_content(cfg), resolve_path_list(cfg, cfg.component_paths), resolve_extra_collections(cfg), resolve_runes_theme(cfg), resolve_runes_safelist(cfg), resolve_path_list(cfg, cfg.runes_theme_packages), exts[:cfg.extension_count])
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
	Extension_Root :: struct { name, path: string }
	extension_roots := make([dynamic]Extension_Root, context.allocator)
	defer delete(extension_roots)
	dom_source_dir := ""
	app_collection := ""
	ci := extra_start
	for ci < len(args) {
		if args[ci] == "--components" && ci + 1 < len(args) {
			append(&component_dirs, args[ci + 1])
			ci += 2
		} else if args[ci] == "--app-collection" && ci + 1 < len(args) {
			app_collection = args[ci + 1]
			ci += 2
		} else if args[ci] == "--extension" && ci + 1 < len(args) {
			entry := args[ci + 1]
			if eq := strings.index_byte(entry, '='); eq > 0 && eq + 1 < len(entry) {
				append(&extension_roots, Extension_Root{name = entry[:eq], path = entry[eq + 1:]})
			}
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
	for root in extension_roots {
		if os.exists(root.path) {
			collect_sources(root.path, "", &sources, context.allocator, true, root.name)
		}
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
	theme_pkg_dir := join_path(out_dir, "theme-packages")
	project_assets_dir := join_path(out_dir, "project-assets")
	out_assets := join_path(out_dir, "assets")
	if os.exists(public_dir) || os.exists(theme_pkg_dir) || os.exists(project_assets_dir) {
		if !os.exists(out_assets) {
			if mkerr := os.make_directory_all(out_assets); mkerr != nil {
				fmt.eprintfln("huginc: cannot create %s: %v", out_assets, mkerr)
				return false
			}
		}
	}
	if os.exists(public_dir) {
		collect_public_assets(public_dir, out_assets, "", &assets, context.allocator)
	}
	if os.exists(theme_pkg_dir) {
		collect_public_assets(theme_pkg_dir, out_assets, "theme-packages", &assets, context.allocator)
	}
	if os.exists(project_assets_dir) {
		collect_public_assets(project_assets_dir, out_assets, "", &assets, context.allocator)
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
		is_plugin := len(src.extension_name) > 0
		is_layout := !src.is_external && base_nm == "layout"
		is_error := !src.is_external && base_nm == "error"
		is_route := !src.is_external && !strings.has_prefix(base_nm, "_") && !is_layout && !is_error
		local_base := strip_leading_underscore(base_nm)
		local_stem := is_route ? sanitize_stem(base_nm) : make_stem(local_base)
		stem := ""
		comp_name := ""
		if is_plugin {
			if len(local_stem) == 0 do local_stem = "component"
			ext_part := strings.concatenate([]string{"ext_", sanitize_stem(src.extension_name)}, context.allocator)
			rel_part := sanitize_stem(src.rel_dir)
			stem = ext_part
			if len(rel_part) > 0 do stem = strings.concatenate([]string{stem, "_", rel_part}, context.allocator)
			stem = strings.concatenate([]string{stem, "_", local_stem}, context.allocator)
			stem = safe_odin_stem(strip_leading_underscore(stem), context.allocator)
			comp_name = make_component_name(make_stem(local_base))
		} else {
			dir_prefix := src.is_external ? "" : sanitize_stem(src.rel_dir)
			// sanitize_stem on "blog/admin" gives "blog_admin"
			stem = len(dir_prefix) > 0 ? strings.concatenate([]string{dir_prefix, "_", local_stem}, context.allocator) : local_stem
			stem = strip_leading_underscore(stem)
			if len(stem) == 0 do stem = "component"
			display_stem := stem
			stem = safe_odin_stem(stem, context.allocator)
			comp_name = make_component_name(display_stem)
		}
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
			stem           = stem,
			name           = comp_name,
			file           = src.file,
			rel_dir        = src.rel_dir,
			is_route       = is_route,
			is_layout      = is_layout,
			is_error       = is_error,
			is_external    = src.is_external,
			route_path     = route_path,
			has_load       = false,
			extension_name = src.extension_name,
		})
	}

	for i in 0..<len(comps) {
		for j in i + 1..<len(comps) {
			if comps[i].stem == comps[j].stem {
				fmt.eprintfln("huginc: duplicate component %q (%s and %s)", comps[i].stem, comps[i].file, comps[j].file)
				return false
			}
			if len(comps[i].extension_name) > 0 || len(comps[j].extension_name) > 0 {
				if comps[i].name == comps[j].name {
					fmt.eprintfln("huginc: duplicate component name %q (%s and %s)", comps[i].name, comps[i].file, comps[j].file)
					return false
				}
			}
		}
	}

	if g_tree_shake {
		prune_unreachable_components(&comps)
	}

	for c, ci in comps {
		if text, xok := expand_hg_includes(c.file, context.allocator); xok {
			comps[ci].has_slot = strings.contains(text, "<slot")
			comps[ci].interactive = component_is_interactive(text)
			delete(text, context.allocator)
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
		src_text, xok := expand_hg_includes(c.file, context.allocator)
		if !xok do return false
		src_replaced := false
		if len(icon_hashed_url) > 0 && strings.contains(src_text, "/icons.svg") {
			replaced_text, _ := strings.replace_all(src_text, "/icons.svg", icon_hashed_url)
			delete(src_text, context.allocator)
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
				mc.has_theme_ok = strings.contains(src_text, "theme_ok :: proc") || strings.contains(src_text, "theme_ok::proc")
				if mc.is_external {
					if ts, tok := parse_const_string(src_text, "THEME_SLUG"); tok do mc.theme_slug = ts
					if tp, pok := parse_const_string(src_text, "THEME_PAGE"); pok do mc.theme_page = tp
				}
				if len(mc.extension_name) > 0 {
					if ps, pok := parse_const_string(src_text, "PLUGIN_SLOT"); pok do mc.plugin_slot = ps
					if pv, pok := parse_const_string(src_text, "PLUGIN_VIEW"); pok do mc.plugin_view = pv
					if pr, pok := parse_const_string(src_text, "PLUGIN_ROLE"); pok do mc.plugin_role = pr
					if pt, pok := parse_const_string(src_text, "PLUGIN_TITLE"); pok do mc.plugin_title = pt
					if pm, pok := parse_const_string(src_text, "PLUGIN_MODULE_RENDER"); pok do mc.plugin_module_render = pm
					if pb, pok := parse_const_string(src_text, "PLUGIN_BLOCK_RENDER"); pok do mc.plugin_block_render = pb
					if po, pok := parse_const_int(src_text, "PLUGIN_ORDER"); pok do mc.plugin_order = po
					target_count := 0
					if len(mc.plugin_slot) > 0 do target_count += 1
					if len(mc.plugin_view) > 0 do target_count += 1
					if len(mc.plugin_module_render) > 0 do target_count += 1
					if len(mc.plugin_block_render) > 0 do target_count += 1
					if target_count > 1 {
						fmt.eprintfln("huginc: %s: plugin SFC can declare only one of PLUGIN_SLOT / PLUGIN_VIEW / PLUGIN_MODULE_RENDER / PLUGIN_BLOCK_RENDER", c.file)
						return false
					}
					if mc.interactive {
						fmt.eprintfln("huginc: %s: plugin SFC must be SSR-only (use extension JS for client interactions)", c.file)
						return false
					}
					mc.interactive = false
				}
			}
		}
		compile_is_layout := c.is_layout
		if c.is_external {
			if tp, pok := parse_const_string(src_text, "THEME_PAGE"); pok && tp == "layout" {
				compile_is_layout = true
			}
		}
		plugin_mode := len(c.extension_name) > 0
		files, err := sfc.compile(src_text, sfc.Compile_Options{
			minify          = g_minify,
			component_name  = c.name,
			file_stem       = c.stem,
			package_name    = c.stem,
			core_import     = prefix_import(core_import),
			dom_import      = prefix_import(dom_import),
			driver_js_import = len(driver_js_import) > 0 ? prefix_import(driver_js_import) : "",
			children        = children[:],
			is_layout       = compile_is_layout,
			inline_static_children = plugin_mode ? true : !c.interactive,
			ssr_only        = plugin_mode ? true : !c.interactive,
		})
		delete(src_text, context.allocator)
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
	gen_project_app(out_dir, comps[:], endpoints[:], assets[:], core_import, dom_import, driver_js_import, dom_source_dir, app_collection)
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
	runes_theme_packages := "",
	extensions: []Extension_Spec = nil,
) -> bool {
	if len(runes_bin) > 0 {
		if !run_runes_build(runes_bin, src_dir, out_dir, runes_content, runes_theme, runes_safelist, runes_theme_packages) do return false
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
	for ext in extensions {
		if len(ext.name) > 0 && len(ext.path) > 0 {
			append(&p_args, "--extension")
			append(&p_args, strings.concatenate([]string{ext.name, "=", ext.path}, context.allocator))
		}
	}
	if len(app_collection) > 0 {
		append(&p_args, "--app-collection")
		append(&p_args, app_collection)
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

