#+build !js
package app

import "core:strings"

theme_compile_css :: proc(slug, manifest_text, extra_css: string) -> (css: string, manifest: Theme_Manifest, err: string) {
	manifest, err = theme_resolve_manifest(slug, manifest_text)
	if len(err) > 0 do return "", manifest, err
	b := strings.builder_make()
	theme_tokens_css_into(&b, slug, manifest.tokens)
	if len(extra_css) > 0 do strings.write_string(&b, extra_css)
	return strings.to_string(b), manifest, ""
}

is_root_selector :: proc(sel: string) -> bool {
	return strings.equal_fold(sel, ":root") || strings.equal_fold(sel, "html") || strings.equal_fold(sel, "body")
}

css_scope_rule_list_into :: proc(out: ^strings.Builder, prefix, selectors: string) {
	s := strings.trim_space(selectors)
	start := 0
	first := true
	for i := 0; i <= len(s); i += 1 {
		if i == len(s) || s[i] == ',' {
			sel := strings.trim_space(s[start:i])
			start = i + 1
			if len(sel) == 0 do continue
			if !first do strings.write_string(out, ", ")
			first = false
			strings.write_string(out, prefix)
			if !is_root_selector(sel) {
				strings.write_byte(out, ' ')
				strings.write_string(out, sel)
			}
		}
	}
}

css_scope_into :: proc(out: ^strings.Builder, css, prefix: string) {
	i := 0
	n := len(css)
	for i < n {
		for i < n {
			if css[i] == ' ' || css[i] == '\t' || css[i] == '\n' || css[i] == '\r' { i += 1; continue }
			if strings.has_prefix(css[i:], "/*") {
				end := strings.index(css[i + 2:], "*/")
				if end < 0 { i = n; break }
				i += 2 + end + 2
				continue
			}
			break
		}
		if i >= n do break
		open := strings.index_byte(css[i:], '{')
		if open < 0 do break
		open += i
		header := strings.trim_space(css[i:open])
		depth := 1
		j := open + 1
		for j < n && depth > 0 {
			if css[j] == '{' do depth += 1
			else if css[j] == '}' do depth -= 1
			if depth == 0 do break
			j += 1
		}
		if depth != 0 do break
		body := css[open + 1:j]
		i = j + 1
		if strings.has_prefix(header, "@media") || strings.has_prefix(header, "@supports") || strings.has_prefix(header, "@layer") || strings.has_prefix(header, "@container") {
			strings.write_string(out, header)
			strings.write_string(out, " {\n")
			css_scope_into(out, body, prefix)
			strings.write_string(out, "}\n")
		} else if strings.has_prefix(header, "@keyframes") || strings.has_prefix(header, "@-webkit-keyframes") || strings.has_prefix(header, "@font-face") || strings.has_prefix(header, "@page") {
			strings.write_string(out, header)
			strings.write_string(out, " {")
			strings.write_string(out, body)
			strings.write_string(out, "}\n")
		} else {
			css_scope_rule_list_into(out, prefix, header)
			strings.write_string(out, " {")
			strings.write_string(out, body)
			strings.write_string(out, "}\n")
		}
	}
}
