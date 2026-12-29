// Generates the SSR app package: routes, static assets, middleware, hydration.

package main

import minify "../minify"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

gen_project_app :: proc(out_dir: string, comps: []Project_Comp, endpoints: []Project_Endpoint, assets: []Project_Asset, core_import: string, dom_import: string, driver_js_import: string, dom_source_dir := "", app_collection := "") {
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
	if js_data, js_ok := expand_js_includes(js_source_path, context.allocator); !js_ok {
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
	has_plugin_ext := false
	for c in comps {
		if len(c.plugin_slot) > 0 || len(c.plugin_view) > 0 || len(c.plugin_module_render) > 0 || len(c.plugin_block_render) > 0 do has_plugin_ext = true
	}
	if has_plugin_ext {
		ext_import := len(app_collection) > 0 ? strings.concatenate([]string{app_collection, ":ext"}, context.allocator) : "muninn:ext"
		strings.write_string(&ssr, "\nimport ext ")
		write_odin_string(&ssr, ext_import)
	}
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
	for c in comps {
		if !c.is_route do continue
		strings.write_string(&ssr, "@(private=\"file\")\n_route_styles_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, " :: proc() -> string {\n\tb := strings.builder_make()\n")
		if has_runes {
			strings.write_string(&ssr, "\tstrings.write_string(&b, \"@layer huginn.sfc {\")\n")
		}
		for x in comps {
			use := (x.is_external && len(x.theme_slug) == 0) || x.file == c.file || (x.is_layout && dir_is_ancestor(x.rel_dir, c.rel_dir))
			if !use do continue
			strings.write_string(&ssr, "\tstrings.write_string(&b, c_")
			strings.write_string(&ssr, x.stem)
			strings.write_string(&ssr, ".style_")
			strings.write_string(&ssr, x.name)
			strings.write_string(&ssr, "())\n")
		}
		if has_runes {
			strings.write_string(&ssr, "\tstrings.write_string(&b, \"}\")\n")
		}
		strings.write_string(&ssr, "\treturn strings.to_string(b)\n}\n\n")
	}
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
		strings.write_string(&ssr, ", strings.to_string(island))\n\t\t\tst.chunk = transmute([]u8)_script\n\t\t} else {\n\t\t\tst.chunk = transmute([]u8)strings.to_string(island)\n\t\t}\n\t\tst.pos = 0\n\t\tst.step = 1\n\t}\n\tif st.step == 1 {\n\t\tif st.pos < len(st.chunk) {\n\t\t\tend := st.pos + 262144\n\t\t\tif end > len(st.chunk) do end = len(st.chunk)\n\t\t\tchunk = st.chunk[st.pos:end]\n\t\t\tst.pos = end\n\t\t\treturn chunk, false, false\n\t\t}\n\t\tst.step = 2\n\t}\n\tif st.step == 2 {\n\t\tst.step = 3\n\t\treturn transmute([]u8)st.suffix, true, false\n\t}\n\treturn nil, true, false\n}\n\n")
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
			strings.write_string(&ssr, "\t\t\tstrings.write_string(&html, \"<style data-huginn-styles>\")\n")
			strings.write_string(&ssr, "\t\t\tstrings.write_string(&html, _route_styles_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, "())\n")
			strings.write_string(&ssr, "\t\t\tstrings.write_string(&html, \"</style>\")\n")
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
			strings.write_string(&ssr, "\t\t\tstrings.write_string(&html, \"<style data-huginn-styles>\")\n")
			strings.write_string(&ssr, "\t\t\tstrings.write_string(&html, _route_styles_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, "())\n")
			strings.write_string(&ssr, "\t\t\tstrings.write_string(&html, \"</style>\")\n")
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
		strings.write_string(&ssr, "\tstrings.write_string(&html, _route_styles_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, "())\n")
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
	// Theme page components: generate typed SSR adapters and register them with
	// the server-side theme component registry.
	for c in comps {
		if len(c.theme_slug) == 0 || len(c.theme_page) == 0 do continue
		strings.write_string(&ssr, "\n@(private=\"file\")\n_theme_render_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, " :: proc(req: ^server.Request, params: []hg.Param, ")
		if c.theme_page == "layout" {
			strings.write_string(&ssr, "content_html: string, ")
		}
		strings.write_string(&ssr, "out: ^strings.Builder) -> (res: server.Theme_Render_Result, ok: bool) {\n")
		strings.write_string(&ssr, "\tenv := hg.get_env()\n\tscope := env.current_scope\n")
		strings.write_string(&ssr, "\tlreq := hg.Load_Request{path = req.path, params = params, query = req.query, locals = req.locals}\n")
		strings.write_string(&ssr, "\tload_span := telemetry.begin_child_named(\"theme.load\")\n")
		if c.has_load {
			strings.write_string(&ssr, "\tprops, lerr := c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".load(&lreq)\n\tif len(lerr) > 0 { telemetry.span_end(load_span); return res, false }\n")
		} else {
			strings.write_string(&ssr, "\t_ = lreq\n\tprops := c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".Props{}\n")
		}
		if c.has_theme_ok {
			strings.write_string(&ssr, "\tif !c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".theme_ok(props) { telemetry.span_end(load_span); return res, false }\n")
		}
		strings.write_string(&ssr, "\ttelemetry.span_end(load_span)\n")
		strings.write_string(&ssr, "\tsetup_span := telemetry.begin_child_named(\"theme.setup\")\n")
		strings.write_string(&ssr, "\tctx := new(c_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ".State, hg.allocator(scope))\n\tc_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ".setup(ctx, props)\n\ttelemetry.span_end(setup_span)\n")
		if c.has_page_head {
			strings.write_string(&ssr, "\tpage_meta := c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".page_head(ctx)\n\tres.title = page_meta.title\n\tres.description = page_meta.description\n\tres.canonical = page_meta.canonical\n\tres.image = page_meta.image\n")
		} else if c.has_title {
			strings.write_string(&ssr, "\tres.title = c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".head_title(ctx)\n")
		}
		strings.write_string(&ssr, "\tssr_span := telemetry.begin_child_named(\"theme.ssr\")\n")
		strings.write_string(&ssr, "\tw := hg.writer_init()\n\t_ = hg.encode_typed(&w, &props)\n\tinner := strings.builder_make()\n\tc_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ".ssr_")
		strings.write_string(&ssr, c.name)
		strings.write_string(&ssr, "(&inner, ctx")
		if c.theme_page == "layout" {
			strings.write_string(&ssr, ", content_html")
		}
		strings.write_string(&ssr, ")\n")
		if c.theme_page == "layout" {
			strings.write_string(&ssr, "\tserver.render_layout_island(out, ")
			write_odin_string(&ssr, c.name)
			strings.write_string(&ssr, ", hg.writer_bytes(&w), strings.to_string(inner))")
		} else {
			strings.write_string(&ssr, "\tserver.render_route_island(out, ")
			write_odin_string(&ssr, c.name)
			strings.write_string(&ssr, ", hg.writer_bytes(&w), strings.to_string(inner))")
		}
		strings.write_string(&ssr, "\n\ttelemetry.span_end(ssr_span)\n\treturn res, true\n}\n")
		strings.write_string(&ssr, "\n@(private=\"file\")\n_theme_style_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, " :: proc() -> string { return c_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ".style_")
		strings.write_string(&ssr, c.name)
		strings.write_string(&ssr, "() }\n")
	}
	// Plugin extension SFC adapters: theme slots and workspace views.
	for c in comps {
		if len(c.plugin_slot) == 0 && len(c.plugin_view) == 0 && len(c.plugin_module_render) == 0 && len(c.plugin_block_render) == 0 do continue
		if len(c.plugin_slot) > 0 {
			strings.write_string(&ssr, "\n@(private=\"file\")\n_plugin_slot_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, " :: proc(ctx: ^ext.Theme_Slot_Context) -> ext.Render_Result {\n")
			strings.write_string(&ssr, "\tlocals := make(map[string]string)\n\tdefer delete(locals)\n")
			strings.write_string(&ssr, "\tlocals[\"path\"] = ctx.path\n\tlocals[\"query\"] = ctx.query\n\tlocals[\"page_kind\"] = ctx.page_kind\n\tlocals[\"slot\"] = ctx.slot\n\tlocals[\"role\"] = ctx.role\n\tlocals[\"theme_slug\"] = ctx.theme_slug\n")
			strings.write_string(&ssr, "\tlocals[\"story_id\"] = fmt.tprintf(\"%d\", ctx.story_id)\n\tlocals[\"user_id\"] = fmt.tprintf(\"%d\", ctx.user_id)\n\tlocals[\"uid\"] = locals[\"user_id\"]\n")
			strings.write_string(&ssr, "\tlreq := hg.Load_Request{path = ctx.path, query = ctx.query, locals = locals}\n")
			if c.has_load {
				strings.write_string(&ssr, "\tprops, lerr := c_")
				strings.write_string(&ssr, c.stem)
				strings.write_string(&ssr, ".load(&lreq)\n\tif len(lerr) > 0 do return ext.Render_Result{}\n")
			} else {
				strings.write_string(&ssr, "\t_ = lreq\n\tprops := c_")
				strings.write_string(&ssr, c.stem)
				strings.write_string(&ssr, ".Props{}\n")
			}
			strings.write_string(&ssr, "\tenv := hg.get_env()\n\tscope := env.current_scope\n\tst := new(c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".State, hg.allocator(scope))\n\tc_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".setup(st, props)\n\tinner := strings.builder_make()\n\tc_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".ssr_")
			strings.write_string(&ssr, c.name)
			strings.write_string(&ssr, "(&inner, st)\n\tout := strings.builder_make()\n\tstyle := c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".style_")
			strings.write_string(&ssr, c.name)
			strings.write_string(&ssr, "()\n\tif len(style) > 0 {\n\t\tstrings.write_string(&out, \"<style>\")\n\t\tstrings.write_string(&out, style)\n\t\tstrings.write_string(&out, \"</style>\")\n\t}\n\tstrings.write_string(&out, strings.to_string(inner))\n\treturn ext.Render_Result{html = strings.to_string(out)}\n}\n")
		}
		if len(c.plugin_module_render) > 0 {
			strings.write_string(&ssr, "\n@(private=\"file\")\n_plugin_module_render_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, " :: proc(ctx: ^ext.Render_Context, data_json: string) -> ext.Render_Result {\n")
			strings.write_string(&ssr, "\tlocals := make(map[string]string)\n\tdefer delete(locals)\n")
			strings.write_string(&ssr, "\tlocals[\"story_id\"] = fmt.tprintf(\"%d\", ctx.story_id)\n\tlocals[\"story_title\"] = ctx.story_title\n\tlocals[\"module_id\"] = ctx.module_id\n\tlocals[\"module_type\"] = ctx.module_type\n\tlocals[\"host\"] = ctx.host\n\tlocals[\"placement\"] = ctx.placement\n\tlocals[\"data_json\"] = data_json\n")
			strings.write_string(&ssr, "\tlreq := hg.Load_Request{locals = locals}\n")
			if c.has_load {
				strings.write_string(&ssr, "\tprops, lerr := c_")
				strings.write_string(&ssr, c.stem)
				strings.write_string(&ssr, ".load(&lreq)\n\tif len(lerr) > 0 do return ext.Render_Result{}\n")
			} else {
				strings.write_string(&ssr, "\t_ = lreq\n\tprops := c_")
				strings.write_string(&ssr, c.stem)
				strings.write_string(&ssr, ".Props{}\n")
			}
			strings.write_string(&ssr, "\tenv := hg.get_env()\n\tscope := env.current_scope\n\tst := new(c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".State, hg.allocator(scope))\n\tc_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".setup(st, props)\n\tinner := strings.builder_make()\n\tc_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".ssr_")
			strings.write_string(&ssr, c.name)
			strings.write_string(&ssr, "(&inner, st)\n\tout := strings.builder_make()\n\tstyle := c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".style_")
			strings.write_string(&ssr, c.name)
			strings.write_string(&ssr, "()\n\tif len(style) > 0 {\n\t\tstrings.write_string(&out, \"<style>\")\n\t\tstrings.write_string(&out, style)\n\t\tstrings.write_string(&out, \"</style>\")\n\t}\n\tstrings.write_string(&out, strings.to_string(inner))\n\treturn ext.Render_Result{html = strings.to_string(out)}\n}\n")
		}
		if len(c.plugin_block_render) > 0 {
			strings.write_string(&ssr, "\n@(private=\"file\")\n_plugin_block_render_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, " :: proc(ctx: ^ext.Content_Block_Context, data_json: string) -> ext.Render_Result {\n")
			strings.write_string(&ssr, "\tlocals := make(map[string]string)\n\tdefer delete(locals)\n")
			strings.write_string(&ssr, "\tlocals[\"story_id\"] = fmt.tprintf(\"%d\", ctx.story_id)\n\tlocals[\"block_id\"] = ctx.block_id\n\tlocals[\"block_type\"] = ctx.block_type\n\tlocals[\"data_json\"] = data_json\n")
			strings.write_string(&ssr, "\tlreq := hg.Load_Request{locals = locals}\n")
			if c.has_load {
				strings.write_string(&ssr, "\tprops, lerr := c_")
				strings.write_string(&ssr, c.stem)
				strings.write_string(&ssr, ".load(&lreq)\n\tif len(lerr) > 0 do return ext.Render_Result{}\n")
			} else {
				strings.write_string(&ssr, "\t_ = lreq\n\tprops := c_")
				strings.write_string(&ssr, c.stem)
				strings.write_string(&ssr, ".Props{}\n")
			}
			strings.write_string(&ssr, "\tenv := hg.get_env()\n\tscope := env.current_scope\n\tst := new(c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".State, hg.allocator(scope))\n\tc_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".setup(st, props)\n\tinner := strings.builder_make()\n\tc_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".ssr_")
			strings.write_string(&ssr, c.name)
			strings.write_string(&ssr, "(&inner, st)\n\tout := strings.builder_make()\n\tstyle := c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".style_")
			strings.write_string(&ssr, c.name)
			strings.write_string(&ssr, "()\n\tif len(style) > 0 {\n\t\tstrings.write_string(&out, \"<style>\")\n\t\tstrings.write_string(&out, style)\n\t\tstrings.write_string(&out, \"</style>\")\n\t}\n\tstrings.write_string(&out, strings.to_string(inner))\n\treturn ext.Render_Result{html = strings.to_string(out)}\n}\n")
		}
		if len(c.plugin_view) > 0 {
			title := len(c.plugin_title) > 0 ? c.plugin_title : c.plugin_view
			strings.write_string(&ssr, "\n@(private=\"file\")\n_plugin_view_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, " :: proc(req: ^server.Request, user_id: i64, role: string) -> (body: string, title: string) {\n")
			strings.write_string(&ssr, "\tlocals := make(map[string]string)\n\tdefer delete(locals)\n")
			strings.write_string(&ssr, "\tlocals[\"path\"] = req.path\n\tlocals[\"query\"] = req.query\n\tlocals[\"role\"] = role\n\tlocals[\"user_id\"] = fmt.tprintf(\"%d\", user_id)\n\tlocals[\"uid\"] = locals[\"user_id\"]\n")
			strings.write_string(&ssr, "\tlreq := hg.Load_Request{path = req.path, query = req.query, locals = locals}\n")
			if c.has_load {
				strings.write_string(&ssr, "\tprops, lerr := c_")
				strings.write_string(&ssr, c.stem)
				strings.write_string(&ssr, ".load(&lreq)\n\tif len(lerr) > 0 do return lerr, ")
				write_odin_string(&ssr, title)
				strings.write_string(&ssr, "\n")
			} else {
				strings.write_string(&ssr, "\t_ = lreq\n\tprops := c_")
				strings.write_string(&ssr, c.stem)
				strings.write_string(&ssr, ".Props{}\n")
			}
			strings.write_string(&ssr, "\tenv := hg.get_env()\n\tscope := env.current_scope\n\tst := new(c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".State, hg.allocator(scope))\n\tc_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".setup(st, props)\n\tinner := strings.builder_make()\n\tc_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".ssr_")
			strings.write_string(&ssr, c.name)
			strings.write_string(&ssr, "(&inner, st)\n\tout := strings.builder_make()\n\tstyle := c_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ".style_")
			strings.write_string(&ssr, c.name)
			strings.write_string(&ssr, "()\n\tif len(style) > 0 {\n\t\tstrings.write_string(&out, \"<style>\")\n\t\tstrings.write_string(&out, style)\n\t\tstrings.write_string(&out, \"</style>\")\n\t}\n\tstrings.write_string(&out, strings.to_string(inner))\n\treturn strings.to_string(out), ")
			write_odin_string(&ssr, title)
			strings.write_string(&ssr, "\n}\n")
		}
	}
	strings.write_string(&ssr, "\n@(private=\"file\")\n_register_plugin_components :: proc() {\n")
	for c in comps {
		if len(c.plugin_slot) > 0 {
			slots := strings.split(c.plugin_slot, ",", context.allocator)
			for slot_raw, si in slots {
				slot_name := strings.trim_space(slot_raw)
				if len(slot_name) == 0 do continue
				slot_id := strings.concatenate([]string{"ext_sfc_", c.stem}, context.allocator)
				if len(slots) > 1 do slot_id = fmt.tprintf("%s_%d", slot_id, si)
				strings.write_string(&ssr, "\text.register_theme_slot(ext.Theme_Slot_Def{id = ")
				write_odin_string(&ssr, slot_id)
				strings.write_string(&ssr, ", slot = ")
				write_odin_string(&ssr, slot_name)
				strings.write_string(&ssr, ", order = ")
				strings.write_string(&ssr, fmt.tprintf("%d", c.plugin_order))
				strings.write_string(&ssr, ", run = _plugin_slot_")
				strings.write_string(&ssr, c.stem)
				strings.write_string(&ssr, "})\n")
			}
		}
		if len(c.plugin_view) > 0 {
			role := len(c.plugin_role) > 0 ? c.plugin_role : "any"
			strings.write_string(&ssr, "\text.register_workspace_view(ext.Workspace_View_Def{id = ")
			write_odin_string(&ssr, c.plugin_view)
			strings.write_string(&ssr, ", role = ")
			write_odin_string(&ssr, role)
			strings.write_string(&ssr, ", run = _plugin_view_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, "})\n")
		}
		if len(c.plugin_module_render) > 0 {
			strings.write_string(&ssr, "\text.register_module_renderer(")
			write_odin_string(&ssr, c.plugin_module_render)
			strings.write_string(&ssr, ", _plugin_module_render_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ")\n")
		}
		if len(c.plugin_block_render) > 0 {
			strings.write_string(&ssr, "\text.register_content_block_renderer(")
			write_odin_string(&ssr, c.plugin_block_render)
			strings.write_string(&ssr, ", _plugin_block_render_")
			strings.write_string(&ssr, c.stem)
			strings.write_string(&ssr, ")\n")
		}
	}
	strings.write_string(&ssr, "}\n")
	strings.write_string(&ssr, "\n@(private=\"file\")\n_register_theme_components :: proc() {\n")
	for c in comps {
		if len(c.theme_slug) == 0 || len(c.theme_page) == 0 do continue
		strings.write_string(&ssr, "\tserver.theme_component_register(server.Theme_Component_Def{slug = ")
		write_odin_string(&ssr, c.theme_slug)
		strings.write_string(&ssr, ", page = ")
		write_odin_string(&ssr, c.theme_page)
		strings.write_string(&ssr, ", name = ")
		write_odin_string(&ssr, c.name)
		strings.write_string(&ssr, ", interactive = ")
		strings.write_string(&ssr, c.interactive ? "true" : "false")
		if c.theme_page == "layout" {
			strings.write_string(&ssr, ", is_layout = true, render_layout = _theme_render_")
		} else {
			strings.write_string(&ssr, ", render = _theme_render_")
		}
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, ", style = _theme_style_")
		strings.write_string(&ssr, c.stem)
		strings.write_string(&ssr, "})\n")
	}
	strings.write_string(&ssr, "}\n")
	strings.write_string(&ssr, "\n@(private=\"file\")\n_register_static_assets :: proc() {\n\t_ensure_static_etags()\n\t_, _ = _get_js_raw()\n\t_, _ = _get_runes_css_raw()\n\tserver.asset_register(\"/huginn.js\", _JS_VERSION)\n\tserver.asset_register(\"/app.wasm\", _wasm_v)\n\tserver.asset_register(\"/runes.css\", _RUNES_CSS_VERSION)\n")
	for a, i in assets {
		strings.write_string(&ssr, "\tserver.asset_register(")
		write_odin_string(&ssr, a.url)
		strings.write_string(&ssr, ", _asset_version_")
		strings.write_string(&ssr, fmt.tprintf("%d", i))
		strings.write_string(&ssr, ")\n")
		strings.write_string(&ssr, "\tserver.asset_register_content(")
		write_odin_string(&ssr, a.url)
		strings.write_string(&ssr, ", proc() -> (data: []u8, ok: bool) {\n")
		if a.compressible {
			strings.write_string(&ssr, "\t\traw, gok := server.gunzip_bytes(_asset_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, ", context.allocator)\n\t\tif !gok do return nil, false\n\t\treturn raw, true\n")
		} else {
			strings.write_string(&ssr, "\t\treturn _asset_")
			strings.write_string(&ssr, fmt.tprintf("%d", i))
			strings.write_string(&ssr, ", true\n")
		}
		strings.write_string(&ssr, "\t})\n")
	}
	strings.write_string(&ssr, "}\n")
	strings.write_string(&ssr, `_http_redirect_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	_ = user
	host := "exound.com"
	if h, ok := server.header_get(req.headers, "Host"); ok && len(strings.trim_space(h)) > 0 do host = strings.trim_space(h)
	target := req.target
	if len(target) == 0 do target = "/"
	server.respond_redirect(res, fmt.tprintf("https://%s%s", host, target), 301)
}

app_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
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
	_extensions_register()
	_register_plugin_components()
	_register_theme_components()
	_register_static_assets()
	if len(os.args) > 1 && server.cli_run(os.args) do return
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
	adapter: server_native.Native_Adapter
	server_native.native_adapter_init(&adapter, net.Endpoint{address = host, port = port}, app_handler, rawptr(&app), context.allocator, compress = !HUGINN_DEV)
	defer server_native.native_adapter_destroy(&adapter)
	tls_on := false
	tls_cert := strings.trim_space(os.get_env("HUGINN_TLS_CERT", context.allocator))
	tls_key := strings.trim_space(os.get_env("HUGINN_TLS_KEY", context.allocator))
	if len(tls_cert) > 0 && len(tls_key) > 0 {
		if server_native.native_tls_enable(&adapter, tls_cert, tls_key) {
			tls_on = true
		} else {
			fmt.eprintln("Huginn: TLS enabled via HUGINN_TLS_CERT/HUGINN_TLS_KEY but certificate could not be loaded")
			os.exit(1)
		}
	}
	redirect_adapter: server_native.Native_Adapter
	if tls_on {
		http_port := 0
		if env_http := strings.trim_space(os.get_env("HUGINN_HTTP_PORT", context.allocator)); len(env_http) > 0 do http_port = parse_port(env_http)
		if http_port > 0 && http_port != port {
			server_native.native_adapter_init(&redirect_adapter, net.Endpoint{address = host, port = http_port}, _http_redirect_handler, nil, context.allocator, compress = false)
			if server_native.native_adapter_start_thread(&redirect_adapter) {
				fmt.printfln("Huginn redirect: http://%s:%d/ -> https://%s:%d/", host_text, http_port, host_text, port)
			} else {
				fmt.eprintfln("Huginn: could not start HTTP redirect listener on port %d", http_port)
				server_native.native_adapter_destroy(&redirect_adapter)
			}
		}
	}
	scheme := tls_on ? "https" : "http"
	fmt.printfln("Huginn app: %s://%s:%d/", scheme, host_text, port)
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

