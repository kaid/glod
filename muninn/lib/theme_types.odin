#+build !js
package app

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"

// ---------------------------------------------------------------------------
// Theme packages: manifest, DB storage, validation, runtime compilation.
// SQLite is authoritative for installed themes; built-ins live in app code.
// ---------------------------------------------------------------------------

Theme_Manifest :: struct {
	api:         int,
	slug:        string,
	name:        string,
	version:     string,
	description: string,
	extends:     string,
	template:    string,
	poster:      string,
	tokens:      map[string]string,
}

Theme_Record :: struct {
	id:              i64,
	slug:            string,
	name:            string,
	version:         string,
	description:     string,
	extends:         string,
	manifest:        string,
	template_source: string,
	template_hash:   string,
	builtin:         bool,
}

Theme_Asset :: struct {
	path:    string,
	content: []u8,
}

Theme_Install_Data :: struct {
	manifest:        Theme_Manifest,
	manifest_text:   string,
	template_source: string,
	template_hash:   string,
	assets:          [dynamic]Theme_Asset,
}

Theme_Cache :: struct {
	valid:    bool,
	slug:     string,
	hash:     string,
	record:   Theme_Record,
	manifest: Theme_Manifest,
	template: Compiled_Template,
	css:      string,
	err:      string,
}

g_theme_cache: Theme_Cache

Embedded_Theme :: struct {
	slug:            string,
	manifest_text:   string,
	template_source: string,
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
// This is the external-project counterpart of the built-in themes: the theme's
// manifest/template/assets live in the extension project and are loaded via
// `#load`/register() during startup.
register_embedded_theme :: proc(manifest_text, template_source: string, assets: []Theme_Asset = nil) -> string {
	m, perr := parse_theme_manifest(manifest_text)
	if len(perr) > 0 do return perr
	slug := strings.trim_space(m.slug)
	if !theme_slug_valid(slug) do return "invalid embedded theme slug"
	if is_builtin_theme(slug) do return "embedded theme slug collides with a built-in theme"
	if is_embedded_theme(slug) do return "embedded theme is already registered"
	if len(template_source) > 512 * 1024 do return "theme template is too large (max 512 KB)"
	_, eff_tpl, rerr := theme_resolve_effective(slug, manifest_text, template_source)
	if len(rerr) > 0 do return rerr
	if rerr2 := theme_required_fragments_ok(eff_tpl); len(rerr2) > 0 do return rerr2
	if serr := theme_validate_styles(eff_tpl); len(serr) > 0 do return serr
	emb := Embedded_Theme{slug = slug, manifest_text = strings.clone(manifest_text), template_source = strings.clone(template_source)}
	hash_input := strings.concatenate([]string{manifest_text, "\n", template_source}, context.allocator)
	emb.hash = sha256_hex(transmute([]u8)hash_input)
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
	append(&g_embedded_themes, emb)
	theme_cache_invalidate()
	return ""
}

theme_cache_invalidate :: proc() {
	g_theme_cache = {}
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
	m.template = "theme.hg"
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
			case "template": m.template = val
			case "poster": m.poster = val
			case: return m, fmt.aprintf("unknown manifest key %q", key)
			}
			continue
		}
		return m, fmt.aprintf("unknown manifest section %q", section)
	}
	if m.api != 1 do return m, fmt.aprintf("unsupported theme API version %d (expected 1)", m.api)
	if !theme_slug_valid(m.slug) do return m, "manifest slug must be lowercase a-z, 0-9 and single hyphens (max 48 chars)"
	if len(strings.trim_space(m.template)) == 0 do return m, "manifest template filename is empty"
	if strings.contains(m.template, "..") || strings.has_prefix(m.template, "/") || strings.contains(m.template, "\\") {
		return m, "manifest template must be a relative filename inside the theme directory"
	}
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

theme_path_join :: proc(dir, rel: string) -> string {
	d := strings.trim_right(dir, "/")
	r := strings.trim_left(rel, "/")
	if len(d) == 0 do return strings.clone(r)
	if len(r) == 0 do return strings.clone(d)
	return strings.concatenate([]string{d, "/", r})
}

theme_tokens_css :: proc(slug: string, tokens: map[string]string) -> string {
	b := strings.builder_make()
	strings.write_string(&b, ".theme-")
	strings.write_string(&b, slug)
	strings.write_string(&b, " {\n")
	for key, val in tokens {
		valid_key := len(key) > 0
		for i in 0..<len(key) {
			ch := key[i]
			if !((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_') do valid_key = false
		}
		if !valid_key do continue
		if strings.contains(val, ";") || strings.contains(val, "}") || strings.contains(val, "{") || strings.contains(val, "<") do continue
		strings.write_string(&b, "  --")
		strings.write_string(&b, key)
		strings.write_string(&b, ": ")
		strings.write_string(&b, val)
		strings.write_string(&b, ";\n")
	}
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

theme_resolve_effective :: proc(slug, manifest_text, template_source: string, depth := 0) -> (manifest: Theme_Manifest, tpl: Compiled_Template, err: string) {
	if depth > 8 do return manifest, tpl, "theme extends chain is too deep"
	manifest, err = parse_theme_manifest(manifest_text)
	if len(err) > 0 do return manifest, tpl, err
	own := compile_template_file(template_source)
	if !own.ok do return manifest, own, own.err
	parent_slug := strings.trim_space(manifest.extends)
	if len(parent_slug) > 0 && parent_slug != slug {
		pman_text, ptpl_source, pok := theme_source_raw(parent_slug)
		if !pok do return manifest, own, fmt.aprintf("extends unknown theme %q", parent_slug)
		pman, ptpl, perr := theme_resolve_effective(parent_slug, pman_text, ptpl_source, depth + 1)
		if len(perr) > 0 do return manifest, own, perr
		merged_tokens := make(map[string]string)
		for k, v in pman.tokens do merged_tokens[k] = v
		for k, v in manifest.tokens do merged_tokens[k] = v
		manifest.tokens = merged_tokens
		if len(manifest.name) == 0 do manifest.name = pman.name
		if len(manifest.version) == 0 do manifest.version = pman.version
		if len(manifest.description) == 0 do manifest.description = pman.description
		if len(strings.trim_space(manifest.poster)) == 0 do manifest.poster = pman.poster
		frags := make(map[string]string)
		for k, v in ptpl.fragments do frags[k] = v
		for k, v in own.fragments do frags[k] = v
		own.fragments = frags
		styles := make([dynamic]Template_Style)
		for st in ptpl.styles do append(&styles, st)
		for st in own.styles do append(&styles, st)
		own.styles = styles[:]
	}
	return manifest, own, ""
}

theme_validate_styles :: proc(tpl: Compiled_Template) -> string {
	for style in tpl.styles {
		if derr := css_looks_dangerous(style.css); len(derr) > 0 do return derr
		if len(style.name) > 0 {
			okname := true
			for i in 0..<len(style.name) {
				ch := style.name[i]
				if !((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == ':' || ch == '_') do okname = false
			}
			if !okname do return fmt.aprintf("invalid style name %q", style.name)
		}
	}
	return ""
}
