#+build !js
package app

import "core:fmt"
import "core:os"
import "core:strings"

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
