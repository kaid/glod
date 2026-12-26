#+build !js
package app

import "core:fmt"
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
