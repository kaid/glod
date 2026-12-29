#+build !js
package app

import "core:fmt"
import "core:strings"
import telemetry "huginn:telemetry"
import server "huginn:server"
import hg "huginn:core"
import ext "../ext"

theme_asset_map_js :: proc() -> string {
	b := strings.builder_make()
	strings.write_string(&b, "<script>window.__HUGINN_ASSETS={")
	paths := [?]string{"/admin-stories.js", "/analytics-ui.js", "/analytics.js", "/andvari.js", "/bootstrap.js", "/branding.js", "/editor.js", "/icons.svg", "/interactions.js", "/media.js", "/presence-list.js", "/presence.js", "/setup.js"}
	for p, i in paths {
		if i > 0 do strings.write_byte(&b, ',')
		strings.write_byte(&b, '"')
		strings.write_string(&b, p)
		strings.write_string(&b, "\":\"")
		strings.write_string(&b, asset_url(p))
		strings.write_byte(&b, '"')
	}
	strings.write_string(&b, "};</script>")
	return strings.to_string(b)
}

theme_component_lookup_effective :: proc(slug, page: string) -> (server.Theme_Component_Def, bool) {
	current := slug
	for depth in 0..<8 {
		if def, ok := server.theme_component_lookup(current, page); ok do return def, true
		cache := theme_runtime_get(current)
		parent := strings.trim_space(cache.manifest.extends)
		if len(parent) == 0 || parent == current do break
		current = parent
	}
	return {}, false
}

theme_script_tags :: proc(slug: string) -> string {
	scripts := strings.builder_make()
	strings.write_string(&scripts, `<script src="`)
	strings.write_string(&scripts, asset_url("/andvari.js"))
	strings.write_string(&scripts, `"></script><script src="`)
	strings.write_string(&scripts, asset_url("/bootstrap.js"))
	strings.write_string(&scripts, `"></script><script src="`)
	strings.write_string(&scripts, asset_url("/huginn.js"))
	strings.write_string(&scripts, `"></script><script>Huginn.load("`)
	strings.write_string(&scripts, asset_url("/app.wasm"))
	strings.write_string(&scripts, `",{interactive:`)
	strings.write_string(&scripts, server.theme_component_interactive_json(slug))
	strings.write_string(&scripts, `});</script>`)
	if analytics_enabled() {
		strings.write_string(&scripts, `<script src="`)
		strings.write_string(&scripts, asset_url("/analytics.js"))
		strings.write_string(&scripts, `" defer></script>`)
	}
	if tscript := theme_script_url(slug); len(tscript) > 0 {
		strings.write_string(&scripts, `<script src="`)
		strings.write_string(&scripts, html_escape_text(tscript))
		strings.write_string(&scripts, `" defer></script>`)
	}
	for def in ext.list_theme_scripts() {
		src := asset_url(def.src)
		if len(src) == 0 do continue
		strings.write_string(&scripts, `<script src="`)
		strings.write_string(&scripts, html_escape_text(src))
		strings.write_string(&scripts, `"></script>`)
	}
	return strings.to_string(scripts)
}

// Render a theme route entirely through compile-time SFC page/layout components.
theme_render_html :: proc(req: ^server.Request, res: ^server.Response, slug, page_frag: string, title_arg, desc_arg, canonical_arg: string, params: []hg.Param = nil) -> bool {
	title := title_arg
	desc := desc_arg
	canonical := canonical_arg
	span := telemetry.begin_child_named("theme.render")
	defer telemetry.span_end(span)
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 do return false
	page_def, has_page := theme_component_lookup_effective(slug, page_frag)
	if !has_page || page_def.is_layout || page_def.render == nil do return false
	route_island := strings.builder_make()
	page_render_span := telemetry.begin_child_named("theme.page")
	pres, pok := page_def.render(req, params, &route_island)
	telemetry.span_end(page_render_span)
	if !pok do return false
	if len(pres.title) > 0 do title = pres.title
	if len(pres.description) > 0 do desc = pres.description
	if len(pres.canonical) > 0 do canonical = pres.canonical
	sfc_style := server.theme_component_style(page_def)
	layout_def, has_layout := theme_component_lookup_effective(slug, "layout")
	if !has_layout || !layout_def.is_layout || layout_def.render_layout == nil do return false
	layout_name := layout_def.name
	layout_island := strings.builder_make()
	layout_render_span := telemetry.begin_child_named("theme.layout")
	lres, lok := layout_def.render_layout(req, params, strings.to_string(route_island), &layout_island)
	telemetry.span_end(layout_render_span)
	if !lok do return false
	if len(lres.title) > 0 && len(title_arg) == 0 do title = lres.title
	if len(lres.description) > 0 && len(desc_arg) == 0 do desc = lres.description
	if len(lres.canonical) > 0 && len(canonical_arg) == 0 do canonical = lres.canonical
	if lstyle := server.theme_component_style(layout_def); len(lstyle) > 0 {
		sfc_style = strings.concatenate([]string{lstyle, sfc_style}, context.allocator)
	}
	builtin := cache.record.builtin
	css_url := builtin ? asset_url("/runes.css") : fmt.aprintf("/themes/%s/%s/theme.css", slug, cache.hash)
	theme_css_asset := theme_public_asset_url(fmt.aprintf("/themes/%s/%s/theme.css", slug, cache.hash))
	if builtin {
		pkg_path := fmt.aprintf("/theme-packages/%s.css", slug)
		if version, registered := server.asset_version(pkg_path); registered {
			theme_css_asset = theme_public_asset_url(pkg_path, version)
		}
	}
	xml_title := html_escape_text(title)
	xml_desc := html_escape_text(desc)
	xml_canonical := html_escape_text(canonical)
	is_fragment := false
	if frag, ok := server.header_get(req.headers, "X-Huginn-Fragment"); ok && frag == "1" do is_fragment = true
	if is_fragment {
		b := strings.builder_make()
		strings.write_string(&b, "<template data-huginn-head><title>")
		strings.write_string(&b, xml_title)
		strings.write_string(&b, "</title>")
		if len(desc) > 0 {
			strings.write_string(&b, "<meta data-huginn-head=\"description\" name=\"description\" content=\"")
			strings.write_string(&b, xml_desc)
			strings.write_string(&b, "\" />")
		}
		if len(canonical) > 0 {
			strings.write_string(&b, "<link data-huginn-head=\"canonical\" rel=\"canonical\" href=\"")
			strings.write_string(&b, xml_canonical)
			strings.write_string(&b, "\" />")
		}
		strings.write_string(&b, "<meta data-huginn-head=\"og:title\" property=\"og:title\" content=\"")
		strings.write_string(&b, xml_title)
		strings.write_string(&b, "\" />")
		if len(desc) > 0 {
			strings.write_string(&b, "<meta data-huginn-head=\"og:description\" property=\"og:description\" content=\"")
			strings.write_string(&b, xml_desc)
			strings.write_string(&b, "\" />")
		}
		if !builtin {
			strings.write_string(&b, "<link rel=\"stylesheet\" href=\"")
			strings.write_string(&b, theme_css_asset)
			strings.write_string(&b, "\" data-huginn-head=\"theme-css\" />")
		}
		if len(sfc_style) > 0 {
			strings.write_string(&b, "<style data-huginn-head=\"theme-component-style\">")
			strings.write_string(&b, sfc_style)
			strings.write_string(&b, "</style>")
		}
		strings.write_string(&b, "<meta name=\"huginn-fragment-layouts\" content=\"")
		strings.write_string(&b, html_escape_text(layout_name))
		strings.write_string(&b, "\" /></template>")
		strings.write_string(&b, strings.to_string(route_island))
		server.set_header(res, "Content-Type", "text/html; charset=utf-8")
		server.set_header(res, "X-Huginn-Fragment", "1")
		server.set_header(res, "Vary", "X-Huginn-Fragment")
		server.set_header(res, "Cache-Control", "no-cache")
		res.status = 200
		res.body = transmute([]u8)strings.to_string(b)
		return true
	}
	b := strings.builder_make()
	strings.write_string(&b, "<!doctype html><html lang=\"")
	strings.write_string(&b, site_locale())
	strings.write_string(&b, "\"><head><meta charset=\"utf-8\" /><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\" /><title>")
	strings.write_string(&b, xml_title)
	strings.write_string(&b, "</title>")
	strings.write_string(&b, "<link rel=\"icon\" href=\"")
	strings.write_string(&b, html_escape_text(site_favicon_href()))
	strings.write_string(&b, "\" />")
	if dark_fav := site_favicon_dark_href(); len(dark_fav) > 0 {
		strings.write_string(&b, "<link rel=\"icon\" media=\"(prefers-color-scheme: dark)\" href=\"")
		strings.write_string(&b, html_escape_text(dark_fav))
		strings.write_string(&b, "\" />")
	}
	if len(desc) > 0 {
		strings.write_string(&b, "<meta name=\"description\" content=\"")
		strings.write_string(&b, xml_desc)
		strings.write_string(&b, "\" />")
	}
	if len(canonical) > 0 {
		strings.write_string(&b, "<link rel=\"canonical\" href=\"")
		strings.write_string(&b, xml_canonical)
		strings.write_string(&b, "\" />")
	}
	strings.write_string(&b, "<meta property=\"og:title\" content=\"")
	strings.write_string(&b, xml_title)
	strings.write_string(&b, "\" />")
	if len(desc) > 0 {
		strings.write_string(&b, "<meta property=\"og:description\" content=\"")
		strings.write_string(&b, xml_desc)
		strings.write_string(&b, "\" />")
	}
	if builtin {
		strings.write_string(&b, "<link rel=\"stylesheet\" href=\"")
		strings.write_string(&b, theme_css_asset)
		strings.write_string(&b, "\" />")
		strings.write_string(&b, "<link rel=\"stylesheet\" href=\"")
		strings.write_string(&b, css_url)
		strings.write_string(&b, "\" />")
	} else {
		strings.write_string(&b, "<link rel=\"stylesheet\" href=\"")
		strings.write_string(&b, theme_css_asset)
		strings.write_string(&b, "\" />")
	}
	if len(sfc_style) > 0 {
		strings.write_string(&b, "<style data-huginn-head=\"theme-component-style\">")
		strings.write_string(&b, sfc_style)
		strings.write_string(&b, "</style>")
	}
	strings.write_string(&b, theme_asset_map_js())
	strings.write_string(&b, "</head>")
	if builtin {
		strings.write_string(&b, "<body>")
	} else {
		strings.write_string(&b, "<body class=\"site theme-")
		strings.write_string(&b, slug)
		strings.write_string(&b, "\">")
	}
	strings.write_string(&b, strings.to_string(layout_island))
	strings.write_string(&b, theme_script_tags(slug))
	strings.write_string(&b, "</body></html>")
	server.set_header(res, "Content-Type", "text/html; charset=utf-8")
	server.set_header(res, "Cache-Control", "no-cache")
	res.status = 200
	res.body = transmute([]u8)strings.to_string(b)
	return true
}

theme_serve_asset :: proc(req: ^server.Request, res: ^server.Response, slug, hash, rest: string) -> bool {
	if req.method != .GET && req.method != .HEAD {
		server.respond_text(res, 405, "method not allowed")
		return true
	}
	if rest == "theme.css" {
		css, ok := theme_theme_css_response(slug, hash)
		if !ok {
			server.respond_text(res, 404, "theme stylesheet not found")
			return true
		}
		etag := fmt.aprintf("\"%s\"", hash)
		server.set_header(res, "Content-Type", "text/css; charset=utf-8")
		server.set_header(res, "Cache-Control", "public, max-age=31536000, immutable")
		server.set_header(res, "ETag", etag)
		server.set_header(res, "Vary", "Accept-Encoding")
		if inm, iok := server.header_get(req.headers, "If-None-Match"); iok && (inm == etag || inm == "*") {
			res.status = 304
			res.body = nil
			return true
		}
		res.status = 200
		res.body = transmute([]u8)css
		return true
	}
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 || cache.hash != hash {
		server.respond_text(res, 404, "theme asset not found")
		return true
	}
	content, ct, found := theme_asset_get(slug, rest)
	if !found {
		server.respond_text(res, 404, "theme asset not found")
		return true
	}
	server.set_header(res, "Content-Type", ct)
	server.set_header(res, "Cache-Control", "public, max-age=31536000, immutable")
	res.status = 200
	res.body = content
	return true
}

// Entry point called from middleware. Serves theme assets and renders custom
// embedded compile-time themes for home, story, tag and page routes.
theme_handle_request :: proc(req: ^server.Request, res: ^server.Response) -> bool {
	path := req.path
	if strings.has_prefix(path, "/themes/") {
		rest := path[len("/themes/"):]
		slash1 := strings.index_byte(rest, '/')
		if slash1 <= 0 do return false
		slug := rest[:slash1]
		after := rest[slash1 + 1:]
		slash2 := strings.index_byte(after, '/')
		if slash2 <= 0 do return false
		hash := after[:slash2]
		asset_path := after[slash2 + 1:]
		if len(asset_path) == 0 do return false
		return theme_serve_asset(req, res, slug, hash, asset_path)
	}
	if req.method != .GET && req.method != .HEAD do return false
	if strings.has_prefix(path, "/workspace") || strings.has_prefix(path, "/setup") || strings.has_prefix(path, "/api/") || strings.has_prefix(path, "/fragments/") || strings.has_prefix(path, "/uploads/") || strings.equal_fold(path, "/healthz") || strings.equal_fold(path, "/site-icon.svg") || strings.equal_fold(path, "/favicon.ico") || strings.equal_fold(path, "/favicon.svg") || strings.equal_fold(path, "/feed.xml") || strings.equal_fold(path, "/sitemap.xml") || strings.equal_fold(path, "/runes.css") || strings.equal_fold(path, "/huginn.js") || strings.equal_fold(path, "/app.wasm") || strings.equal_fold(path, "/icons.svg") || strings.equal_fold(path, "/andvari.js") || strings.equal_fold(path, "/bootstrap.js") || strings.equal_fold(path, "/branding.js") || strings.equal_fold(path, "/interactions.js") || strings.equal_fold(path, "/analytics.js") || strings.equal_fold(path, "/analytics-ui.js") {
		return false
	}
	theme_slug := public_theme()
	if !theme_exists(theme_slug) do return false
	if path == "/" || path == "" {
		return theme_render_html(req, res, theme_slug, "home", "", "", "/", nil)
	}
	if strings.has_prefix(path, "/story/") && strings.count(path, "/") == 2 {
		params := [1]hg.Param{hg.Param{name = "id", value = path[len("/story/"):]}}
		return theme_render_html(req, res, theme_slug, "story", "", "", "", params[:])
	}
	if strings.has_prefix(path, "/tag/") && strings.count(path, "/") == 2 {
		params := [1]hg.Param{hg.Param{name = "slug", value = theme_url_decode(path[len("/tag/"):])}}
		return theme_render_html(req, res, theme_slug, "tag", "", "", "", params[:])
	}
	if strings.has_prefix(path, "/p/") && strings.count(path, "/") == 2 {
		slug := theme_url_decode(path[3:])
		params := [1]hg.Param{hg.Param{name = "slug", value = slug}}
		return theme_render_html(req, res, theme_slug, "page", "", "", "", params[:])
	}
	return false
}
