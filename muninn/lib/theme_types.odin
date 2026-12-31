#+build !js
package app

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"

// ---------------------------------------------------------------------------
// Theme packages: manifest parsing, compile-time embedded themes, validation and runtime compilation.
// Built-in and compile-time embedded themes live in app code / extension code.
// ---------------------------------------------------------------------------

Theme_Manifest :: struct {
	api:         int,
	slug:        string,
	name:        string,
	version:     string,
	description: string,
	extends:     string,
	poster:      string,
	icon:        string,
	icon_dark:   string,
	logo:        string,
	logo_dark:   string,
	tokens:      map[string]string,
}

Theme_Record :: struct {
	slug:        string,
	name:        string,
	version:     string,
	description: string,
	extends:     string,
	builtin:     bool,
}

Theme_Asset :: struct {
	path:    string,
	content: []u8,
}

Theme_Cache :: struct {
	valid:    bool,
	slug:     string,
	hash:     string,
	record:   Theme_Record,
	manifest: Theme_Manifest,
	css:      string,
	err:      string,
}

g_theme_caches: map[string]^Theme_Cache

Embedded_Theme :: struct {
	slug:            string,
	manifest_text:   string,
	hash:            string,
	assets:          [dynamic]Theme_Asset,
}

g_embedded_themes: [dynamic]Embedded_Theme

embedded_theme_get :: proc(slug: string) -> (Embedded_Theme, bool) {
	for t in g_embedded_themes {
		if t.slug == slug do return t, true
	}
	return {}, false
}

is_embedded_theme :: proc(slug: string) -> bool {
	_, ok := embedded_theme_get(strings.trim_space(slug))
	return ok
}

// Register a theme package embedded in a compile-time extension package.
// Theme packages ship a manifest, CSS/JS assets and compile-time SFC components.
register_embedded_theme :: proc(manifest_text: string, assets: []Theme_Asset = nil) -> string {
	m, perr := parse_theme_manifest(manifest_text)
	if len(perr) > 0 do return perr
	slug := strings.trim_space(m.slug)
	if !theme_slug_valid(slug) do return "invalid embedded theme slug"
	if is_builtin_theme(slug) do return "embedded theme slug collides with a built-in theme"
	if is_embedded_theme(slug) do return "embedded theme is already registered"
	if _, rerr := theme_resolve_manifest(slug, manifest_text); len(rerr) > 0 do return rerr
	emb := Embedded_Theme{slug = slug, manifest_text = strings.clone(manifest_text)}
	if len(assets) > 128 do return "embedded theme has too many assets"
	total := 0
	for a in assets {
		if len(a.path) == 0 || strings.contains(a.path, "..") || strings.contains(a.path, "\\") do return "invalid embedded theme asset path"
		if len(a.content) > 4 * 1024 * 1024 do return "embedded theme asset is too large"
		total += len(a.content)
		if total > 8 * 1024 * 1024 do return "embedded theme assets exceed 8 MB"
		content := make([]u8, len(a.content))
		copy(content, a.content)
		append(&emb.assets, Theme_Asset{path = strings.clone(a.path), content = content})
	}
	hash_b := strings.builder_make()
	strings.write_string(&hash_b, manifest_text)
	for a in emb.assets {
		strings.write_string(&hash_b, "\n")
		strings.write_string(&hash_b, a.path)
		strings.write_byte(&hash_b, 0)
		strings.write_string(&hash_b, string(a.content))
	}
	emb.hash = sha256_hex(transmute([]u8)strings.to_string(hash_b))
	append(&g_embedded_themes, emb)
	theme_cache_invalidate()
	return ""
}

theme_cache_invalidate :: proc() {
	// Cached theme entries are bounded by the number of built-in and embedded
	// themes; drop the lookup table and rebuild lazily on the next request.
	delete(g_theme_caches)
	g_theme_caches = nil
}

is_builtin_theme :: proc(slug: string) -> bool {
	s := normalize_public_theme(slug)
	return s == "neobrutalism" || s == "swiss" || s == "marathon"
}

theme_builtin_label :: proc(slug: string) -> string {
	switch normalize_public_theme(slug) {
	case "neobrutalism": return "Neobrutalism — bold grid, hard edges"
	case "swiss": return "Swiss Grid · Bauhaus — grid with primary blocks"
	case "marathon": return "Marathon Acid Brutalism — acid neo-brutalist"
	}
	return ""
}

theme_builtin_description :: proc(slug: string) -> string {
	switch normalize_public_theme(slug) {
	case "neobrutalism": return "Bold grid, paper tones, hard ink edges."
	case "swiss": return "Bauhaus grid with primary color blocks."
	case "marathon": return "Acid neo-brutalist editorial treatment."
	}
	return ""
}

theme_slug_valid :: proc(slug: string) -> bool {
	s := strings.trim_space(slug)
	if len(s) == 0 || len(s) > 48 do return false
	prev_dash := false
	for i in 0..<len(s) {
		ch := s[i]
		if ch >= 'a' && ch <= 'z' || ch >= '0' && ch <= '9' {
			prev_dash = false
		} else if ch == '-' {
			if i == 0 || prev_dash || i == len(s) - 1 do return false
			prev_dash = true
		} else {
			return false
		}
	}
	return true
}

theme_strip_quotes :: proc(s: string) -> string {
	t := strings.trim_space(s)
	if len(t) >= 2 && ((t[0] == '"' && t[len(t)-1] == '"') || (t[0] == '\'' && t[len(t)-1] == '\'')) {
		return t[1:len(t)-1]
	}
	return t
}

parse_theme_manifest :: proc(text: string) -> (m: Theme_Manifest, err: string) {
	m.api = 1
	m.version = "0.1.0"
	m.tokens = make(map[string]string)
	section := ""
	for raw_line in strings.split_lines(text) {
		line := strings.trim_space(raw_line)
		if len(line) == 0 || line[0] == '#' do continue
		if line[0] == '[' {
			if line[len(line)-1] != ']' do return m, "invalid manifest section header"
			section = strings.trim_space(line[1:len(line)-1])
			continue
		}
		eq := strings.index_byte(line, '=')
		if eq < 0 do return m, fmt.aprintf("invalid manifest line: %s", line)
		key := strings.trim_space(line[:eq])
		val := theme_strip_quotes(line[eq+1:])
		if len(key) == 0 do return m, "empty manifest key"
		if section == "tokens" {
			m.tokens[key] = val
			continue
		}
		if section == "theme" || section == "package" || section == "" {
			switch key {
			case "api":
				v := 0
				for ch in val do if ch < '0' || ch > '9' do return m, "manifest api must be a number"
				v = atoi_simple(val)
				if v <= 0 do return m, "manifest api must be a positive number"
				m.api = v
			case "slug": m.slug = val
			case "name": m.name = val
			case "version": m.version = val
			case "description": m.description = val
			case "extends": m.extends = val
			case "template": // legacy key ignored
			case "poster": m.poster = val
			case "icon": m.icon = val
			case "icon_dark": m.icon_dark = val
			case "logo": m.logo = val
			case "logo_dark": m.logo_dark = val
			case: return m, fmt.aprintf("unknown manifest key %q", key)
			}
			continue
		}
		return m, fmt.aprintf("unknown manifest section %q", section)
	}
	if m.api != 1 do return m, fmt.aprintf("unsupported theme API version %d (expected 1)", m.api)
	if !theme_slug_valid(m.slug) do return m, "manifest slug must be lowercase a-z, 0-9 and single hyphens (max 48 chars)"
	if len(strings.trim_space(m.name)) == 0 do m.name = m.slug
	return m, ""
}

atoi_simple :: proc(s: string) -> int {
	v := 0
	for i in 0..<len(s) {
		if s[i] >= '0' && s[i] <= '9' do v = v * 10 + int(s[i] - '0')
	}
	return v
}

theme_tokens_css_into :: proc(b: ^strings.Builder, slug: string, tokens: map[string]string) {
	strings.write_string(b, ".theme-")
	strings.write_string(b, slug)
	strings.write_string(b, " {\n")
	for key, val in tokens {
		valid_key := len(key) > 0
		for i in 0..<len(key) {
			ch := key[i]
			if !((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_') do valid_key = false
		}
		if !valid_key do continue
		if strings.contains(val, ";") || strings.contains(val, "}") || strings.contains(val, "{") || strings.contains(val, "<") do continue
		strings.write_string(b, "  --")
		strings.write_string(b, key)
		strings.write_string(b, ": ")
		strings.write_string(b, val)
		strings.write_string(b, ";\n")
	}
	strings.write_string(b, "}\n")
}

theme_resolve_manifest :: proc(slug, manifest_text: string, depth := 0) -> (manifest: Theme_Manifest, err: string) {
	if depth > 8 do return manifest, "theme extends chain is too deep"
	manifest, err = parse_theme_manifest(manifest_text)
	if len(err) > 0 do return manifest, err
	parent_slug := strings.trim_space(manifest.extends)
	if len(parent_slug) > 0 && parent_slug != slug {
		pman_text, pok := theme_source_raw(parent_slug)
		if !pok do return manifest, fmt.aprintf("extends unknown theme %q", parent_slug)
		pman, perr := theme_resolve_manifest(parent_slug, pman_text, depth + 1)
		if len(perr) > 0 do return manifest, perr
		merged_tokens := make(map[string]string)
		for k, v in pman.tokens do merged_tokens[k] = v
		for k, v in manifest.tokens do merged_tokens[k] = v
		manifest.tokens = merged_tokens
		if len(manifest.name) == 0 do manifest.name = pman.name
		if len(manifest.version) == 0 do manifest.version = pman.version
		if len(manifest.description) == 0 do manifest.description = pman.description
		if len(strings.trim_space(manifest.poster)) == 0 do manifest.poster = pman.poster
		if len(strings.trim_space(manifest.icon)) == 0 do manifest.icon = pman.icon
		if len(strings.trim_space(manifest.icon_dark)) == 0 do manifest.icon_dark = pman.icon_dark
		if len(strings.trim_space(manifest.logo)) == 0 do manifest.logo = pman.logo
		if len(strings.trim_space(manifest.logo_dark)) == 0 do manifest.logo_dark = pman.logo_dark
	}
	return manifest, ""
}
