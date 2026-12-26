#+build !js
package app

import "core:strings"

theme_compile_css :: proc(slug, manifest_text, extra_css: string) -> (css: string, manifest: Theme_Manifest, err: string) {
	manifest, err = theme_resolve_manifest(slug, manifest_text)
	if len(err) > 0 do return "", manifest, err
	b := strings.builder_make()
	strings.write_string(&b, theme_tokens_css(slug, manifest.tokens))
	if len(extra_css) > 0 do strings.write_string(&b, extra_css)
	return strings.to_string(b), manifest, ""
}

css_scope_rule_list :: proc(prefix, selectors: string) -> string {
	b := strings.builder_make()
	s := strings.trim_space(selectors)
	start := 0
	for i := 0; i <= len(s); i += 1 {
		if i == len(s) || s[i] == ',' {
			sel := strings.trim_space(s[start:i])
			start = i + 1
			if len(sel) == 0 do continue
			if strings.builder_len(b) > 0 do strings.write_string(&b, ", ")
			low := strings.to_lower(sel, context.allocator)
			root_sel := low == ":root" || low == "html" || low == "body"
			strings.write_string(&b, prefix)
			if !root_sel {
				strings.write_byte(&b, ' ')
				strings.write_string(&b, sel)
			}
		}
	}
	return strings.to_string(b)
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
			scoped := css_scope_rule_list(prefix, header)
			strings.write_string(out, scoped)
			strings.write_string(out, " {")
			strings.write_string(out, body)
			strings.write_string(out, "}\n")
		}
	}
}
