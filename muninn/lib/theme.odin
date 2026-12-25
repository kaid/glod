#+build !js
package app

import "base:runtime"
import "core:archive"
import archive_tar "core:archive/tar"
import "core:c"
import "core:crypto"
import "core:fmt"
import "core:os"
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

@(private = "file")
g_theme_cache: Theme_Cache

Embedded_Theme :: struct {
	slug:            string,
	manifest_text:   string,
	template_source: string,
	hash:            string,
	assets:          [dynamic]Theme_Asset,
}

@(private = "file")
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

theme_compile_css :: proc(slug, manifest_text, template_source: string, extra_css := "") -> (css: string, manifest: Theme_Manifest, tpl: Compiled_Template, err: string) {
	manifest, tpl, err = theme_resolve_effective(slug, manifest_text, template_source)
	if len(err) > 0 do return "", manifest, tpl, err
	if rerr := theme_required_fragments_ok(tpl); len(rerr) > 0 do return "", manifest, tpl, rerr
	if serr := theme_validate_styles(tpl); len(serr) > 0 do return "", manifest, tpl, serr
	b := strings.builder_make()
	strings.write_string(&b, theme_tokens_css(slug, manifest.tokens))
	for style in tpl.styles {
		name := strings.trim_space(style.name)
		prefix := fmt.aprintf(".theme-%s", slug)
		if len(name) > 0 {
			prefix = fmt.aprintf(":where(body[data-theme-fragments~=\"%s\"]).theme-%s", name, slug)
		}
		css_scope_into(&b, style.css, prefix)
	}
	if len(extra_css) > 0 do strings.write_string(&b, extra_css)
	return strings.to_string(b), manifest, tpl, ""
}

theme_required_fragments_ok :: proc(tpl: Compiled_Template) -> string {
	required := [?]string{"layout", "home", "story", "profile", "tag"}
	for name in required {
		if !(name in tpl.fragments) do return fmt.aprintf("template is missing required fragment %q", name)
	}
	for name, body in tpl.fragments {
		_ = name
		pos := 0
		for {
			idx := strings.index(body[pos:], "{#include ")
			if idx < 0 do break
			at := pos + idx + len("{#include ")
			end := strings.index_byte(body[at:], '}')
			if end < 0 do break
			inc := strings.trim(strings.trim_space(body[at:at + end]), "\"'")
			if !(inc in tpl.fragments) do return fmt.aprintf("fragment includes unknown fragment %q", inc)
			pos = at + end + 1
		}
	}
	return ""
}

theme_load_dir :: proc(dir: string) -> (data: Theme_Install_Data, err: string) {
	if !os.is_directory(dir) do return data, fmt.aprintf("%s is not a theme directory", dir)
	manifest_path := theme_path_join(dir, "theme.toml")
	manifest_bytes, merr := os.read_entire_file(manifest_path, context.allocator)
	if merr != nil do return data, "cannot read theme.toml"
	if len(manifest_bytes) > 64 * 1024 do return data, "theme.toml is too large"
	data.manifest_text = string(manifest_bytes)
	m, perr := parse_theme_manifest(data.manifest_text)
	if len(perr) > 0 do return data, perr
	data.manifest = m
	if is_builtin_theme(m.slug) do return data, fmt.aprintf("slug %q is reserved for a built-in theme", m.slug)
	if is_embedded_theme(m.slug) do return data, fmt.aprintf("slug %q is reserved for an embedded theme", m.slug)
	tpl_path := theme_path_join(dir, m.template)
	tpl_bytes, terr := os.read_entire_file(tpl_path, context.allocator)
	if terr != nil do return data, fmt.aprintf("cannot read template file %s", m.template)
	if len(tpl_bytes) > 512 * 1024 do return data, "template file is too large (max 512 KB)"
	data.template_source = string(tpl_bytes)
	_, eff_tpl, rerr := theme_resolve_effective(m.slug, data.manifest_text, data.template_source)
	if len(rerr) > 0 do return data, rerr
	if rerr2 := theme_required_fragments_ok(eff_tpl); len(rerr2) > 0 do return data, rerr2
	if serr := theme_validate_styles(eff_tpl); len(serr) > 0 do return data, serr
	assets_dir := theme_path_join(dir, "assets")
	if abs_assets, abs_err := os.get_absolute_path(assets_dir, context.allocator); abs_err == nil do assets_dir = abs_assets
	if os.is_directory(assets_dir) {
		w := os.walker_create(assets_dir)
		defer os.walker_destroy(&w)
		total := 0
		for info in os.walker_walk(&w) {
			if info.type != .Regular do continue
			full := info.fullpath
			if !strings.has_prefix(full, assets_dir) do continue
			rel := full[len(assets_dir):]
			rel = strings.trim_left(rel, "/")
			if len(rel) == 0 || strings.contains(rel, "..") || strings.contains(rel, "\\") {
				return data, fmt.aprintf("invalid asset path %q", rel)
			}
			if len(data.assets) >= 128 do return data, "theme has too many asset files (max 128)"
			raw, rerr := os.read_entire_file(full, context.allocator)
			if rerr != nil do return data, fmt.aprintf("cannot read asset %s", rel)
			if len(raw) > 4 * 1024 * 1024 do return data, fmt.aprintf("asset %s is too large (max 4 MB)", rel)
			total += len(raw)
			if total > 8 * 1024 * 1024 do return data, "theme assets exceed 8 MB total"
			append(&data.assets, Theme_Asset{path = strings.clone(rel), content = raw})
		}
	}
	// Sort assets by path for a deterministic content hash.
	for i in 1..<len(data.assets) {
		j := i
		for j > 0 && data.assets[j-1].path > data.assets[j].path {
			tmp := data.assets[j-1]
			data.assets[j-1] = data.assets[j]
			data.assets[j] = tmp
			j -= 1
		}
	}
	hb := strings.builder_make()
	strings.write_string(&hb, data.manifest_text)
	strings.write_string(&hb, "\n")
	strings.write_string(&hb, data.template_source)
	for a in data.assets {
		strings.write_string(&hb, "\nasset:")
		strings.write_string(&hb, a.path)
		strings.write_string(&hb, ":")
		strings.write_string(&hb, sha256_hex(a.content))
	}
	data.template_hash = sha256_hex(transmute([]u8)strings.to_string(hb))
	return data, ""
}

theme_db_get :: proc(slug: string) -> (rec: Theme_Record, ok: bool) {
	if !db_ensure() do return rec, false
	stmt := db_prepare("SELECT id, slug, name, version, description, extends, manifest, template_source, template_hash, builtin FROM themes WHERE slug = ?1")
	if stmt == nil do return rec, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, slug)
	if sqlite3_step(stmt) != SQLITE_ROW do return rec, false
	rec.id = sqlite3_column_int64(stmt, 0)
	rec.slug = stmt_col_text_dup(stmt, 1, runtime.heap_allocator())
	rec.name = stmt_col_text_dup(stmt, 2, runtime.heap_allocator())
	rec.version = stmt_col_text_dup(stmt, 3, runtime.heap_allocator())
	rec.description = stmt_col_text_dup(stmt, 4, runtime.heap_allocator())
	rec.extends = stmt_col_text_dup(stmt, 5, runtime.heap_allocator())
	rec.manifest = stmt_col_text_dup(stmt, 6, runtime.heap_allocator())
	rec.template_source = stmt_col_text_dup(stmt, 7, runtime.heap_allocator())
	rec.template_hash = stmt_col_text_dup(stmt, 8, runtime.heap_allocator())
	rec.builtin = sqlite3_column_int64(stmt, 9) != 0
	return rec, true
}

theme_source_raw :: proc(slug: string) -> (manifest_text, template_source: string, ok: bool) {
	if is_builtin_theme(slug) {
		if m, t, bok := theme_builtin_source(normalize_public_theme(slug)); bok do return m, t, true
	}
	rec, found := theme_db_get(slug)
	if found do return rec.manifest, rec.template_source, true
	return "", "", false
}

theme_dev_dir :: proc() -> string {
	d := strings.trim_space(os.get_env("MUNINN_THEME_DEV", context.allocator))
	if len(d) == 0 do return ""
	if abs, err := os.get_absolute_path(d, context.allocator); err == nil do return abs
	return d
}

theme_dev_data :: proc(slug: string) -> (data: Theme_Install_Data, ok: bool) {
	dir := theme_dev_dir()
	if len(dir) == 0 do return data, false
	loaded, err := theme_load_dir(dir)
	if len(err) > 0 do return data, false
	if loaded.manifest.slug != slug do return data, false
	return loaded, true
}

theme_exists :: proc(slug: string) -> bool {
	s := strings.trim_space(slug)
	if is_builtin_theme(s) do return true
	if !theme_slug_valid(s) do return false
	if is_embedded_theme(s) do return true
	if _, dok := theme_dev_data(s); dok do return true
	_, ok := theme_db_get(s)
	return ok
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
	dev_slug := ""
	if dev_dir := theme_dev_dir(); len(dev_dir) > 0 {
		if data, derr := theme_load_dir(dev_dir); len(derr) == 0 {
			dev_slug = data.manifest.slug
			append(&out, Theme_Option{slug = dev_slug, label = fmt.aprintf("%s · v%s (dev)", data.manifest.name, data.manifest.version), description = data.manifest.description})
		}
	}
	if db_ensure() {
		stmt := db_prepare("SELECT slug, name, version, description FROM themes WHERE builtin = 0 ORDER BY name COLLATE NOCASE")
		if stmt != nil {
			defer _ = sqlite3_finalize(stmt)
			for sqlite3_step(stmt) == SQLITE_ROW {
				slug := stmt_col_text_dup(stmt, 0, context.allocator)
				name := stmt_col_text_dup(stmt, 1, context.allocator)
				version := stmt_col_text_dup(stmt, 2, context.allocator)
				desc := stmt_col_text_dup(stmt, 3, context.allocator)
				if len(dev_slug) > 0 && slug == dev_slug do continue
				label := name
				if len(version) > 0 do label = fmt.aprintf("%s · v%s", name, version)
				append(&out, Theme_Option{slug = slug, label = label, description = desc})
			}
		}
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
	dev:         bool,
}

theme_admin_rows :: proc() -> []Theme_Admin_Row {
	out := make([dynamic]Theme_Admin_Row)
	active := public_theme()
	dev_slug := ""
	if dev_dir := theme_dev_dir(); len(dev_dir) > 0 {
		if data, derr := theme_load_dir(dev_dir); len(derr) == 0 {
			dev_slug = data.manifest.slug
			append(&out, Theme_Admin_Row{slug = dev_slug, name = data.manifest.name, version = data.manifest.version, description = data.manifest.description, active = dev_slug == active, dev = true})
		}
	}
	for slug in ([]string{"neobrutalism", "swiss", "marathon"}) {
		append(&out, Theme_Admin_Row{slug = slug, name = theme_builtin_label(slug), version = "1.0.0", description = theme_builtin_description(slug), active = slug == active, builtin = true})
	}
	for emb in g_embedded_themes {
		m, merr := parse_theme_manifest(emb.manifest_text)
		if len(merr) > 0 do continue
		append(&out, Theme_Admin_Row{slug = emb.slug, name = m.name, version = m.version, description = m.description, active = emb.slug == active, builtin = true})
	}
	if db_ensure() {
		stmt := db_prepare("SELECT slug, name, version, description FROM themes WHERE builtin = 0 ORDER BY name COLLATE NOCASE")
		if stmt != nil {
			defer _ = sqlite3_finalize(stmt)
			for sqlite3_step(stmt) == SQLITE_ROW {
				slug := stmt_col_text_dup(stmt, 0, context.allocator)
				if len(dev_slug) > 0 && slug == dev_slug do continue
				name := stmt_col_text_dup(stmt, 1, context.allocator)
				version := stmt_col_text_dup(stmt, 2, context.allocator)
				desc := stmt_col_text_dup(stmt, 3, context.allocator)
				append(&out, Theme_Admin_Row{slug = slug, name = name, version = version, description = desc, active = slug == active})
			}
		}
	}
	res := make([]Theme_Admin_Row, len(out))
	copy(res, out[:])
	return res
}

theme_admin_activate :: proc(slug: string) -> string {
	s := strings.trim_space(slug)
	if !theme_exists(s) do return "Choose a valid theme."
	if !setting_put("public_theme", normalize_public_theme(s)) do return "Could not save theme setting."
	theme_cache_invalidate()
	return ""
}

theme_admin_install :: proc(data: []u8) -> (slug, err: string) {
	if len(data) == 0 do return "", "Choose a theme package (.tar.gz)."
	if len(data) > 8 * 1024 * 1024 do return "", "Theme package is too large (max 8 MB)."
	rnd: [12]u8
	crypto.rand_bytes(rnd[:])
	tmp := fmt.aprintf("/tmp/muninn-theme-upload-%s.tar.gz", hex_encode(rnd[:]))
	if werr := os.write_entire_file(tmp, data); werr != nil do return "", "Could not store the uploaded package."
	slug, err = theme_install_path(tmp)
	_ = os.remove(tmp)
	return
}

theme_db_delete :: proc(slug: string) -> string {
	s := strings.trim_space(slug)
	if is_builtin_theme(s) || is_embedded_theme(s) do return "Built-in and embedded themes cannot be removed."
	if !db_ensure() do return "Database unavailable."
	rec, ok := theme_db_get(s)
	if !ok do return "Theme is not installed."
	if !db_begin() do return "Could not begin transaction."
	ok_del := true
	del_assets := db_prepare("DELETE FROM theme_assets WHERE theme_id = ?1")
	if del_assets == nil {
		ok_del = false
	} else {
		_ = sqlite3_bind_int64(del_assets, 1, rec.id)
		ok_del = sqlite3_step(del_assets) == SQLITE_DONE
		_ = sqlite3_finalize(del_assets)
	}
	if ok_del {
		del_theme := db_prepare("DELETE FROM themes WHERE id = ?1")
		if del_theme == nil {
			ok_del = false
		} else {
			_ = sqlite3_bind_int64(del_theme, 1, rec.id)
			ok_del = sqlite3_step(del_theme) == SQLITE_DONE
			_ = sqlite3_finalize(del_theme)
		}
	}
	if ok_del {
		ok_del = db_commit()
	} else {
		db_rollback()
	}
	if !ok_del do return "Could not remove theme."
	if public_theme() == s do _ = setting_put("public_theme", "neobrutalism")
	theme_cache_invalidate()
	return ""
}

theme_db_install :: proc(data: Theme_Install_Data) -> (slug: string, err: string) {
	slug = data.manifest.slug
	if !db_ensure() do return slug, "database unavailable"
	if !db_begin() do return slug, "could not begin transaction"
	ok := true
	existing_id := i64(0)
	stmt := db_prepare("SELECT id FROM themes WHERE slug = ?1")
	if stmt != nil {
		stmt_bind_text(stmt, 1, slug)
		if sqlite3_step(stmt) == SQLITE_ROW do existing_id = sqlite3_column_int64(stmt, 0)
		_ = sqlite3_finalize(stmt)
	}
	if existing_id > 0 {
		upd := db_prepare("UPDATE themes SET name=?1, version=?2, description=?3, extends=?4, manifest=?5, template_source=?6, template_hash=?7, api=?8, updated_at=?9 WHERE id=?10")
		if upd == nil {
			ok = false
		} else {
			stmt_bind_text(upd, 1, data.manifest.name)
			stmt_bind_text(upd, 2, data.manifest.version)
			stmt_bind_text(upd, 3, data.manifest.description)
			stmt_bind_text(upd, 4, data.manifest.extends)
			stmt_bind_text(upd, 5, data.manifest_text)
			stmt_bind_text(upd, 6, data.template_source)
			stmt_bind_text(upd, 7, data.template_hash)
			_ = sqlite3_bind_int64(upd, 8, i64(data.manifest.api))
			_ = sqlite3_bind_int64(upd, 9, now_unix())
			_ = sqlite3_bind_int64(upd, 10, existing_id)
			ok = sqlite3_step(upd) == SQLITE_DONE
			_ = sqlite3_finalize(upd)
		}
		if ok {
			del := db_prepare("DELETE FROM theme_assets WHERE theme_id = ?1")
			if del == nil {
				ok = false
			} else {
				_ = sqlite3_bind_int64(del, 1, existing_id)
				ok = sqlite3_step(del) == SQLITE_DONE
				_ = sqlite3_finalize(del)
			}
		}
	} else {
		ins := db_prepare("INSERT INTO themes (slug, name, version, api, extends, description, manifest, template_source, template_hash, builtin, installed_at, updated_at) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,0,?10,?11)")
		if ins == nil {
			ok = false
		} else {
			stmt_bind_text(ins, 1, slug)
			stmt_bind_text(ins, 2, data.manifest.name)
			stmt_bind_text(ins, 3, data.manifest.version)
			_ = sqlite3_bind_int64(ins, 4, i64(data.manifest.api))
			stmt_bind_text(ins, 5, data.manifest.extends)
			stmt_bind_text(ins, 6, data.manifest.description)
			stmt_bind_text(ins, 7, data.manifest_text)
			stmt_bind_text(ins, 8, data.template_source)
			stmt_bind_text(ins, 9, data.template_hash)
			now := now_unix()
			_ = sqlite3_bind_int64(ins, 10, now)
			_ = sqlite3_bind_int64(ins, 11, now)
			ok = sqlite3_step(ins) == SQLITE_DONE
			_ = sqlite3_finalize(ins)
			if ok do existing_id = sqlite3_last_insert_rowid(g_db)
		}
	}
	if ok {
		for asset in data.assets {
			ains := db_prepare("INSERT INTO theme_assets (theme_id, path, mime, content, sha256, size) VALUES (?1, ?2, ?3, ?4, ?5, ?6)")
			if ains == nil { ok = false; break }
			_ = sqlite3_bind_int64(ains, 1, existing_id)
			stmt_bind_text(ains, 2, asset.path)
			stmt_bind_text(ains, 3, theme_asset_content_type(asset.path))
			if len(asset.content) > 0 {
				_ = sqlite3_bind_blob(ains, 4, rawptr(raw_data(asset.content)), c.int(len(asset.content)), nil)
			} else {
				_ = sqlite3_bind_blob(ains, 4, nil, 0, nil)
			}
			stmt_bind_text(ains, 5, sha256_hex(asset.content))
			_ = sqlite3_bind_int64(ains, 6, i64(len(asset.content)))
			ok = sqlite3_step(ains) == SQLITE_DONE
			_ = sqlite3_finalize(ains)
			if !ok do break
		}
	}
	if ok {
		ok = db_commit()
	} else {
		db_rollback()
	}
	if !ok do return slug, "could not install theme into database"
	theme_cache_invalidate()
	return slug, ""
}

theme_manifest_json :: proc(m: Theme_Manifest) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "{")
	strings.write_string(&b, "\"api\":")
	strings.write_string(&b, fmt.tprintf("%d", m.api))
	strings.write_string(&b, ",\"slug\":\"")
	strings.write_string(&b, json_escape(m.slug))
	strings.write_string(&b, "\",\"name\":\"")
	strings.write_string(&b, json_escape(m.name))
	strings.write_string(&b, "\",\"version\":\"")
	strings.write_string(&b, json_escape(m.version))
	strings.write_string(&b, "\",\"description\":\"")
	strings.write_string(&b, json_escape(m.description))
	strings.write_string(&b, "\",\"extends\":\"")
	strings.write_string(&b, json_escape(m.extends))
	strings.write_string(&b, "\",\"poster\":\"")
	strings.write_string(&b, json_escape(m.poster))
	strings.write_string(&b, "\",\"template\":\"")
	strings.write_string(&b, json_escape(m.template))
	strings.write_string(&b, "\",\"tokens\":{")
	first := true
	for k, v in m.tokens {
		if !first do strings.write_string(&b, ",")
		first = false
		strings.write_string(&b, "\"")
		strings.write_string(&b, json_escape(k))
		strings.write_string(&b, "\":\"")
		strings.write_string(&b, json_escape(v))
		strings.write_string(&b, "\"")
	}
	strings.write_string(&b, "}}")
	return strings.to_string(b)
}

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
	if dev, dok := theme_dev_data(slug); dok {
		manifest_text = dev.manifest_text
		template_source = dev.template_source
		hash = dev.template_hash
		rec = Theme_Record{slug = slug, name = dev.manifest.name, version = dev.manifest.version, description = dev.manifest.description, extends = dev.manifest.extends, manifest = dev.manifest_text, template_source = dev.template_source, template_hash = dev.template_hash}
		ok = true
	} else if is_builtin_theme(slug) {
		if m, t, bok := theme_builtin_source(normalize_public_theme(slug)); bok {
			manifest_text = m
			template_source = t
			css_source, _ := theme_builtin_css(normalize_public_theme(slug))
			extra_css = css_source
			hb := strings.concatenate([]string{m, "\n", t, "\n", css_source}, context.allocator)
			hash = sha256_hex(transmute([]u8)hb)
			rec = Theme_Record{slug = slug, name = slug, version = "1.0.0", manifest = m, template_source = t, template_hash = hash, builtin = true}
			ok = true
		}
	} else if emb, eok := embedded_theme_get(slug); eok {
		manifest_text = emb.manifest_text
		template_source = emb.template_source
		hash = emb.hash
		rec = Theme_Record{slug = slug, name = slug, version = "1.0.0", manifest = manifest_text, template_source = template_source, template_hash = hash, builtin = false}
		ok = true
	} else {
		if drec, dok := theme_db_get(slug); dok {
			rec = drec
			manifest_text = drec.manifest
			template_source = drec.template_source
			hash = drec.template_hash
			ok = true
		}
	}
	if !ok {
		cache := Theme_Cache{valid = true, slug = slug, err = "theme not installed"}
		g_theme_cache = cache
		return &g_theme_cache
	}
	if g_theme_cache.valid && g_theme_cache.slug == slug && g_theme_cache.hash == hash do return &g_theme_cache
	css, manifest, tpl, err := theme_compile_css(slug, manifest_text, template_source, extra_css)
	if len(err) == 0 {
		if len(rec.name) == 0 || rec.name == slug do rec.name = manifest.name
		if len(manifest.version) > 0 do rec.version = manifest.version
		if len(manifest.description) > 0 do rec.description = manifest.description
		if len(manifest.extends) > 0 do rec.extends = manifest.extends
	}
	rec.template_hash = hash
	cache := Theme_Cache{valid = true, slug = slug, hash = hash, record = rec, manifest = manifest, template = tpl, css = css, err = err}
	g_theme_cache = cache
	return &g_theme_cache
}

theme_stylesheet_url :: proc(slug: string) -> string {
	rec, ok := theme_db_get(slug)
	if !ok do return ""
	return fmt.aprintf("/themes/%s/%s/theme.css", slug, rec.template_hash)
}

theme_theme_css_response :: proc(slug, hash: string) -> (css: string, ok: bool) {
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 || cache.hash != hash do return "", false
	return cache.css, true
}

theme_asset_get :: proc(slug, path: string) -> (content: []u8, content_type: string, found: bool) {
	if dev, dok := theme_dev_data(slug); dok {
		for a in dev.assets {
			if a.path == path do return a.content, theme_asset_content_type(a.path), true
		}
		return nil, "", false
	}
	if emb, eok := embedded_theme_get(slug); eok {
		for a in emb.assets {
			if a.path == path do return a.content, theme_asset_content_type(a.path), true
		}
		return nil, "", false
	}
	if !db_ensure() do return nil, "", false
	stmt := db_prepare("SELECT a.content, a.mime FROM theme_assets a JOIN themes t ON t.id = a.theme_id WHERE t.slug = ?1 AND a.path = ?2")
	if stmt == nil do return nil, "", false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, slug)
	stmt_bind_text(stmt, 2, path)
	if sqlite3_step(stmt) != SQLITE_ROW do return nil, "", false
	ptr := sqlite3_column_blob(stmt, 0)
	n := int(sqlite3_column_bytes(stmt, 0))
	out := make([]u8, n)
	if n > 0 && ptr != nil {
		src := ([^]u8)(ptr)[:n]
		copy(out, src)
	}
	ct := stmt_col_text_dup(stmt, 1, context.allocator)
	if len(ct) == 0 do ct = theme_asset_content_type(path)
	return out, ct, true
}

// ---------------- Package packing / install from archive ----------------

theme_collect_files :: proc(dir: string, files: ^[dynamic]Theme_Asset) {
	walk_dir := dir
	if abs_dir, abs_err := os.get_absolute_path(dir, context.allocator); abs_err == nil do walk_dir = abs_dir
	w := os.walker_create(walk_dir)
	defer os.walker_destroy(&w)
	for info in os.walker_walk(&w) {
		if info.type != .Regular do continue
		full := info.fullpath
		if !strings.has_prefix(full, walk_dir) do continue
		rel := strings.trim_left(full[len(walk_dir):], "/")
		raw, err := os.read_entire_file(full, context.allocator)
		if err != nil do continue
		append(files, Theme_Asset{path = strings.clone(rel), content = raw})
	}
	for i in 1..<len(files^) {
		j := i
		for j > 0 && files[j-1].path > files[j].path {
			tmp := files[j-1]
			files[j-1] = files[j]
			files[j] = tmp
			j -= 1
		}
	}
}

theme_pack_dir :: proc(dir, out_path: string, level := 6) -> (err: string) {
	if !os.is_directory(dir) do return fmt.aprintf("%s is not a directory", dir)
	// Validate before packing so broken themes never ship.
	if _, verr := theme_load_dir(dir); len(verr) > 0 do return verr
	files := make([dynamic]Theme_Asset)
	theme_collect_files(dir, &files)
	tw: archive_tar.Writer
	opts := archive_tar.Writer_Options{
		compression = .Deflate,
		level = level,
		format = .Pax,
		deterministic = true,
	}
	cerr := archive_tar.create_from_path(&tw, out_path, opts)
	if cerr != nil do return fmt.aprintf("cannot create archive: %v", cerr)
	for f in files {
		fi := archive.File_Info{}
		fi.path = f.path
		fi.type = .Regular
		fi.size = i64(len(f.content))
		fi.unix_mode = 0o644
		fi.modification_time = time.Time{}
		if werr := archive_tar.write_entry_with_info(&tw, fi, f.content); werr != nil {
			archive_tar.close_writer(&tw)
			return fmt.aprintf("cannot write %s: %v", f.path, werr)
		}
	}
	if cerr = archive_tar.commit(&tw); cerr != nil do return fmt.aprintf("cannot commit archive: %v", cerr)
	archive_tar.close_writer(&tw)
	return ""
}

theme_extract_archive :: proc(archive_path: string) -> (dir: string, err: string) {
	rnd: [12]u8
	crypto.rand_bytes(rnd[:])
	tmp := fmt.aprintf("/tmp/muninn-theme-%s", hex_encode(rnd[:]))
	if mk := os.make_directory_all(tmp); mk != nil do return "", "cannot create temporary directory"
	a, oerr := archive.open(archive_path)
	if oerr != nil {
		_ = os.remove_all(tmp)
		return "", fmt.aprintf("cannot open theme archive: %v", oerr)
	}
	extract_err := archive.extract_all(&a, tmp, archive.Extract_Options{max_total_size = 16 * 1024 * 1024, max_ratio = 200})
	archive.close(&a)
	if extract_err != nil {
		_ = os.remove_all(tmp)
		return "", fmt.aprintf("cannot extract theme archive: %v", extract_err)
	}
	// Support archives wrapped in a single top-level directory.
	if !os.exists(theme_path_join(tmp, "theme.toml")) {
		entries, rerr := os.read_all_directory_by_path(tmp, context.allocator)
		if rerr == nil {
			for e in entries {
				if e.type == .Directory {
					cand := theme_path_join(tmp, e.name)
					if os.exists(theme_path_join(cand, "theme.toml")) {
						return cand, ""
					}
				}
			}
		}
	}
	return tmp, ""
}

theme_install_path :: proc(path: string) -> (slug: string, err: string) {
	dir := path
	tmp_dir := ""
	if os.is_directory(path) {
		dir = path
	} else {
		extracted, xerr := theme_extract_archive(path)
		if len(xerr) > 0 do return "", xerr
		dir = extracted
		tmp_dir = extracted
	}
	defer if len(tmp_dir) > 0 { _ = os.remove_all(tmp_dir) }
	data, lerr := theme_load_dir(dir)
	if len(lerr) > 0 do return "", lerr
	return theme_db_install(data)
}

theme_list_installed :: proc() -> []Theme_Record {
	out := make([dynamic]Theme_Record)
	if !db_ensure() do return nil
	stmt := db_prepare("SELECT id, slug, name, version, description, extends, manifest, template_source, template_hash, builtin FROM themes ORDER BY builtin DESC, name COLLATE NOCASE")
	if stmt == nil do return nil
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW {
		rec := Theme_Record{}
		rec.id = sqlite3_column_int64(stmt, 0)
		rec.slug = stmt_col_text_dup(stmt, 1, context.allocator)
		rec.name = stmt_col_text_dup(stmt, 2, context.allocator)
		rec.version = stmt_col_text_dup(stmt, 3, context.allocator)
		rec.description = stmt_col_text_dup(stmt, 4, context.allocator)
		rec.extends = stmt_col_text_dup(stmt, 5, context.allocator)
		rec.manifest = stmt_col_text_dup(stmt, 6, context.allocator)
		rec.template_source = stmt_col_text_dup(stmt, 7, context.allocator)
		rec.template_hash = stmt_col_text_dup(stmt, 8, context.allocator)
		rec.builtin = sqlite3_column_int64(stmt, 9) != 0
		append(&out, rec)
	}
	res := make([]Theme_Record, len(out))
	copy(res, out[:])
	return res
}
