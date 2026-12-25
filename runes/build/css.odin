package build

import "core:fmt"
import "core:slice"
import "core:strings"

Generate_Options :: struct {
	preflight:             bool,
	theme_css:             string,
	unlayered_utilities:   bool,
	theme_package:         bool,
}

Generate_Result :: struct {
	css:   string,
	rules: int,
}

Generated_Rule :: struct {
	token:       string,
	rule:        string,
	media_level: int,
	media_query: string,
	containers:  [dynamic]string,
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


// Tailwind-style arbitrary selector variants: [&>svg]:size-4, [&_svg]:size-4,
// [.parent_&]:block, [&>summary::-webkit-details-marker]:hidden. Underscores
// become spaces (escape with \_); exactly one & marks where the utility class
// selector is inserted.
arbitrary_selector_inner :: proc(raw: string) -> (string, bool) {
	if len(raw) < 2 || raw[0] != '[' || raw[len(raw)-1] != ']' do return "", false
	inner := raw[1:len(raw)-1]
	b := strings.builder_make()
	for i := 0; i < len(inner); i += 1 {
		ch := inner[i]
		if ch == '\\' && i + 1 < len(inner) && inner[i+1] == '_' {
			strings.write_byte(&b, '_')
			i += 1
			continue
		}
		if ch == '_' {
			strings.write_byte(&b, ' ')
			continue
		}
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') ||
			ch == '-' || ch == ' ' || ch == '>' || ch == '+' || ch == '~' || ch == '.' || ch == '#' ||
			ch == '[' || ch == ']' || ch == '=' || ch == '"' || ch == '\'' || ch == ':' || ch == '*' ||
			ch == '(' || ch == ')' || ch == '&' || ch == '%' || ch == '/' || ch == ','
		if !ok do return "", false
		strings.write_byte(&b, ch)
	}
	return strings.to_string(b), true
}


apply_selector_variant :: proc(selector: string, prefix: ^strings.Builder, suffix: ^strings.Builder) -> bool {
	amp := strings.index_byte(selector, '&')
	if amp < 0 do return false
	after := selector[amp+1:]
	if strings.index_byte(after, '&') >= 0 do return false
	before := selector[:amp]
	if len(before) > 0 do strings.write_string(prefix, before)
	if len(after) > 0 do strings.write_string(suffix, after)
	return true
}

apply_modifier :: proc(mod: string, prefix: ^strings.Builder, suffix: ^strings.Builder, media_level: ^int, media_query: ^string, state_rank: ^int, custom_variants: ^map[string]string = nil, custom_breakpoints: ^map[string]string = nil, custom_containers: ^map[string]string = nil, containers: ^[dynamic]string = nil) -> bool {
	set_media :: proc(level: int, query: string, media_level: ^int, media_query: ^string) {
		media_level^ = max(media_level^, level)
		if len(media_query^) == 0 {
			media_query^ = query
		} else if !strings.contains(media_query^, query) {
			q := strings.trim_prefix(media_query^, "@media ")
			media_query^ = strings.concatenate([]string{"@media ", q, " and ", strings.trim_prefix(query, "@media ")}, context.allocator)
		}
	}
	if custom_breakpoints != nil {
		if bp, ok := custom_breakpoints^[mod]; ok {
			q := fmt.aprintf("@media (min-width: %s)", bp)
			set_media(6, q, media_level, media_query)
			return true
		}
	}
	if custom_containers != nil && len(mod) > 1 && mod[0] == '@' {
		name := mod[1:]
		// allow @container-name/breakpoint syntax like @main/sm
		container_name := ""
		key := name
		if slash := strings.index_byte(name, '/'); slash > 0 {
			container_name = name[:slash]
			key = name[slash+1:]
		}
		container_value := ""
		is_max := false
		rest := key
		if strings.has_prefix(key, "max-") {
			is_max = true
			rest = key[len("max-"):]
		} else if strings.has_prefix(key, "min-") {
			rest = key[len("min-"):]
		}
		if inner, oka := arbitrary_selector_inner(rest); oka && len(inner) > 0 {
			container_value = inner
		} else if cv, okc := custom_containers^[rest]; okc {
			container_value = cv
		}
		if len(container_value) > 0 {
			cond := is_max ? fmt.aprintf("(max-width: %s)", container_value) : fmt.aprintf("(min-width: %s)", container_value)
			head := container_name != "" ? fmt.aprintf("@container %s", container_name) : "@container"
			q := fmt.aprintf("%s %s", head, cond)
			media_level^ = max(media_level^, 30)
			if containers == nil {
				if len(media_query^) == 0 { media_query^ = q; return true }
				return false
			}
			// Same named/unnamed container conditions combine with `and`.
			if len(containers^) > 0 {
				last := containers^[len(containers^)-1]
				open := strings.index_byte(last, '(')
				existing_head := open > 0 ? strings.trim_space(last[:open]) : ""
				if existing_head == head {
					containers^[len(containers^)-1] = strings.concatenate([]string{last, " and ", cond}, context.allocator)
					return true
				}
			}
			// Different named containers become nested @container wrappers.
			append(containers, q)
			return true
		}
	}
	if custom_variants != nil {
		if sel, ok := custom_variants^[mod]; ok {
			if apply_selector_variant(sel, prefix, suffix) {
				state_rank^ = max(state_rank^, 1)
				return true
			}
		}
	}
	switch mod {
	case "hover", "focus", "focus-visible", "focus-within", "active", "disabled", "checked", "visited",
	     "placeholder-shown", "required", "valid", "invalid", "read-only", "empty", "enabled",
	     "selected", "indeterminate", "autofill", "read-write", "user-valid", "user-invalid",
	     "in-range", "out-of-range":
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
		set_media(1, "@media (min-width: 40rem)", media_level, media_query); return true
	case "md":
		set_media(2, "@media (min-width: 48rem)", media_level, media_query); return true
	case "lg":
		set_media(3, "@media (min-width: 64rem)", media_level, media_query); return true
	case "xl":
		set_media(4, "@media (min-width: 80rem)", media_level, media_query); return true
	case "2xl":
		set_media(5, "@media (min-width: 96rem)", media_level, media_query); return true
	case "max-sm":
		set_media(10, "@media (max-width: 39.999rem)", media_level, media_query); return true
	case "max-md":
		set_media(11, "@media (max-width: 47.999rem)", media_level, media_query); return true
	case "max-lg":
		set_media(12, "@media (max-width: 63.999rem)", media_level, media_query); return true
	case "max-xl":
		set_media(13, "@media (max-width: 79.999rem)", media_level, media_query); return true
	case "max-2xl":
		set_media(14, "@media (max-width: 95.999rem)", media_level, media_query); return true
	case "print":
		set_media(20, "@media print", media_level, media_query); return true
	case "motion-safe":
		set_media(21, "@media (prefers-reduced-motion: no-preference)", media_level, media_query); return true
	case "motion-reduce":
		set_media(22, "@media (prefers-reduced-motion: reduce)", media_level, media_query); return true
	case "portrait":
		set_media(23, "@media (orientation: portrait)", media_level, media_query); return true
	case "landscape":
		set_media(24, "@media (orientation: landscape)", media_level, media_query); return true
	case "rtl":
		strings.write_string(prefix, "[dir=\"rtl\"] "); return true
	case "ltr":
		strings.write_string(prefix, "[dir=\"ltr\"] "); return true
	case "group-hover":
		strings.write_string(prefix, ".group:hover "); state_rank^ = max(state_rank^, 1); return true
	case "group-focus":
		strings.write_string(prefix, ".group:focus "); state_rank^ = max(state_rank^, 1); return true
	case "group-focus-visible":
		strings.write_string(prefix, ".group:focus-visible "); state_rank^ = max(state_rank^, 1); return true
	case "group-focus-within":
		strings.write_string(prefix, ".group:focus-within "); state_rank^ = max(state_rank^, 1); return true
	case "group-open":
		strings.write_string(prefix, ".group[open] "); state_rank^ = max(state_rank^, 1); return true
	case "group-active":
		strings.write_string(prefix, ".group:active "); state_rank^ = max(state_rank^, 1); return true
	case "group-disabled":
		strings.write_string(prefix, ".group:disabled "); state_rank^ = max(state_rank^, 1); return true
	case "peer-checked":
		strings.write_string(prefix, ".peer:checked ~ "); state_rank^ = max(state_rank^, 2); return true
	case "peer-focus":
		strings.write_string(prefix, ".peer:focus ~ "); state_rank^ = max(state_rank^, 2); return true
	case "peer-focus-visible":
		strings.write_string(prefix, ".peer:focus-visible ~ "); state_rank^ = max(state_rank^, 2); return true
	case "peer-disabled":
		strings.write_string(prefix, ".peer:disabled ~ "); state_rank^ = max(state_rank^, 2); return true
	case "peer-open":
		strings.write_string(prefix, ".peer[open] ~ "); state_rank^ = max(state_rank^, 2); return true
	}
	if len(mod) >= 2 && mod[0] == '[' && mod[len(mod)-1] == ']' {
		inner, ok := arbitrary_selector_inner(mod)
		if !ok do return false
		amp := strings.index_byte(inner, '&')
		if amp < 0 do return false
		if !apply_selector_variant(inner, prefix, suffix) do return false
		state_rank^ = max(state_rank^, 1)
		return true
	}
	if strings.has_prefix(mod, "has-") {
		inner, ok := arbitrary_selector_inner(mod[len("has-"):])
		if !ok do return false
		strings.write_string(suffix, fmt.aprintf(":has(%s)", inner))
		state_rank^ = max(state_rank^, 1)
		return true
	}
	if strings.has_prefix(mod, "group-has-") {
		inner, ok := arbitrary_selector_inner(mod[len("group-has-"):])
		if !ok do return false
		strings.write_string(prefix, fmt.aprintf(".group:has(%s) ", inner))
		state_rank^ = max(state_rank^, 1)
		return true
	}
	if strings.has_prefix(mod, "peer-has-") {
		inner, ok := arbitrary_selector_inner(mod[len("peer-has-"):])
		if !ok do return false
		strings.write_string(prefix, fmt.aprintf(".peer:has(%s) ~ ", inner))
		state_rank^ = max(state_rank^, 2)
		return true
	}
	if strings.has_prefix(mod, "not-") {
		rest := mod[len("not-"):]
		pseudo := ""
		ok := true
		switch rest {
		case "hover", "focus", "focus-visible", "focus-within", "active", "disabled", "checked",
		     "visited", "placeholder-shown", "required", "valid", "invalid", "read-only", "empty",
		     "enabled", "selected", "indeterminate", "autofill", "read-write", "user-valid",
		     "user-invalid", "in-range", "out-of-range":
			pseudo = fmt.aprintf(":not(:%s)", rest)
		case "first": pseudo = ":not(:first-child)"
		case "last": pseudo = ":not(:last-child)"
		case "odd": pseudo = ":not(:nth-child(odd))"
		case "even": pseudo = ":not(:nth-child(even))"
		case "open": pseudo = ":not([open])"
		case:
			if strings.has_prefix(rest, "data-") {
				if sel, qok := attr_query_selector("data-", rest[len("data-"):]); qok {
					pseudo = fmt.aprintf(":not(%s)", sel)
				} else {
					ok = false
				}
			} else if strings.has_prefix(rest, "aria-") {
				if sel, qok := attr_query_selector("aria-", rest[len("aria-"):]); qok {
					pseudo = fmt.aprintf(":not(%s)", sel)
				} else {
					ok = false
				}
			} else {
				ok = false
			}
		}
		if !ok do return false
		strings.write_string(suffix, pseudo)
		state_rank^ = max(state_rank^, 1)
		return true
	}
	if strings.has_prefix(mod, "min-") || strings.has_prefix(mod, "max-") {
		is_min := strings.has_prefix(mod, "min-")
		raw := mod[is_min ? len("min-") : len("max-"):]
		inner, ok := arbitrary_selector_inner(raw)
		if !ok do return false
		if len(inner) == 0 do return false
		q := fmt.aprintf("@media (%s-width: %s)", is_min ? "min" : "max", inner)
		set_media(is_min ? 6 : 15, q, media_level, media_query)
		return true
	}
	if strings.has_prefix(mod, "supports-") {
		inner, ok := arbitrary_selector_inner(mod[len("supports-"):])
		if !ok do return false
		if media_level^ != 0 do return false
		media_level^ = 25
		media_query^ = fmt.aprintf("@supports (%s)", inner)
		return true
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


theme_package_utility_allowed :: proc(base: string, tokens: ^Theme_Tokens, custom_utilities: ^map[string]string) -> bool {
	if custom_utilities != nil {
		if _, ok := custom_utilities^[base]; ok do return true
	}
	if tokens == nil do return false
	for prefix in ([]string{"bg-", "text-", "border-", "ring-", "ring-offset-", "fill-", "stroke-", "outline-", "divide-", "placeholder-", "accent-", "caret-", "decoration-", "from-", "via-", "to-"}) {
		if !strings.has_prefix(base, prefix) do continue
		name := base[len(prefix):]
		if slash := strings.index_byte(name, '/'); slash > 0 do name = name[:slash]
		if name in tokens.colors do return true
	}
	if strings.has_prefix(base, "rounded") {
		rest := strings.trim_prefix(base[len("rounded"):], "-")
		if rest in tokens.radii do return true
	}
	if strings.has_prefix(base, "shadow") {
		rest := strings.trim_prefix(base[len("shadow"):], "-")
		if rest in tokens.shadows do return true
	}
	if strings.has_prefix(base, "font-") {
		if base[len("font-"):] in tokens.fonts do return true
	}
	for prefix in ([]string{"p-", "px-", "py-", "pt-", "pr-", "pb-", "pl-", "m-", "mx-", "my-", "mt-", "mr-", "mb-", "ml-", "gap-", "gap-x-", "gap-y-", "space-x-", "space-y-"}) {
		if strings.has_prefix(base, prefix) && base[len(prefix):] in tokens.spacings do return true
	}
	return false
}

generate_css :: proc(candidates: []string, opts := Generate_Options{}) -> Generate_Result {
	seen := make(map[string]bool)
	defer delete(seen)
	rules := make([dynamic]Generated_Rule)
	defer delete(rules)
	needs_animations := false
	cleaned_theme_css, theme_tokens, custom_utilities := extract_theme_css(opts.theme_css)

	for raw_token in candidates {
		token := strings.trim_space(raw_token)
		if len(token) == 0 do continue
		if token in seen do continue
		seen[strings.clone(token, context.temp_allocator)] = true
		mods, base, vok := parse_variants(token)
		if !vok do continue
		decl := apply_utility(base, &theme_tokens, &custom_utilities)
		if !decl.ok do continue
		if opts.theme_package {
			if !theme_package_utility_allowed(base, &theme_tokens, &custom_utilities) do continue
		}

		prefix_b := strings.builder_make()
		suffix_b := strings.builder_make()
		media_level := 0
		media_query := ""
		containers := make([dynamic]string)
		state_rank := 0
		mods_ok := true
		for mod in mods {
			if !apply_modifier(mod, &prefix_b, &suffix_b, &media_level, &media_query, &state_rank, &theme_tokens.variants, &theme_tokens.breakpoints, &theme_tokens.containers, &containers) {
				mods_ok = false
				break
			}
		}
		if !mods_ok { delete(containers); continue }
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
			media_query = media_query,
			containers = containers,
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
	if !opts.theme_package {
		if opts.unlayered_utilities {
			strings.write_string(&out, "@layer rune.theme, rune.base;\n")
		} else {
			strings.write_string(&out, "@layer rune.theme, rune.base, rune.utilities;\n")
		}
		strings.write_string(&out, THEME_DEFAULT)
		strings.write_byte(&out, '\n')
	}
	if len(cleaned_theme_css) > 0 {
		strings.write_string(&out, cleaned_theme_css)
		strings.write_byte(&out, '\n')
	}
	if opts.preflight && !opts.theme_package {
		strings.write_string(&out, PREFLIGHT_CSS)
		strings.write_byte(&out, '\n')
	}
	if !opts.unlayered_utilities && !opts.theme_package do strings.write_string(&out, "@layer rune.utilities {\n")
	indent := (opts.unlayered_utilities || opts.theme_package) ? "" : "  "
	if len(rules) > 0 {
		prev_idx := -1
		for r, ri in rules {
			prev_media := prev_idx >= 0 ? rules[prev_idx].media_query : ""
			prev_containers := prev_idx >= 0 ? rules[prev_idx].containers[:] : nil
			same_wrappers := r.media_query == prev_media && len(r.containers) == len(prev_containers)
			if same_wrappers {
				for ci in 0..<len(r.containers) {
					if r.containers[ci] != prev_containers[ci] { same_wrappers = false; break }
				}
			}
			if !same_wrappers {
				// Close previous wrappers (innermost container first, then media).
				if prev_idx >= 0 {
					for ci := len(prev_containers); ci > 0; ci -= 1 do strings.write_string(&out, "}\n")
					if len(prev_media) > 0 do strings.write_string(&out, "}\n")
				}
				if len(r.media_query) > 0 {
					strings.write_string(&out, r.media_query)
					strings.write_string(&out, " {\n")
				}
				for c in r.containers {
					strings.write_string(&out, c)
					strings.write_string(&out, " {\n")
				}
			}
			depth := len(r.containers) + (len(r.media_query) > 0 ? 1 : 0)
			for di in 0..<depth do strings.write_string(&out, indent)
			strings.write_string(&out, r.rule)
			prev_idx = ri
		}
		if prev_idx >= 0 {
			for ci := len(rules[prev_idx].containers); ci > 0; ci -= 1 do strings.write_string(&out, "}\n")
			if len(rules[prev_idx].media_query) > 0 do strings.write_string(&out, "}\n")
		}
	}
	if needs_animations {
		strings.write_string(&out, "@keyframes rune-spin { to { transform: rotate(360deg); } }\n")
		strings.write_string(&out, "@keyframes rune-ping { 75%, 100% { transform: scale(2); opacity: 0; } }\n")
		strings.write_string(&out, "@keyframes rune-pulse { 50% { opacity: 0.5; } }\n")
		strings.write_string(&out, "@keyframes rune-bounce { 0%, 100% { transform: translateY(-25%); animation-timing-function: cubic-bezier(0.8,0,1,1); } 50% { transform: none; animation-timing-function: cubic-bezier(0,0,0.2,1); } }\n")
	}
	if !opts.unlayered_utilities && !opts.theme_package do strings.write_string(&out, "}\n")

	for r in rules {
		delete(r.token)
		delete(r.rule)
		delete(r.containers)
	}
	return Generate_Result{css = strings.to_string(out), rules = len(rules)}
}
