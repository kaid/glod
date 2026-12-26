#+build !js
package app

import "base:runtime"
import "core:fmt"
import "core:strings"
import server "huginn:server"

theme_asset_content_type :: proc(path: string) -> string {
	low := strings.to_lower(path, context.allocator)
	if strings.has_suffix(low, ".css") do return "text/css; charset=utf-8"
	if strings.has_suffix(low, ".js") do return "text/javascript; charset=utf-8"
	if strings.has_suffix(low, ".svg") do return "image/svg+xml"
	if strings.has_suffix(low, ".png") do return "image/png"
	if strings.has_suffix(low, ".jpg") || strings.has_suffix(low, ".jpeg") do return "image/jpeg"
	if strings.has_suffix(low, ".webp") do return "image/webp"
	if strings.has_suffix(low, ".woff2") do return "font/woff2"
	if strings.has_suffix(low, ".woff") do return "font/woff"
	if strings.has_suffix(low, ".json") do return "application/json"
	return "application/octet-stream"
}

theme_runtime_get :: proc(slug: string) -> ^Theme_Cache {
	// Cached template maps/strings must outlive the request arena.
	prev_alloc := context.allocator
	context.allocator = runtime.heap_allocator()
	defer context.allocator = prev_alloc
	manifest_text := ""
	template_source := ""
	extra_css := ""
	hash := ""
	rec := Theme_Record{slug = slug}
	ok := false
	if is_builtin_theme(slug) {
		if m, t, bok := theme_builtin_source(normalize_public_theme(slug)); bok {
			manifest_text = m
			template_source = t
			css_source, _ := theme_builtin_css(normalize_public_theme(slug))
			extra_css = css_source
			hb := strings.concatenate([]string{m, "\n", t, "\n", css_source}, context.allocator)
			hash = sha256_hex(transmute([]u8)hb)
			rec = Theme_Record{slug = slug, name = slug, version = "1.0.0", builtin = true}
			ok = true
		}
	} else if emb, eok := embedded_theme_get(slug); eok {
		manifest_text = emb.manifest_text
		template_source = emb.template_source
		if css_asset, _, found := theme_asset_get(slug, "theme.css"); found {
			scoped_css := strings.builder_make()
			css_scope_into(&scoped_css, string(css_asset), fmt.tprintf(".theme-%s", slug))
			extra_css = strings.to_string(scoped_css)
		}
		hash = emb.hash
		rec = Theme_Record{slug = slug, name = slug, version = "1.0.0", builtin = false}
		ok = true
	}
	if !ok {
		cache := Theme_Cache{valid = true, slug = slug, err = "theme not available"}
		g_theme_cache = cache
		return &g_theme_cache
	}
	if g_theme_cache.valid && g_theme_cache.slug == slug && g_theme_cache.hash == hash do return &g_theme_cache
	css, manifest, tpl, err := theme_compile_css(slug, manifest_text, template_source, extra_css)
	if len(err) == 0 {
		if len(manifest.name) > 0 do rec.name = manifest.name
		if len(manifest.version) > 0 do rec.version = manifest.version
		if len(manifest.description) > 0 do rec.description = manifest.description
		if len(manifest.extends) > 0 do rec.extends = manifest.extends
	}
	cache := Theme_Cache{valid = true, slug = slug, hash = hash, record = rec, manifest = manifest, template = tpl, css = css, err = err}
	g_theme_cache = cache
	return &g_theme_cache
}

theme_theme_css_response :: proc(slug, hash: string) -> (css: string, ok: bool) {
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 || cache.hash != hash do return "", false
	return cache.css, true
}

theme_asset_get :: proc(slug, path: string) -> (content: []u8, content_type: string, found: bool) {
	emb, eok := embedded_theme_get(slug)
	if !eok do return nil, "", false
	for a in emb.assets {
		if a.path == path do return a.content, theme_asset_content_type(a.path), true
	}
	return nil, "", false
}

theme_script_url :: proc(slug: string) -> string {
	current := strings.trim_space(slug)
	for depth in 0..<8 {
		if len(current) == 0 do break
		if emb, eok := embedded_theme_get(current); eok {
			has_script := false
			for a in emb.assets {
				if a.path == "theme.js" {
					has_script = true
					break
				}
			}
			if has_script {
				cache := theme_runtime_get(current)
				if len(cache.err) == 0 && len(cache.hash) > 0 {
					return theme_public_asset_url(fmt.aprintf("/themes/%s/%s/theme.js", current, cache.hash))
				}
			}
		}
		pkg := fmt.aprintf("/theme-packages/%s.js", current)
		if version, ok := server.asset_version(pkg); ok do return theme_public_asset_url(pkg, version)
		cache := theme_runtime_get(current)
		parent := strings.trim_space(cache.manifest.extends)
		if len(parent) == 0 || parent == current do break
		current = parent
	}
	return ""
}
