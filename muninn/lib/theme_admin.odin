#+build !js
package app

import "core:fmt"
import "core:strings"

theme_source_raw :: proc(slug: string) -> (manifest_text, template_source: string, ok: bool) {
	if is_builtin_theme(slug) {
		if m, t, bok := theme_builtin_source(normalize_public_theme(slug)); bok do return m, t, true
	}
	if emb, eok := embedded_theme_get(strings.trim_space(slug)); eok do return emb.manifest_text, emb.template_source, true
	return "", "", false
}

theme_exists :: proc(slug: string) -> bool {
	s := strings.trim_space(slug)
	if is_builtin_theme(s) do return true
	if !theme_slug_valid(s) do return false
	return is_embedded_theme(s)
}

list_themes :: proc() -> []Theme_Option {
	out := make([dynamic]Theme_Option)
	append(&out, Theme_Option{slug = "neobrutalism", label = theme_builtin_label("neobrutalism"), description = theme_builtin_description("neobrutalism")})
	append(&out, Theme_Option{slug = "swiss", label = theme_builtin_label("swiss"), description = theme_builtin_description("swiss")})
	append(&out, Theme_Option{slug = "marathon", label = theme_builtin_label("marathon"), description = theme_builtin_description("marathon")})
	for emb in g_embedded_themes {
		m, merr := parse_theme_manifest(emb.manifest_text)
		if len(merr) > 0 do continue
		append(&out, Theme_Option{slug = emb.slug, label = fmt.tprintf("%s — %s", m.name, m.description), description = m.description})
	}
	res := make([]Theme_Option, len(out))
	copy(res, out[:])
	return res
}

Theme_Admin_Row :: struct {
	slug:        string,
	name:        string,
	version:     string,
	description: string,
	active:      bool,
	builtin:     bool,
}

theme_admin_rows :: proc() -> []Theme_Admin_Row {
	out := make([dynamic]Theme_Admin_Row)
	active := public_theme()
	for slug in ([]string{"neobrutalism", "swiss", "marathon"}) {
		append(&out, Theme_Admin_Row{slug = slug, name = theme_builtin_label(slug), version = "1.0.0", description = theme_builtin_description(slug), active = slug == active, builtin = true})
	}
	for emb in g_embedded_themes {
		m, merr := parse_theme_manifest(emb.manifest_text)
		if len(merr) > 0 do continue
		append(&out, Theme_Admin_Row{slug = emb.slug, name = m.name, version = m.version, description = m.description, active = emb.slug == active, builtin = false})
	}
	res := make([]Theme_Admin_Row, len(out))
	copy(res, out[:])
	return res
}

theme_admin_activate :: proc(slug: string) -> string {
	s := strings.trim_space(slug)
	if !theme_exists(s) do return "Choose a valid theme."
	normalized := normalize_public_theme(s)
	if !setting_put("public_theme", normalized) do return "Could not save theme setting."
	theme_cache_invalidate()
	return ""
}
