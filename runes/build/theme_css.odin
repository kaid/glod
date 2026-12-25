package build

import "core:fmt"
import "core:strings"

// CSS-first theme configuration (Tailwind v4 / shadcn style):
//
//   @theme inline {
//     --color-brand: var(--brand);
//     --color-surface: #f8fafc;
//     --radius-md: 0.5rem;
//   }
//   @utility custom-scrollbar {
//     scrollbar-width: thin;
//   }
//
// Theme variables are emitted as :root custom properties. `--color-<name>`
// tokens register additional color utilities (`bg-<name>`, `text-<name>`,
// `border-<name>`, `ring-<name>`, ...). With `inline`, the value is inlined
// into the generated utility; otherwise the utility references
// `var(--color-<name>)`. `@utility <name> { ... }` registers a tree-shaken
// custom utility that participates in variants (`hover:name`, `md:name`, ...).

@(private = "file")
theme_is_space :: proc(ch: u8) -> bool {
	return ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r'
}

@(private = "file")
theme_skip_string :: proc(s: string, i: int) -> int {
	quote := s[i]
	pos := i + 1
	for pos < len(s) {
		if s[pos] == '\\' && pos + 1 < len(s) {
			pos += 2
			continue
		}
		if s[pos] == quote do return pos + 1
		pos += 1
	}
	return pos
}

@(private = "file")
theme_skip_comment :: proc(s: string, i: int) -> int {
	j := strings.index(s[i + 2:], "*/")
	if j < 0 do return len(s)
	return i + 2 + j + 2
}

@(private = "file")
theme_token_name_valid :: proc(name: string) -> bool {
	if len(name) == 0 do return false
	for i in 0..<len(name) {
		ch := name[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_'
		if !ok do return false
	}
	return true
}

@(private = "file")
theme_property_valid :: proc(prop: string) -> bool {
	if len(prop) == 0 do return false
	for i in 0..<len(prop) {
		ch := prop[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_'
		if !ok do return false
	}
	return true
}

@(private = "file")
theme_split_decl :: proc(decl: string) -> (prop, val: string, ok: bool) {
	raw := strings.trim_space(decl)
	if len(raw) == 0 do return "", "", false
	colon := strings.index_byte(raw, ':')
	if colon <= 0 do return "", "", false
	prop = strings.trim_space(raw[:colon])
	val = strings.trim_space(raw[colon + 1:])
	if len(prop) == 0 || len(val) == 0 do return "", "", false
	if strings.contains(val, ";") || strings.contains(val, "{") || strings.contains(val, "}") do return "", "", false
	return prop, val, true
}

@(private = "file")
theme_split_top_level :: proc(inner: string, callback: proc(decl: string, user: rawptr), user: rawptr) {
	start := 0
	paren := 0
	pos := 0
	for pos <= len(inner) {
		if pos == len(inner) {
			callback(inner[start:pos], user)
			break
		}
		ch := inner[pos]
		if ch == '/' && pos + 1 < len(inner) && inner[pos + 1] == '*' {
			pos = theme_skip_comment(inner, pos)
			continue
		}
		if ch == '"' || ch == '\'' {
			pos = theme_skip_string(inner, pos)
			continue
		}
		if ch == '(' do paren += 1
		else if ch == ')' && paren > 0 do paren -= 1
		if ch == ';' && paren == 0 {
			callback(inner[start:pos], user)
			start = pos + 1
		}
		pos += 1
	}
}

Theme_Tokens :: struct {
	colors:   map[string]string,
	radii:    map[string]string,
	shadows:  map[string]string,
	fonts:    map[string]string,
	spacings:    map[string]string,
	breakpoints: map[string]string,
	easings:     map[string]string,
	animations:  map[string]string,
	leadings:    map[string]string,
	containers:  map[string]string,
	variants:    map[string]string,
}

Theme_Decl_Context :: struct {
	inline_flag: bool,
	out:         ^strings.Builder,
	tokens:      ^Theme_Tokens,
}

@(private = "file")
theme_add_theme_decl :: proc(decl: string, user: rawptr) {
	ctx := cast(^Theme_Decl_Context)user
	prop, val, ok := theme_split_decl(decl)
	if !ok do return
	if !strings.has_prefix(prop, "--") || len(prop) <= 2 do return
	if !theme_token_name_valid(prop[2:]) do return
	strings.write_string(ctx.out, "\t")
	strings.write_string(ctx.out, prop)
	strings.write_string(ctx.out, ": ")
	strings.write_string(ctx.out, val)
	strings.write_string(ctx.out, ";\n")
	register_family :: proc(prefix: string, prop, val: string, inline_flag: bool, target: ^map[string]string) {
		if !strings.has_prefix(prop, prefix) do return
		name := prop[len(prefix):]
		if !theme_token_name_valid(name) do return
		resolved := inline_flag ? val : fmt.aprintf("var(%s)", prop)
		target^[strings.clone(name, context.allocator)] = strings.clone(resolved, context.allocator)
	}
	register_family("--color-", prop, val, ctx.inline_flag, &ctx.tokens.colors)
	register_family("--radius-", prop, val, ctx.inline_flag, &ctx.tokens.radii)
	register_family("--shadow-", prop, val, ctx.inline_flag, &ctx.tokens.shadows)
	register_family("--font-", prop, val, ctx.inline_flag, &ctx.tokens.fonts)
	register_family("--spacing-", prop, val, ctx.inline_flag, &ctx.tokens.spacings)
	register_family("--breakpoint-", prop, val, true, &ctx.tokens.breakpoints)
	register_family("--ease-", prop, val, ctx.inline_flag, &ctx.tokens.easings)
	register_family("--animate-", prop, val, ctx.inline_flag, &ctx.tokens.animations)
	register_family("--leading-", prop, val, ctx.inline_flag, &ctx.tokens.leadings)
	register_family("--container-", prop, val, true, &ctx.tokens.containers)
}

Utility_Decl_Context :: struct {
	out:       ^strings.Builder,
	tokens:    ^Theme_Tokens,
	utilities: ^map[string]string,
}

@(private = "file")
theme_add_utility_decl :: proc(decl: string, user: rawptr) {
	ctx := cast(^Utility_Decl_Context)user
	raw := strings.trim_space(decl)
	if strings.has_prefix(raw, "@apply ") || strings.has_prefix(raw, "@apply\t") || strings.has_prefix(raw, "@apply\n") {
		rest := raw[len("@apply"):]
		for tok in strings.split(rest, " ", context.temp_allocator) {
			name := strings.trim_space(tok)
			if len(name) == 0 do continue
			if strings.index_byte(name, ':') >= 0 do continue
			rd := apply_utility(name, ctx.tokens, ctx.utilities)
			if !rd.ok || len(rd.selector_suffix) > 0 do continue
			strings.write_string(ctx.out, rd.decls)
		}
		return
	}
	prop, val, ok := theme_split_decl(raw)
	if !ok do return
	if !theme_property_valid(prop) do return
	strings.write_string(ctx.out, prop)
	strings.write_string(ctx.out, ": ")
	strings.write_string(ctx.out, val)
	strings.write_string(ctx.out, "; ")
}

@(private = "file")
theme_find_block_end :: proc(css: string, open_brace: int) -> int {
	depth := 0
	pos := open_brace
	n := len(css)
	for pos < n {
		ch := css[pos]
		if ch == '/' && pos + 1 < n && css[pos + 1] == '*' {
			pos = theme_skip_comment(css, pos)
			continue
		}
		if ch == '"' || ch == '\'' {
			pos = theme_skip_string(css, pos)
			continue
		}
		if ch == '{' do depth += 1
		else if ch == '}' {
			depth -= 1
			if depth == 0 do return pos
		}
		pos += 1
	}
	return -1
}


@(private = "file")
theme_scope_valid :: proc(sel: string) -> bool {
	if len(sel) == 0 do return false
	for i in 0..<len(sel) {
		ch := sel[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') ||
			ch == '.' || ch == '#' || ch == '-' || ch == '_' || ch == '[' || ch == ']' || ch == '=' || ch == '"' || ch == ':' || ch == '*'
		if !ok do return false
	}
	return true
}


// Convert Tailwind-style comma selector lists on @custom-variant into a single
// :is() selector when every branch is a pseudo attached to `&`:
//   @custom-variant hocus (&:hover, &:focus)
//   -> &:is(:hover, :focus)
@(private = "file")
theme_normalize_custom_variant_selector :: proc(sel: string) -> string {
	if strings.index_byte(sel, ',') < 0 do return sel
	parts := make([dynamic]string)
	defer delete(parts)
	start := 0
	depth := 0
	for i in 0..<len(sel) {
		ch := sel[i]
		if ch == '(' || ch == '[' do depth += 1
		else if ch == ')' || ch == ']' {
			if depth > 0 do depth -= 1
		} else if ch == ',' && depth == 0 {
			append(&parts, strings.trim_space(sel[start:i]))
			start = i + 1
		}
	}
	append(&parts, strings.trim_space(sel[start:]))
	if len(parts) < 2 do return sel
	for part in parts {
		if len(part) < 2 || part[0] != '&' || part[1] != ':' do return sel
		if strings.index_byte(part[1:], '&') >= 0 do return sel
	}
	b := strings.builder_make()
	strings.write_string(&b, "&:is(")
	for part, i in parts {
		if i > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, part[1:])
	}
	strings.write_byte(&b, ')')
	return strings.to_string(b)
}

// Parse @theme / @theme inline / @utility blocks from theme CSS. Returns the
// remaining CSS (with @theme blocks replaced by :root custom properties and
// @utility blocks removed) plus registered color tokens and custom utilities.
extract_theme_css :: proc(css: string) -> (out_css: string, tokens: Theme_Tokens, utilities: map[string]string) {
	tokens.colors = make(map[string]string)
	tokens.radii = make(map[string]string)
	tokens.shadows = make(map[string]string)
	tokens.fonts = make(map[string]string)
	tokens.spacings = make(map[string]string)
	tokens.variants = make(map[string]string)
	tokens.breakpoints = make(map[string]string)
	tokens.easings = make(map[string]string)
	tokens.animations = make(map[string]string)
	tokens.leadings = make(map[string]string)
	tokens.containers = make(map[string]string)
	utilities = make(map[string]string)
	b := strings.builder_make()
	i := 0
	n := len(css)
	for i < n {
		at := -1
		kind := 0 // 1 = @theme, 2 = @utility
		j := i
		for j < n {
			if css[j] == '/' && j + 1 < n && css[j + 1] == '*' {
				j = theme_skip_comment(css, j)
				continue
			}
			if css[j] == '"' || css[j] == '\'' {
				j = theme_skip_string(css, j)
				continue
			}
			if css[j] == '@' {
				prev_ok := j == 0 || !theme_token_name_valid(css[j - 1:j])
				if strings.has_prefix(css[j:], "@theme") {
					after := j + len("@theme")
					next_ok := after >= n || theme_is_space(css[after]) || css[after] == '{'
					if prev_ok && next_ok {
						at = j
						kind = 1
						break
					}
				} else if strings.has_prefix(css[j:], "@utility") {
					after := j + len("@utility")
					next_ok := after >= n || theme_is_space(css[after]) || css[after] == '{'
					if prev_ok && next_ok {
						at = j
						kind = 2
						break
					}
				} else if strings.has_prefix(css[j:], "@custom-variant") {
					after := j + len("@custom-variant")
					next_ok := after >= n || theme_is_space(css[after])
					if prev_ok && next_ok {
						at = j
						kind = 3
						break
					}
				}
			}
			j += 1
		}
		if at < 0 {
			strings.write_string(&b, css[i:])
			break
		}
		strings.write_string(&b, css[i:at])
		if kind == 3 {
			k := at + len("@custom-variant")
			for k < n && theme_is_space(css[k]) do k += 1
			name_start := k
			for k < n && !theme_is_space(css[k]) do k += 1
			name := css[name_start:k]
			for k < n && theme_is_space(css[k]) do k += 1
			sel_start := k
			paren := 0
			found_end := -1
			for k < n {
				ch := css[k]
				if ch == '/' && k + 1 < n && css[k + 1] == '*' {
					k = theme_skip_comment(css, k)
					continue
				}
				if ch == '"' || ch == '\'' {
					k = theme_skip_string(css, k)
					continue
				}
				if ch == '(' do paren += 1
				else if ch == ')' && paren > 0 do paren -= 1
				if ch == ';' && paren == 0 {
					found_end = k
					break
				}
				k += 1
			}
			if found_end < 0 || !theme_token_name_valid(name) {
				strings.write_string(&b, "@custom-variant")
				i = at + len("@custom-variant")
				continue
			}
			sel := strings.trim_space(css[sel_start:found_end])
			if len(sel) >= 2 && sel[0] == '(' && sel[len(sel) - 1] == ')' {
				sel = strings.trim_space(sel[1:len(sel) - 1])
			}
			// Normalize Tailwind-style underscores to spaces in the selector.
			norm_b := strings.builder_make()
			for pos in 0..<len(sel) {
				ch := sel[pos]
				if ch == '_' do strings.write_byte(&norm_b, ' ')
				else do strings.write_byte(&norm_b, ch)
			}
			norm_sel := theme_normalize_custom_variant_selector(strings.to_string(norm_b))
			if strings.index_byte(norm_sel, '&') >= 0 {
				variants_prev, had := tokens.variants[name]
				_ = variants_prev
				_ = had
				tokens.variants[strings.clone(name, context.allocator)] = strings.clone(norm_sel, context.allocator)
			}
			i = found_end + 1
			continue
		}
		if kind == 2 {
			k := at + len("@utility")
			for k < n && theme_is_space(css[k]) do k += 1
			name_start := k
			for k < n && !theme_is_space(css[k]) && css[k] != '{' do k += 1
			name := css[name_start:k]
			for k < n && theme_is_space(css[k]) do k += 1
			if len(name) == 0 || !theme_token_name_valid(name) || k >= n || css[k] != '{' {
				strings.write_string(&b, "@utility")
				i = at + len("@utility")
				continue
			}
			end := theme_find_block_end(css, k)
			if end < 0 {
				strings.write_string(&b, css[at:])
				break
			}
			decl_b := strings.builder_make()
			uctx := Utility_Decl_Context{out = &decl_b, tokens = &tokens, utilities = &utilities}
			theme_split_top_level(css[k + 1:end], theme_add_utility_decl, &uctx)
			decls := strings.trim_space(strings.to_string(decl_b))
			if len(decls) > 0 {
				if prev, exists := utilities[name]; exists {
					fmt.eprintfln("rune: warning: duplicate @utility %q (last definition wins)", name)
					delete(prev)
				}
				utilities[strings.clone(name, context.allocator)] = strings.concatenate([]string{decls, " "}, context.allocator)
			}
			strings.builder_destroy(&decl_b)
			i = end + 1
			continue
		}
		k := at + len("@theme")
		inline_flag := false
		scope := ""
		for k < n && theme_is_space(css[k]) do k += 1
		for k < n && css[k] != '{' {
			tok_start := k
			for k < n && !theme_is_space(css[k]) && css[k] != '{' do k += 1
			tok := css[tok_start:k]
			if tok == "inline" {
				inline_flag = true
			} else if len(scope) == 0 && theme_scope_valid(tok) {
				scope = tok
			} else {
				scope = ""
				inline_flag = false
				break
			}
			for k < n && theme_is_space(css[k]) do k += 1
		}
		if k >= n || css[k] != '{' {
			strings.write_string(&b, "@theme")
			i = at + len("@theme")
			continue
		}
		end := theme_find_block_end(css, k)
		if end < 0 {
			strings.write_string(&b, css[at:])
			break
		}
		decl_b := strings.builder_make()
		ctx := Theme_Decl_Context{inline_flag = inline_flag, out = &decl_b, tokens = &tokens}
		theme_split_top_level(css[k + 1:end], theme_add_theme_decl, &ctx)
		if strings.builder_len(decl_b) > 0 {
			strings.write_string(&b, len(scope) > 0 ? scope : ":root")
			strings.write_string(&b, " {\n")
			strings.write_string(&b, strings.to_string(decl_b))
			strings.write_string(&b, "}\n")
		}
		strings.builder_destroy(&decl_b)
		i = end + 1
	}
	return strings.to_string(b), tokens, utilities
}
