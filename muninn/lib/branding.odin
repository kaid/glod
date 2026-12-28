#+build !js
package app

import "core:fmt"
import "core:strings"

// Site branding: optional custom logo and favicon hosted in uploads, with
// theme-provided defaults and a generated initial fallback.

branding_url_valid :: proc(raw: string) -> bool {
	u := strings.trim_space(raw)
	if len(u) == 0 do return true
	if len(u) > 500 do return false
	for i in 0..<len(u) {
		if u[i] < 32 || u[i] == 127 || u[i] == '\\' do return false
	}
	if strings.has_prefix(u, "//") do return false
	return strings.has_prefix(u, "/uploads/") || strings.has_prefix(u, "http://") || strings.has_prefix(u, "https://")
}

site_custom_logo_url :: proc() -> string {
	raw := strings.trim_space(setting_app("site_logo", ""))
	if len(raw) == 0 || !branding_url_valid(raw) do return ""
	return raw
}

site_custom_icon_setting :: proc() -> string {
	raw := strings.trim_space(setting_app("site_icon", ""))
	if len(raw) == 0 || !branding_url_valid(raw) do return ""
	return raw
}

site_custom_icon_url :: proc() -> string {
	if raw := site_custom_icon_setting(); len(raw) > 0 do return raw
	return site_custom_logo_url()
}

theme_asset_url_in_chain :: proc(slug, rel: string) -> string {
	p := strings.trim_left(strings.trim_space(rel), "/")
	if len(p) == 0 do return ""
	current := strings.trim_space(slug)
	for depth in 0..<8 {
		if len(current) == 0 do break
		if emb, eok := embedded_theme_get(current); eok {
			for a in emb.assets {
				if a.path == p {
					cache := theme_runtime_get(current)
					if len(cache.err) == 0 && len(cache.hash) > 0 {
						return theme_public_asset_url(fmt.tprintf("/themes/%s/%s/%s", current, cache.hash, p))
					}
				}
			}
		}
		cache := theme_runtime_get(current)
		parent := strings.trim_space(cache.manifest.extends)
		if len(parent) == 0 || parent == current do break
		current = parent
	}
	return ""
}

site_theme_logo_url :: proc() -> string {
	slug := public_theme()
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 do return ""
	rel := strings.trim_space(cache.manifest.logo)
	if len(rel) == 0 do rel = strings.trim_space(cache.manifest.icon)
	return theme_asset_url_in_chain(slug, rel)
}

site_theme_icon_url :: proc() -> string {
	slug := public_theme()
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 do return ""
	rel := strings.trim_space(cache.manifest.icon)
	if len(rel) == 0 do rel = strings.trim_space(cache.manifest.logo)
	return theme_asset_url_in_chain(slug, rel)
}

site_theme_logo_dark_url :: proc() -> string {
	slug := public_theme()
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 do return ""
	return theme_asset_url_in_chain(slug, strings.trim_space(cache.manifest.logo_dark))
}

site_theme_icon_dark_url :: proc() -> string {
	slug := public_theme()
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 do return ""
	rel := strings.trim_space(cache.manifest.icon_dark)
	if len(rel) == 0 do rel = strings.trim_space(cache.manifest.logo_dark)
	return theme_asset_url_in_chain(slug, rel)
}

site_favicon_dark_href :: proc() -> string {
	if len(site_custom_icon_setting()) > 0 do return ""
	if u := site_theme_icon_dark_url(); len(u) > 0 do return u
	if u := site_theme_logo_dark_url(); len(u) > 0 do return u
	return ""
}

site_default_icon_href :: proc() -> string {
	return "/site-icon.svg"
}

site_default_logo_href :: proc() -> string {
	if u := site_theme_logo_url(); len(u) > 0 do return u
	return site_default_icon_href()
}

site_icon_fallback_href :: proc() -> string {
	if u := site_custom_logo_url(); len(u) > 0 do return u
	if u := site_theme_icon_url(); len(u) > 0 do return u
	return site_default_icon_href()
}

site_favicon_href :: proc() -> string {
	if u := site_custom_icon_setting(); len(u) > 0 do return u
	return site_icon_fallback_href()
}

site_logo_url :: proc() -> string {
	if u := site_custom_logo_url(); len(u) > 0 do return u
	return site_default_logo_href()
}

// Custom or theme-provided mark only; empty means the surrounding layout
// should keep its built-in CSS/default brand mark.
site_brand_mark_url :: proc() -> string {
	if u := site_custom_logo_url(); len(u) > 0 do return u
	return site_theme_logo_url()
}

site_default_icon_svg :: proc() -> string {
	initial := initial_of(site_name())
	if len(initial) == 0 do initial = "M"
	esc := xml_escape(initial)
	b := strings.builder_make()
	strings.write_string(&b, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" role="img" aria-label="`)
	strings.write_string(&b, xml_escape(site_name()))
	strings.write_string(&b, `"><rect width="64" height="64" rx="16" fill="#111111"/><text x="32" y="34" text-anchor="middle" dominant-baseline="middle" fill="#ffffff" font-family="system-ui, -apple-system, 'Segoe UI', sans-serif" font-size="34" font-weight="800">`)
	strings.write_string(&b, esc)
	strings.write_string(&b, `</text></svg>`)
	return strings.to_string(b)
}

update_site_branding :: proc(actor_id: i64, site_logo, site_icon: string) -> string {
	actor, ok := find_user_by_id(actor_id)
	if !ok || !is_admin_role(actor.role) do return "Only admins can change site settings."
	logo := strings.trim_space(site_logo)
	icon := strings.trim_space(site_icon)
	if !branding_url_valid(logo) do return "Logo URL must be an /uploads/ path or an http(s) URL."
	if !branding_url_valid(icon) do return "Site icon URL must be an /uploads/ path or an http(s) URL."
	all_ok := true
	all_ok = setting_put("site_logo", logo) && all_ok
	all_ok = setting_put("site_icon", icon) && all_ok
	if !all_ok do return "Could not write site branding."
	record_audit(actor_id, "settings_update", "settings", 0, "branding")
	return ""
}
