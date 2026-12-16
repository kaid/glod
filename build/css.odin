package build

import "core:fmt"
import "core:slice"
import "core:strings"

Generate_Options :: struct {
	preflight:             bool,
	theme_css:             string,
	unlayered_utilities:   bool,
}

Generate_Result :: struct {
	css:   string,
	rules: int,
}

Generated_Rule :: struct {
	token:       string,
	rule:        string,
	media_level: int,
	state_rank:  int,
	priority:    int,
}

parse_variants :: proc(token: string) -> (mods: [dynamic]string, base: string, ok: bool) {
	depth := 0
	start := 0
	for i in 0..<len(token) {
		ch := token[i]
		if ch == '[' || ch == '(' do depth += 1
		else if ch == ']' || ch == ')' {
			if depth > 0 do depth -= 1
		} else if ch == ':' && depth == 0 {
			seg := token[start:i]
			if len(seg) == 0 do return nil, "", false
			append(&mods, seg)
			start = i + 1
		}
	}
	base = token[start:]
	if len(base) == 0 do return nil, "", false
	if strings.contains(base, "/") && len(base) > 80 do return nil, "", false
	return mods, base, true
}

css_escape_ident :: proc(class: string) -> string {
	b := strings.builder_make()
	for i in 0..<len(class) {
		ch := class[i]
		is_safe := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_'
		if is_safe {
			strings.write_byte(&b, ch)
		} else {
			strings.write_byte(&b, '\\')
			strings.write_byte(&b, ch)
		}
	}
	return strings.to_string(b)
}

media_query_for_level :: proc(level: int) -> string {
	switch level {
	case 1: return "@media (min-width: 40rem)"  // sm 640px
	case 2: return "@media (min-width: 48rem)"  // md 768px
	case 3: return "@media (min-width: 64rem)"  // lg 1024px
	case 4: return "@media (min-width: 80rem)"  // xl 1280px
	case 5: return "@media (min-width: 96rem)"  // 2xl 1536px
	}
	return ""
}

escape_attr_value :: proc(value: string) -> string {
	v := value
	if len(v) >= 2 && (v[0] == '"' || v[0] == '\'') && v[len(v)-1] == v[0] do v = v[1:len(v)-1]
	b := strings.builder_make()
	for i in 0..<len(v) {
		if v[i] == '"' || v[i] == '\\' do strings.write_byte(&b, '\\')
		strings.write_byte(&b, v[i])
	}
	return strings.to_string(b)
}

attr_query_selector :: proc(prefix: string, raw: string) -> (string, bool) {
	inner := raw
	if inner_val, ok := arbitrary_inner(raw); ok do inner = inner_val
	inner = strings.trim_space(inner)
	if len(inner) == 0 do return "", false
	if eq := strings.index_byte(inner, '='); eq > 0 {
		attr := strings.trim_space(inner[:eq])
		val := strings.trim_space(inner[eq + 1:])
		if len(attr) == 0 do return "", false
		return fmt.aprintf("[%s%s=\"%s\"]", prefix, attr, escape_attr_value(val)), true
	}
	return fmt.aprintf("[%s%s]", prefix, inner), true
}

apply_modifier :: proc(mod: string, prefix: ^strings.Builder, suffix: ^strings.Builder, media_level: ^int, state_rank: ^int) -> bool {
	switch mod {
	case "hover", "focus", "focus-visible", "focus-within", "active", "disabled", "checked", "visited",
	     "placeholder-shown", "required", "valid", "invalid", "read-only", "empty", "enabled":
		strings.write_byte(suffix, ':')
		strings.write_string(suffix, mod)
		state_rank^ = max(state_rank^, 1)
		return true
	case "first":
		strings.write_string(suffix, ":first-child"); state_rank^ = max(state_rank^, 1); return true
	case "last":
		strings.write_string(suffix, ":last-child"); state_rank^ = max(state_rank^, 1); return true
	case "odd":
		strings.write_string(suffix, ":nth-child(odd)"); state_rank^ = max(state_rank^, 1); return true
	case "even":
		strings.write_string(suffix, ":nth-child(even)"); state_rank^ = max(state_rank^, 1); return true
	case "placeholder":
		strings.write_string(suffix, "::placeholder"); state_rank^ = max(state_rank^, 1); return true
	case "before":
		strings.write_string(suffix, "::before"); state_rank^ = max(state_rank^, 1); return true
	case "after":
		strings.write_string(suffix, "::after"); state_rank^ = max(state_rank^, 1); return true
	case "file":
		strings.write_string(suffix, "::file-selector-button"); state_rank^ = max(state_rank^, 1); return true
	case "open":
		strings.write_string(suffix, "[open]"); state_rank^ = max(state_rank^, 1); return true
	case "dark":
		strings.write_string(prefix, ".dark ")
		state_rank^ = max(state_rank^, 2)
		return true
	case "sm":
		media_level^ = max(media_level^, 1); return true
	case "md":
		media_level^ = max(media_level^, 2); return true
	case "lg":
		media_level^ = max(media_level^, 3); return true
	case "xl":
		media_level^ = max(media_level^, 4); return true
	case "2xl":
		media_level^ = max(media_level^, 5); return true
	case "group-hover":
		strings.write_string(prefix, ".group:hover "); state_rank^ = max(state_rank^, 1); return true
	case "group-focus":
		strings.write_string(prefix, ".group:focus "); state_rank^ = max(state_rank^, 1); return true
	case "group-active":
		strings.write_string(prefix, ".group:active "); state_rank^ = max(state_rank^, 1); return true
	case "peer-checked":
		strings.write_string(prefix, ".peer:checked ~ "); state_rank^ = max(state_rank^, 2); return true
	case "peer-focus":
		strings.write_string(prefix, ".peer:focus ~ "); state_rank^ = max(state_rank^, 2); return true
	case "peer-disabled":
		strings.write_string(prefix, ".peer:disabled ~ "); state_rank^ = max(state_rank^, 2); return true
	}
	if strings.has_prefix(mod, "data-") {
		sel, ok := attr_query_selector("data-", mod[len("data-"):])
		if !ok do return false
		strings.write_string(suffix, sel)
		state_rank^ = max(state_rank^, 1)
		return true
	}
	if strings.has_prefix(mod, "aria-") {
		rest := mod[len("aria-"):]
		if strings.has_prefix(rest, "[") {
			sel, ok := attr_query_selector("aria-", rest)
			if !ok do return false
			strings.write_string(suffix, sel)
		} else {
			strings.write_string(suffix, fmt.aprintf("[aria-%s=\"true\"]", rest))
		}
		state_rank^ = max(state_rank^, 1)
		return true
	}
	if strings.has_prefix(mod, "group-data-") {
		sel, ok := attr_query_selector("data-", mod[len("group-data-"):])
		if !ok do return false
		strings.write_string(prefix, fmt.aprintf(".group%s ", sel))
		state_rank^ = max(state_rank^, 1)
		return true
	}
	return false
}

generate_css :: proc(candidates: []string, opts := Generate_Options{}) -> Generate_Result {
	seen := make(map[string]bool)
	defer delete(seen)
	rules := make([dynamic]Generated_Rule)
	defer delete(rules)
	needs_animations := false

	for raw_token in candidates {
		token := strings.trim_space(raw_token)
		if len(token) == 0 do continue
		if token in seen do continue
		seen[strings.clone(token, context.temp_allocator)] = true
		mods, base, vok := parse_variants(token)
		if !vok do continue
		decl := apply_utility(base)
		if !decl.ok do continue

		prefix_b := strings.builder_make()
		suffix_b := strings.builder_make()
		media_level := 0
		state_rank := 0
		mods_ok := true
		for mod in mods {
			if !apply_modifier(mod, &prefix_b, &suffix_b, &media_level, &state_rank) {
				mods_ok = false
				break
			}
		}
		if !mods_ok do continue
		if strings.has_prefix(base, "animate-") do needs_animations = true

		selector := strings.builder_make()
		strings.write_string(&selector, strings.to_string(prefix_b))
		strings.write_byte(&selector, '.')
		strings.write_string(&selector, css_escape_ident(token))
		strings.write_string(&selector, strings.to_string(suffix_b))
		rule_b := strings.builder_make()
		strings.write_string(&rule_b, strings.to_string(selector))
		strings.write_string(&rule_b, decl.selector_suffix)
		strings.write_string(&rule_b, " { ")
		strings.write_string(&rule_b, decl.decls)
		strings.write_string(&rule_b, "}\n")
		rule := strings.to_string(rule_b)
		delete(mods)
		append(&rules, Generated_Rule{
			token = strings.clone(token, context.allocator),
			rule = rule,
			media_level = media_level,
			state_rank = state_rank,
			priority = decl.priority,
		})
	}

	slice.sort_by(rules[:], proc(a, b: Generated_Rule) -> bool {
		if a.media_level != b.media_level do return a.media_level < b.media_level
		if a.state_rank != b.state_rank do return a.state_rank < b.state_rank
		if a.priority != b.priority do return a.priority < b.priority
		return a.token < b.token
	})

	out := strings.builder_make()
	if opts.unlayered_utilities {
		strings.write_string(&out, "@layer rune.theme, rune.base;\n")
	} else {
		strings.write_string(&out, "@layer rune.theme, rune.base, rune.utilities;\n")
	}
	strings.write_string(&out, THEME_DEFAULT)
	strings.write_byte(&out, '\n')
	if len(opts.theme_css) > 0 {
		strings.write_string(&out, opts.theme_css)
		strings.write_byte(&out, '\n')
	}
	if opts.preflight {
		strings.write_string(&out, PREFLIGHT_CSS)
		strings.write_byte(&out, '\n')
	}
	if !opts.unlayered_utilities do strings.write_string(&out, "@layer rune.utilities {\n")
	indent := opts.unlayered_utilities ? "" : "  "
	if len(rules) > 0 {
		current_media := 0
		for r in rules {
			if r.media_level != current_media {
				if current_media > 0 do strings.write_string(&out, "}\n")
				current_media = r.media_level
				if current_media > 0 {
					strings.write_string(&out, media_query_for_level(current_media))
					strings.write_string(&out, " {\n")
				}
			}
			if current_media > 0 do strings.write_string(&out, indent)
			strings.write_string(&out, r.rule)
		}
		if current_media > 0 do strings.write_string(&out, "}\n")
	}
	if needs_animations {
		strings.write_string(&out, "@keyframes rune-spin { to { transform: rotate(360deg); } }\n")
		strings.write_string(&out, "@keyframes rune-ping { 75%, 100% { transform: scale(2); opacity: 0; } }\n")
		strings.write_string(&out, "@keyframes rune-pulse { 50% { opacity: 0.5; } }\n")
		strings.write_string(&out, "@keyframes rune-bounce { 0%, 100% { transform: translateY(-25%); animation-timing-function: cubic-bezier(0.8,0,1,1); } 50% { transform: none; animation-timing-function: cubic-bezier(0,0,0.2,1); } }\n")
	}
	if !opts.unlayered_utilities do strings.write_string(&out, "}\n")

	for r in rules {
		delete(r.token)
		delete(r.rule)
	}
	return Generate_Result{css = strings.to_string(out), rules = len(rules)}
}
