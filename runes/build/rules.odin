package build

import "core:fmt"
import "core:strconv"
import "core:strings"

Rule_Decl :: struct {
	decls:           string,
	priority:        int,
	ok:              bool,
	selector_suffix: string,
}

emit_decl :: proc(b: ^strings.Builder, prop, value: string, important: bool) {
	strings.write_string(b, prop)
	strings.write_string(b, ": ")
	strings.write_string(b, value)
	if important do strings.write_string(b, " !important")
	strings.write_string(b, "; ")
}

starts_with :: proc(s, prefix: string) -> bool {
	return strings.has_prefix(s, prefix)
}

after_prefix :: proc(s, prefix: string) -> string {
	if !strings.has_prefix(s, prefix) do return ""
	return s[len(prefix):]
}

is_one :: proc(s: string, values: []string) -> bool {
	for v in values do if s == v do return true
	return false
}

is_num_str :: proc(s: string) -> bool {
	if len(s) == 0 do return false
	i := 0
	if s[0] == '-' do i = 1
	digits := 0
	dot := false
	for i < len(s) {
		c := s[i]
		if c >= '0' && c <= '9' {
			digits += 1
		} else if c == '.' && !dot {
			dot = true
		} else {
			return false
		}
		i += 1
	}
	return digits > 0
}

arbitrary_inner :: proc(value: string) -> (string, bool) {
	if len(value) < 3 || value[0] != '[' || value[len(value) - 1] != ']' do return "", false
	inner := strings.trim_space(value[1:len(value) - 1])
	if len(inner) == 0 do return "", false
	for i in 0..<len(inner) {
		ch := inner[i]
		if ch == ';' || ch == '{' || ch == '}' do return "", false
	}
	return inner, true
}

spacing_css :: proc(value: string, negative: bool, custom_spacings: ^map[string]string = nil) -> (string, bool) {
	if len(value) == 0 do return "", false
	if custom_spacings != nil {
		if v, ok := custom_spacings^[value]; ok do return v, true
	}
	raw := ""
	if value == "0" {
		return "0", true
	} else if value == "px" {
		raw = "1px"
	} else if is_num_str(value) {
		raw = fmt.aprintf("calc(var(--spacing) * %s)", value)
	} else if inner, ok := arbitrary_inner(value); ok {
		raw = inner
	} else {
		return "", false
	}
	if negative && raw != "0" {
		return fmt.aprintf("calc(-1 * (%s))", raw), true
	}
	return raw, true
}

size_css :: proc(value: string, negative: bool) -> (string, bool) {
	if len(value) == 0 do return "", false
	raw := ""
	switch value {
	case "auto", "full", "screen", "min", "max", "fit", "px": 
		if value == "full" {
			raw = "100%"
		} else if value == "screen" {
			raw = "100vw"
		} else if value == "min" {
			raw = "min-content"
		} else if value == "max" {
			raw = "max-content"
		} else if value == "fit" {
			raw = "fit-content"
		} else if value == "px" {
			raw = "1px"
		} else {
			raw = "auto"
		}
	case "0":
		return "0", true
	case:
		if is_num_str(value) {
			raw = fmt.aprintf("calc(var(--spacing) * %s)", value)
		} else if inner, ok := arbitrary_inner(value); ok {
			raw = inner
		} else if slash := strings.index_byte(value, '/'); slash > 0 {
			num, nok := strconv.parse_i64(value[:slash])
			den, dok := strconv.parse_i64(value[slash + 1:])
			if !nok || !dok || den == 0 do return "", false
			raw = fmt.aprintf("%d%%", (num * 100) / den)
		} else {
			return "", false
		}
	}
	if negative && raw != "0" do return fmt.aprintf("calc(-1 * (%s))", raw), true
	return raw, true
}

inset_css :: proc(value: string) -> (string, bool) {
	if value == "auto" do return "auto", true
	if value == "full" do return "100%", true
	if slash := strings.index_byte(value, '/'); slash > 0 {
		num, nok := strconv.parse_i64(value[:slash])
		den, dok := strconv.parse_i64(value[slash + 1:])
		if nok && dok && den != 0 do return fmt.aprintf("%d%%", (num * 100) / den), true
	}
	if is_num_str(value) do return fmt.aprintf("calc(var(--spacing) * %s)", value), true
	if inner, ok := arbitrary_inner(value); ok do return inner, true
	return "", false
}

looks_length_value :: proc(s: string) -> bool {
	return strings.contains(s, "px") || strings.contains(s, "rem") || strings.contains(s, "em") || strings.contains(s, "%") || strings.contains(s, "vh") || strings.contains(s, "vw") || strings.contains(s, "clamp(") || strings.contains(s, "calc(")
}

semantic_color :: proc(name: string) -> (string, bool) {
	switch name {
	case "background", "foreground", "card", "card-foreground", "popover", "popover-foreground",
	     "primary", "primary-foreground", "secondary", "secondary-foreground", "muted", "muted-foreground",
	     "accent", "accent-foreground", "destructive", "destructive-foreground", "border", "input", "ring",
	     "sidebar", "sidebar-foreground", "sidebar-primary", "sidebar-primary-foreground",
	     "sidebar-accent", "sidebar-accent-foreground", "sidebar-border", "sidebar-ring":
		return fmt.aprintf("var(--%s)", name), true
	case "transparent": return "transparent", true
	case "current": return "currentColor", true
	case "white": return "#ffffff", true
	case "black": return "#000000", true
	case "inherit": return "inherit", true
	}
	return "", false
}

find_top_level_slash :: proc(value: string) -> int {
	depth := 0
	last := -1
	for i in 0..<len(value) {
		ch := value[i]
		if ch == '[' || ch == '(' do depth += 1
		else if ch == ']' || ch == ')' {
			if depth > 0 do depth -= 1
		} else if ch == '/' && depth == 0 {
			last = i
		}
	}
	return last
}

valid_opacity_suffix :: proc(s: string) -> bool {
	if len(s) == 0 do return false
	for i in 0..<len(s) {
		ch := s[i]
		if !((ch >= '0' && ch <= '9') || ch == '.') do return false
	}
	return true
}

color_css :: proc(value: string, custom_colors: ^map[string]string = nil) -> (string, bool) {
	color_part := value
	opacity_part := ""
	if slash := find_top_level_slash(value); slash > 0 {
		color_part = value[:slash]
		opacity_part = value[slash + 1:]
		if !valid_opacity_suffix(opacity_part) do return "", false
	}
	css := ""
	if custom_colors != nil {
		if v, ok := custom_colors^[color_part]; ok do css = v
	}
	if len(css) > 0 {
		// registered @theme color token
	} else if color_part == "transparent" || color_part == "current" || color_part == "white" || color_part == "black" || color_part == "inherit" {
		css, _ = semantic_color(color_part)
	} else if inner, aok := arbitrary_inner(color_part); aok {
		v := strings.trim_prefix(inner, "color:")
		// Allow common CSS color functions / variables / hex / named-ish tokens.
		if len(v) == 0 do return "", false
		css = v
	} else {
		if c1, c1ok := semantic_color(color_part); c1ok {
			css = c1
		} else if c2, c2ok := palette_lookup(color_part); c2ok {
			css = c2
		} else {
			return "", false
		}
	}
	if len(opacity_part) > 0 {
		return fmt.aprintf("color-mix(in srgb, %s %s%%, transparent)", css, opacity_part), true
	}
	return css, true
}

font_size_css :: proc(name: string) -> (size, line_height: string, ok: bool) {
	switch name {
	case "xs": return "0.75rem", "1rem", true
	case "sm": return "0.875rem", "1.25rem", true
	case "base": return "1rem", "1.5rem", true
	case "lg": return "1.125rem", "1.75rem", true
	case "xl": return "1.25rem", "1.75rem", true
	case "2xl": return "1.5rem", "2rem", true
	case "3xl": return "1.875rem", "2.25rem", true
	case "4xl": return "2.25rem", "2.5rem", true
	case "5xl": return "3rem", "1", true
	case "6xl": return "3.75rem", "1", true
	case "7xl": return "4.5rem", "1", true
	case "8xl": return "6rem", "1", true
	case "9xl": return "8rem", "1", true
	}
	return "", "", false
}

radius_css :: proc(value: string, custom_radii: ^map[string]string = nil) -> (string, bool) {
	if custom_radii != nil {
		if v, ok := custom_radii^[value]; ok do return v, true
	}
	switch value {
	case "none": return "0px", true
	case "sm": return "var(--radius-sm, 0.125rem)", true
	case "": return "var(--radius, 0.25rem)", true
	case "md": return "var(--radius-md, 0.375rem)", true
	case "lg": return "var(--radius-lg, 0.5rem)", true
	case "xl": return "var(--radius-xl, 0.75rem)", true
	case "2xl": return "var(--radius-2xl, 1rem)", true
	case "3xl": return "var(--radius-3xl, 1.5rem)", true
	case "full": return "9999px", true
	}
	if inner, ok := arbitrary_inner(value); ok do return inner, true
	return "", false
}

shadow_css :: proc(value: string, custom_shadows: ^map[string]string = nil) -> (string, bool) {
	if custom_shadows != nil {
		if v, ok := custom_shadows^[value]; ok do return v, true
	}
	switch value {
	case "": return "var(--shadow, 0 1px 3px 0 rgb(0 0 0 / 0.1), 0 1px 2px -1px rgb(0 0 0 / 0.1))", true
	case "none": return "none", true
	case "sm": return "var(--shadow-sm, 0 1px 2px 0 rgb(0 0 0 / 0.05))", true
	case "md": return "var(--shadow-md, 0 4px 6px -1px rgb(0 0 0 / 0.1), 0 2px 4px -2px rgb(0 0 0 / 0.1))", true
	case "lg": return "var(--shadow-lg, 0 10px 15px -3px rgb(0 0 0 / 0.1), 0 4px 6px -4px rgb(0 0 0 / 0.1))", true
	case "xl": return "var(--shadow-xl, 0 20px 25px -5px rgb(0 0 0 / 0.1), 0 8px 10px -6px rgb(0 0 0 / 0.1))", true
	case "2xl": return "var(--shadow-2xl, 0 25px 50px -12px rgb(0 0 0 / 0.25))", true
	case "inner": return "var(--shadow-inner, inset 0 2px 4px 0 rgb(0 0 0 / 0.05))", true
	}
	if inner, ok := arbitrary_inner(value); ok do return inner, true
	return "", false
}

apply_spacing :: proc(b: string, bldr: ^strings.Builder, important: bool, custom_spacings: ^map[string]string = nil) -> (priority: int, ok: bool) {
	negative := len(b) > 0 && b[0] == '-'
	body := negative ? b[1:] : b
	is_margin := false
	side := ""
	value := ""
	if starts_with(body, "m-") {
		is_margin = true; side = "m"; value = body[2:]
	} else if starts_with(body, "mx-") {
		is_margin = true; side = "x"; value = body[3:]
	} else if starts_with(body, "my-") {
		is_margin = true; side = "y"; value = body[3:]
	} else if starts_with(body, "mt-") {
		is_margin = true; side = "t"; value = body[3:]
	} else if starts_with(body, "mr-") {
		is_margin = true; side = "r"; value = body[3:]
	} else if starts_with(body, "mb-") {
		is_margin = true; side = "b"; value = body[3:]
	} else if starts_with(body, "ml-") {
		is_margin = true; side = "l"; value = body[3:]
	} else if starts_with(body, "ms-") {
		is_margin = true; side = "s"; value = body[3:]
	} else if starts_with(body, "me-") {
		is_margin = true; side = "e"; value = body[3:]
	} else if starts_with(body, "px-") {
		side = "x"; value = body[3:]
	} else if starts_with(body, "py-") {
		side = "y"; value = body[3:]
	} else if starts_with(body, "pt-") {
		side = "t"; value = body[3:]
	} else if starts_with(body, "pr-") {
		side = "r"; value = body[3:]
	} else if starts_with(body, "pb-") {
		side = "b"; value = body[3:]
	} else if starts_with(body, "pl-") {
		side = "l"; value = body[3:]
	} else if starts_with(body, "ps-") {
		side = "s"; value = body[3:]
	} else if starts_with(body, "pe-") {
		side = "e"; value = body[3:]
	} else if starts_with(body, "p-") {
		side = "p"; value = body[2:]
	}
	if len(side) == 0 do return 0, false
	prop := "padding"
	if is_margin do prop = "margin"
	switch side {
	case "x": prop = is_margin ? "margin-inline" : "padding-inline"
	case "y": prop = is_margin ? "margin-block" : "padding-block"
	case "t": prop = is_margin ? "margin-top" : "padding-top"
	case "r": prop = is_margin ? "margin-right" : "padding-right"
	case "b": prop = is_margin ? "margin-bottom" : "padding-bottom"
	case "l": prop = is_margin ? "margin-left" : "padding-left"
	case "s": prop = is_margin ? "margin-inline-start" : "padding-inline-start"
	case "e": prop = is_margin ? "margin-inline-end" : "padding-inline-end"
	}
	if value == "auto" {
		if !is_margin do return 0, false
		emit_decl(bldr, prop, "auto", important)
		base := 20
		if side == "m" do return base, true
		if side == "x" || side == "y" do return base + 1, true
		return base + 2, true
	}
	css, vok := spacing_css(value, negative, custom_spacings)
	if !vok do return 0, false
	emit_decl(bldr, prop, css, important)
	base := is_margin ? 20 : 10
	if side == "p" do return base, true
	if side == "x" || side == "y" do return base + 1, true
	return base + 2, true
}

named_size_css :: proc(value: string) -> (string, bool) {
	switch value {
	case "xs": return "20rem", true
	case "sm": return "24rem", true
	case "md": return "28rem", true
	case "lg": return "32rem", true
	case "xl": return "36rem", true
	case "2xl": return "42rem", true
	case "3xl": return "48rem", true
	case "4xl": return "56rem", true
	case "5xl": return "64rem", true
	case "6xl": return "72rem", true
	case "7xl": return "80rem", true
	case "prose": return "65ch", true
	case "screen-sm": return "40rem", true
	case "screen-md": return "48rem", true
	case "screen-lg": return "64rem", true
	case "screen-xl": return "80rem", true
	case "screen-2xl": return "96rem", true
	case "full": return "100%", true
	case "none": return "none", true
	}
	return "", false
}

blur_value :: proc(value: string) -> (string, bool) {
	switch value {
	case "": return "8px", true
	case "none": return "0px", true
	case "sm": return "4px", true
	case "md": return "12px", true
	case "lg": return "16px", true
	case "xl": return "24px", true
	case "2xl": return "40px", true
	case "3xl": return "64px", true
	}
	if inner, ok := arbitrary_inner(value); ok do return inner, true
	return "", false
}

apply_utility :: proc(base: string, tokens: ^Theme_Tokens = nil, custom_utilities: ^map[string]string = nil) -> Rule_Decl {
	important := len(base) > 0 && base[0] == '!'
	b := important ? base[1:] : base
	if len(b) == 0 do return {}
	custom_colors: ^map[string]string = nil
	custom_radii: ^map[string]string = nil
	custom_shadows: ^map[string]string = nil
	custom_fonts: ^map[string]string = nil
	custom_spacings: ^map[string]string = nil
	custom_easings: ^map[string]string = nil
	custom_animations: ^map[string]string = nil
	custom_leadings: ^map[string]string = nil
	if tokens != nil {
		custom_colors = &tokens.colors
		custom_radii = &tokens.radii
		custom_shadows = &tokens.shadows
		custom_fonts = &tokens.fonts
		custom_spacings = &tokens.spacings
		custom_easings = &tokens.easings
		custom_animations = &tokens.animations
		custom_leadings = &tokens.leadings
	}
	if custom_utilities != nil {
		if decls, ok := custom_utilities^[b]; ok && len(decls) > 0 {
			return Rule_Decl{decls = decls, priority = 100, ok = true}
		}
	}

	// A shortcut for common arbitrary property syntax: [property:value].
	if b[0] == '[' && b[len(b) - 1] == ']' {
		inner := b[1:len(b) - 1]
		colon := strings.index_byte(inner, ':')
		if colon > 0 {
			prop := strings.trim_space(inner[:colon])
			val := strings.trim_space(inner[colon + 1:])
			if len(prop) > 0 && len(val) > 0 && !strings.contains(prop, ";") && !strings.contains(val, ";") {
				bldr := strings.builder_make()
				emit_decl(&bldr, prop, val, important)
				return Rule_Decl{decls = strings.to_string(bldr), priority = 100, ok = true}
			}
		}
		return {}
	}

	if starts_with(b, "@container") {
		bldr := strings.builder_make()
		rest := after_prefix(b, "@container")
		if len(rest) == 0 {
			emit_decl(&bldr, "container-type", "inline-size", important)
		} else if rest[0] == '/' && len(rest) > 1 {
			name := rest[1:]
			emit_decl(&bldr, "container", fmt.aprintf("%s / inline-size", name), important)
		} else {
			return {}
		}
		return Rule_Decl{decls = strings.to_string(bldr), priority = 20, ok = true}
	}

	// exact keywords
	{
		bldr := strings.builder_make()
		matched := true
		switch b {
		case "block", "inline-block", "inline", "flex", "inline-flex", "grid", "inline-grid", "hidden", "contents", "table", "table-row", "table-cell", "flow-root":
			emit_decl(&bldr, "display", b == "hidden" ? "none" : b, important)
		case "static", "fixed", "absolute", "relative", "sticky": emit_decl(&bldr, "position", b, important)
		case "visible", "invisible", "collapse": emit_decl(&bldr, "visibility", b == "invisible" ? "hidden" : b, important)
		case "italic": emit_decl(&bldr, "font-style", "italic", important)
		case "not-italic": emit_decl(&bldr, "font-style", "normal", important)
		case "underline", "overline", "line-through", "no-underline":
			emit_decl(&bldr, "text-decoration-line", b == "no-underline" ? "none" : b, important)
		case "uppercase", "lowercase", "capitalize", "normal-case": emit_decl(&bldr, "text-transform", b == "normal-case" ? "none" : b, important)
		case "truncate":
			emit_decl(&bldr, "overflow", "hidden", important)
			emit_decl(&bldr, "text-overflow", "ellipsis", important)
			emit_decl(&bldr, "white-space", "nowrap", important)
		case "text-ellipsis": emit_decl(&bldr, "text-overflow", "ellipsis", important)
		case "text-clip": emit_decl(&bldr, "text-overflow", "clip", important)
		case "sr-only":
			emit_decl(&bldr, "position", "absolute", important)
			emit_decl(&bldr, "width", "1px", important)
			emit_decl(&bldr, "height", "1px", important)
			emit_decl(&bldr, "padding", "0", important)
			emit_decl(&bldr, "margin", "-1px", important)
			emit_decl(&bldr, "overflow", "hidden", important)
			emit_decl(&bldr, "clip", "rect(0, 0, 0, 0)", important)
			emit_decl(&bldr, "white-space", "nowrap", important)
			emit_decl(&bldr, "border-width", "0", important)
		case "antialiased": emit_decl(&bldr, "-webkit-font-smoothing", "antialiased", important)
		case "box-border": emit_decl(&bldr, "box-sizing", "border-box", important)
		case "box-content": emit_decl(&bldr, "box-sizing", "content-box", important)
		case "object-contain": emit_decl(&bldr, "object-fit", "contain", important)
		case "object-cover": emit_decl(&bldr, "object-fit", "cover", important)
		case "object-fill": emit_decl(&bldr, "object-fit", "fill", important)
		case "object-none": emit_decl(&bldr, "object-fit", "none", important)
		case "object-scale-down": emit_decl(&bldr, "object-fit", "scale-down", important)
		case "object-center": emit_decl(&bldr, "object-position", "center", important)
		case "object-top": emit_decl(&bldr, "object-position", "top", important)
		case "object-bottom": emit_decl(&bldr, "object-position", "bottom", important)
		case "object-left": emit_decl(&bldr, "object-position", "left", important)
		case "object-right": emit_decl(&bldr, "object-position", "right", important)
		case "border": emit_decl(&bldr, "border-width", "1px", important)
		case "ring":
			emit_decl(&bldr, "--rune-ring-w", "3px", important)
			emit_decl(&bldr, "box-shadow", "0 0 0 calc(var(--rune-ring-w) + var(--rune-ring-offset, 0px)) var(--rune-ring-offset-color, transparent), 0 0 0 var(--rune-ring-w) var(--rune-ring-color, var(--ring))", important)
		case "ring-inset": emit_decl(&bldr, "--rune-ring-offset", "-1px", important)
		case "shadow": 
			s, _ := shadow_css("")
			emit_decl(&bldr, "box-shadow", s, important)
		case "rounded": emit_decl(&bldr, "border-radius", "0.25rem", important)
		case "border-solid": emit_decl(&bldr, "border-style", "solid", important)
		case "border-dashed": emit_decl(&bldr, "border-style", "dashed", important)
		case "border-dotted": emit_decl(&bldr, "border-style", "dotted", important)
		case "border-none": emit_decl(&bldr, "border-style", "none", important)
		case "bg-transparent": emit_decl(&bldr, "background-color", "transparent", important)
		case "transition":
			emit_decl(&bldr, "transition-property", "color, background-color, border-color, text-decoration-color, fill, stroke, opacity, box-shadow, transform, filter, backdrop-filter", important)
			emit_decl(&bldr, "transition-timing-function", "cubic-bezier(0.4, 0, 0.2, 1)", important)
			emit_decl(&bldr, "transition-duration", "150ms", important)
		case "transition-none": emit_decl(&bldr, "transition-property", "none", important)
		case "transition-all": emit_decl(&bldr, "transition-property", "all", important)
		case "transition-colors":
			emit_decl(&bldr, "transition-property", "color, background-color, border-color, text-decoration-color, fill, stroke", important)
			emit_decl(&bldr, "transition-duration", "150ms", important)
		case "transition-opacity": emit_decl(&bldr, "transition-property", "opacity", important)
		case "transition-transform": emit_decl(&bldr, "transition-property", "transform", important)
		case "transition-shadow": emit_decl(&bldr, "transition-property", "box-shadow", important)
		case "transform": emit_decl(&bldr, "transform", "translate(var(--tw-translate-x, 0)) translateY(var(--tw-translate-y, 0)) rotate(var(--tw-rotate, 0)) scale(var(--tw-scale-x, 1)) scaleY(var(--tw-scale-y, 1))", important)
		case "appearance-none": emit_decl(&bldr, "appearance", "none", important)
		case "select-none": emit_decl(&bldr, "user-select", "none", important)
		case "pointer-events-none": emit_decl(&bldr, "pointer-events", "none", important)
		case "pointer-events-auto": emit_decl(&bldr, "pointer-events", "auto", important)
		case "opacity-0": emit_decl(&bldr, "opacity", "0", important)
		case "w-full": emit_decl(&bldr, "width", "100%", important)
		case "h-full": emit_decl(&bldr, "height", "100%", important)
		case "min-h-screen": emit_decl(&bldr, "min-height", "100vh", important)
		case "min-w-0": emit_decl(&bldr, "min-width", "0px", important)
		case "min-h-0": emit_decl(&bldr, "min-height", "0px", important)
		case "flex-1": emit_decl(&bldr, "flex", "1 1 0%", important)
		case "flex-auto": emit_decl(&bldr, "flex", "1 1 auto", important)
		case "flex-none": emit_decl(&bldr, "flex", "none", important)
		case "shrink-0": emit_decl(&bldr, "flex-shrink", "0", important)
		case "shrink": emit_decl(&bldr, "flex-shrink", "1", important)
		case "grow": emit_decl(&bldr, "flex-grow", "1", important)
		case "grow-0": emit_decl(&bldr, "flex-grow", "0", important)
		case "cursor-pointer": emit_decl(&bldr, "cursor", "pointer", important)
		case "cursor-default": emit_decl(&bldr, "cursor", "default", important)
		case "cursor-not-allowed": emit_decl(&bldr, "cursor", "not-allowed", important)
		case "font-sans": emit_decl(&bldr, "font-family", "var(--font-sans, ui-sans-serif, system-ui, sans-serif, \"Apple Color Emoji\", \"Segoe UI Emoji\")", important)
		case "font-serif": emit_decl(&bldr, "font-family", "var(--font-serif, ui-serif, Georgia, Cambria, \"Times New Roman\", Times, serif)", important)
		case "font-mono": emit_decl(&bldr, "font-family", "var(--font-mono, ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, \"Liberation Mono\", \"Courier New\", monospace)", important)
		case "text-left": emit_decl(&bldr, "text-align", "left", important)
		case "text-center": emit_decl(&bldr, "text-align", "center", important)
		case "text-right": emit_decl(&bldr, "text-align", "right", important)
		case "text-justify": emit_decl(&bldr, "text-align", "justify", important)
		case "flex-row": emit_decl(&bldr, "flex-direction", "row", important)
		case "flex-row-reverse": emit_decl(&bldr, "flex-direction", "row-reverse", important)
		case "flex-col": emit_decl(&bldr, "flex-direction", "column", important)
		case "flex-col-reverse": emit_decl(&bldr, "flex-direction", "column-reverse", important)
		case "flex-wrap": emit_decl(&bldr, "flex-wrap", "wrap", important)
		case "flex-nowrap": emit_decl(&bldr, "flex-wrap", "nowrap", important)
		case "flex-wrap-reverse": emit_decl(&bldr, "flex-wrap", "wrap-reverse", important)
		case "items-start": emit_decl(&bldr, "align-items", "flex-start", important)
		case "items-end": emit_decl(&bldr, "align-items", "flex-end", important)
		case "items-center": emit_decl(&bldr, "align-items", "center", important)
		case "items-baseline": emit_decl(&bldr, "align-items", "baseline", important)
		case "items-stretch": emit_decl(&bldr, "align-items", "stretch", important)
		case "justify-start": emit_decl(&bldr, "justify-content", "flex-start", important)
		case "justify-end": emit_decl(&bldr, "justify-content", "flex-end", important)
		case "justify-center": emit_decl(&bldr, "justify-content", "center", important)
		case "justify-between": emit_decl(&bldr, "justify-content", "space-between", important)
		case "justify-around": emit_decl(&bldr, "justify-content", "space-around", important)
		case "justify-evenly": emit_decl(&bldr, "justify-content", "space-evenly", important)
		case "self-start": emit_decl(&bldr, "align-self", "flex-start", important)
		case "self-end": emit_decl(&bldr, "align-self", "flex-end", important)
		case "self-center": emit_decl(&bldr, "align-self", "center", important)
		case "self-stretch": emit_decl(&bldr, "align-self", "stretch", important)
		case "overflow-hidden": emit_decl(&bldr, "overflow", "hidden", important)
		case "overflow-auto": emit_decl(&bldr, "overflow", "auto", important)
		case "overflow-visible": emit_decl(&bldr, "overflow", "visible", important)
		case "overflow-x-hidden": emit_decl(&bldr, "overflow-x", "hidden", important)
		case "overflow-y-auto": emit_decl(&bldr, "overflow-y", "auto", important)
		case "whitespace-nowrap": emit_decl(&bldr, "white-space", "nowrap", important)
		case "whitespace-normal": emit_decl(&bldr, "white-space", "normal", important)
		case "break-words": emit_decl(&bldr, "overflow-wrap", "break-word", important)
		case "outline-none": emit_decl(&bldr, "outline", "2px solid transparent", important); emit_decl(&bldr, "outline-offset", "2px", important); emit_decl(&bldr, "outline", "none", important)
		case "outline": emit_decl(&bldr, "outline-style", "solid", important)
		case: matched = false
		}
		if matched do return Rule_Decl{decls = strings.to_string(bldr), priority = 50, ok = true}
	}

	// Padding/margin.
	{
		bldr := strings.builder_make()
		if prio, ok := apply_spacing(b, &bldr, important, custom_spacings); ok {
			return Rule_Decl{decls = strings.to_string(bldr), priority = prio, ok = true}
		}
	}

	// gap
	for prefix in ([]string{"gap-x-", "gap-y-", "gap-"}) {
		if starts_with(b, prefix) {
			val := after_prefix(b, prefix)
			css, ok := spacing_css(val, false, custom_spacings)
			if !ok do return {}
			bldr := strings.builder_make()
			prop := "gap"
			if prefix == "gap-x-" do prop = "column-gap"
			else if prefix == "gap-y-" do prop = "row-gap"
			emit_decl(&bldr, prop, css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 15, ok = true}
		}
	}

	// Space-between utilities target following siblings.
	for prefix in ([]string{"space-y-", "space-x-"}) {
		if starts_with(b, prefix) {
			val := after_prefix(b, prefix)
			css, ok := spacing_css(val, false, custom_spacings)
			if !ok do return {}
			bldr := strings.builder_make()
			prop := prefix == "space-y-" ? "margin-top" : "margin-left"
			emit_decl(&bldr, prop, css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 16, ok = true, selector_suffix = " > :not([hidden]) ~ :not([hidden])"}
		}
	}

	// Divide utilities target following siblings.
	if starts_with(b, "divide-") {
		const_suffix := " > :not([hidden]) ~ :not([hidden])"
		rest := after_prefix(b, "divide-")
		bldr := strings.builder_make()
		if rest == "y" || rest == "x" {
			prop := rest == "y" ? "border-top-width" : "border-left-width"
			emit_decl(&bldr, prop, "1px", important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 16, ok = true, selector_suffix = const_suffix}
		}
		if starts_with(rest, "y-") || starts_with(rest, "x-") {
			prop := rest[0] == 'y' ? "border-top-width" : "border-left-width"
			val := rest[2:]
			if is_num_str(val) || val == "px" {
				emit_decl(&bldr, prop, val == "px" ? "1px" : fmt.aprintf("%spx", val), important)
				return Rule_Decl{decls = strings.to_string(bldr), priority = 16, ok = true, selector_suffix = const_suffix}
			}
		}
		if css, ok := color_css(rest, custom_colors); ok {
			emit_decl(&bldr, "border-color", css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 17, ok = true, selector_suffix = const_suffix}
		}
	}

	// Width/height/size.
	for prefix in ([]string{"min-w-", "max-w-", "min-h-", "max-h-", "size-", "w-", "h-"}) {
		if starts_with(b, prefix) {
			neg := false
			prefix_clean := prefix
			// negative width classes are written as -w-... after strip? handled below
			val := after_prefix(b, prefix)
			css := ""
			ok := false
			if (prefix == "max-w-" || prefix == "min-w-" || prefix == "max-h-" || prefix == "min-h-") {
				if named, nok := named_size_css(val); nok {
					css = named
					ok = true
				}
			}
			if !ok {
				css, ok = size_css(val, neg)
			}
			if !ok do return {}
			bldr := strings.builder_make()
			prop := "width"
			switch prefix_clean {
			case "min-w-": prop = "min-width"
			case "max-w-": prop = "max-width"
			case "min-h-": prop = "min-height"
			case "max-h-": prop = "max-height"
			case "size-":
				emit_decl(&bldr, "width", css, important)
				emit_decl(&bldr, "height", css, important)
				return Rule_Decl{decls = strings.to_string(bldr), priority = 25, ok = true}
			case "h-": prop = "height"
			}
			emit_decl(&bldr, prop, css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 25, ok = true}
		}
	}

	// Position offsets / z / order / aspect.
	for prefix in ([]string{"top-", "right-", "bottom-", "left-", "inset-x-", "inset-y-", "inset-"}) {
		if starts_with(b, prefix) {
			val := after_prefix(b, prefix)
			css, ok := inset_css(val)
			if !ok do return {}
			bldr := strings.builder_make()
			prop := "top"
			switch prefix {
			case "right-": prop = "right"
			case "bottom-": prop = "bottom"
			case "left-": prop = "left"
			case "inset-x-": prop = "inset-inline"
			case "inset-y-": prop = "inset-block"
			case "inset-": prop = "inset"
			}
			emit_decl(&bldr, prop, css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 30, ok = true}
		}
	}
	if starts_with(b, "z-") {
		val := after_prefix(b, "z-")
		if is_num_str(val) || val == "auto" || (len(val) > 0 && val[0] == '[') {
			bldr := strings.builder_make(); emit_decl(&bldr, "z-index", val, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 30, ok = true}
		}
	}
	if starts_with(b, "order-") {
		val := after_prefix(b, "order-")
		bldr := strings.builder_make(); emit_decl(&bldr, "order", val, important)
		return Rule_Decl{decls = strings.to_string(bldr), priority = 30, ok = true}
	}
	if starts_with(b, "aspect-") {
		val := after_prefix(b, "aspect-")
		if val == "square" do val = "1 / 1"
		else if val == "video" do val = "16 / 9"
		else if v, ok := arbitrary_inner(val); ok do val = v
		bldr := strings.builder_make(); emit_decl(&bldr, "aspect-ratio", val, important)
		return Rule_Decl{decls = strings.to_string(bldr), priority = 30, ok = true}
	}

	// Grid/flex sizing.
	if starts_with(b, "grid-cols-") {
		val := after_prefix(b, "grid-cols-")
		if is_num_str(val) || (len(val) > 0 && val[0] == '[') {
			bldr := strings.builder_make()
			emit_decl(&bldr, "grid-template-columns", fmt.aprintf("repeat(%s, minmax(0, 1fr))", val), important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 35, ok = true}
		}
	}
	if starts_with(b, "grid-rows-") {
		val := after_prefix(b, "grid-rows-")
		if is_num_str(val) || (len(val) > 0 && val[0] == '[') {
			bldr := strings.builder_make()
			emit_decl(&bldr, "grid-template-rows", fmt.aprintf("repeat(%s, minmax(0, 1fr))", val), important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 35, ok = true}
		}
	}
	if starts_with(b, "col-span-") {
		val := after_prefix(b, "col-span-")
		bldr := strings.builder_make(); emit_decl(&bldr, "grid-column", val == "full" ? "1 / -1" : fmt.aprintf("span %s / span %s", val, val), important)
		return Rule_Decl{decls = strings.to_string(bldr), priority = 36, ok = true}
	}
	if starts_with(b, "row-span-") {
		val := after_prefix(b, "row-span-")
		bldr := strings.builder_make(); emit_decl(&bldr, "grid-row", val == "full" ? "1 / -1" : fmt.aprintf("span %s / span %s", val, val), important)
		return Rule_Decl{decls = strings.to_string(bldr), priority = 36, ok = true}
	}

	// Typography sizes.
	if starts_with(b, "text-") {
		val := after_prefix(b, "text-")
		if size, lh, ok := font_size_css(val); ok {
			bldr := strings.builder_make()
			emit_decl(&bldr, "font-size", size, important)
			emit_decl(&bldr, "line-height", lh, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 40, ok = true}
		}
		if inner, ok := arbitrary_inner(val); ok && looks_length_value(inner) {
			bldr := strings.builder_make(); emit_decl(&bldr, "font-size", inner, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 40, ok = true}
		}
		if is_one(val, []string{"xs", "sm", "md", "lg", "xl"}) {
			// fallthrough to color if it is actually a token? handled below; no color named xs typically
		}
	}
	if starts_with(b, "font-") {
		val := after_prefix(b, "font-")
		if custom_fonts != nil {
			if css, ok := custom_fonts^[val]; ok {
				bldr := strings.builder_make(); emit_decl(&bldr, "font-family", css, important)
				return Rule_Decl{decls = strings.to_string(bldr), priority = 41, ok = true}
			}
		}
		weights := []string{"thin", "extralight", "light", "normal", "medium", "semibold", "bold", "extrabold", "black"}
		if is_one(val, weights) {
			css := val
			switch val {
			case "thin": css = "100"
			case "extralight": css = "200"
			case "light": css = "300"
			case "normal": css = "400"
			case "medium": css = "500"
			case "semibold": css = "600"
			case "bold": css = "700"
			case "extrabold": css = "800"
			case "black": css = "900"
			}
			bldr := strings.builder_make(); emit_decl(&bldr, "font-weight", css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 41, ok = true}
		}
		if is_num_str(val) {
			bldr := strings.builder_make(); emit_decl(&bldr, "font-weight", val, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 41, ok = true}
		}
	}
	if starts_with(b, "leading-") {
		val := after_prefix(b, "leading-")
		if custom_leadings != nil {
			if css, ok := custom_leadings^[val]; ok {
				bldr := strings.builder_make(); emit_decl(&bldr, "line-height", css, important)
				return Rule_Decl{decls = strings.to_string(bldr), priority = 42, ok = true}
			}
		}
		if is_num_str(val) do val = fmt.aprintf("calc(var(--spacing) * %s)", val)
		bldr := strings.builder_make(); emit_decl(&bldr, "line-height", val, important)
		return Rule_Decl{decls = strings.to_string(bldr), priority = 42, ok = true}
	}
	if starts_with(b, "underline-offset-") {
		val := after_prefix(b, "underline-offset-")
		if is_num_str(val) do val = fmt.aprintf("%spx", val)
		bldr := strings.builder_make(); emit_decl(&bldr, "text-underline-offset", val, important)
		return Rule_Decl{decls = strings.to_string(bldr), priority = 42, ok = true}
	}
	if starts_with(b, "tracking-") {
		val := after_prefix(b, "tracking-")
		if is_one(val, []string{"tighter", "tight", "normal", "wide", "wider", "widest"}) {
			switch val {
			case "tighter": val = "-0.05em"
			case "tight": val = "-0.025em"
			case "normal": val = "0em"
			case "wide": val = "0.025em"
			case "wider": val = "0.05em"
			case "widest": val = "0.1em"
			}
		}
		bldr := strings.builder_make(); emit_decl(&bldr, "letter-spacing", val, important)
		return Rule_Decl{decls = strings.to_string(bldr), priority = 42, ok = true}
	}

	// Backgrounds.
	if starts_with(b, "bg-") {
		val := after_prefix(b, "bg-")
		if inner, ok := arbitrary_inner(val); ok {
			bldr := strings.builder_make()
			if strings.has_prefix(inner, "url(") || strings.has_prefix(inner, "linear-gradient(") || strings.has_prefix(inner, "radial-gradient(") {
				emit_decl(&bldr, "background-image", inner, important)
			} else {
				emit_decl(&bldr, "background-color", inner, important)
			}
			return Rule_Decl{decls = strings.to_string(bldr), priority = 45, ok = true}
		}
		if css, ok := color_css(val, custom_colors); ok {
			bldr := strings.builder_make(); emit_decl(&bldr, "background-color", css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 45, ok = true}
		}
		if is_one(val, []string{"cover", "contain", "auto"}) {
			bldr := strings.builder_make(); emit_decl(&bldr, "background-size", val, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 45, ok = true}
		}
		if is_one(val, []string{"center", "top", "bottom", "left", "right"}) {
			bldr := strings.builder_make(); emit_decl(&bldr, "background-position", val, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 45, ok = true}
		}
		if is_one(val, []string{"no-repeat", "repeat", "repeat-x", "repeat-y"}) {
			bldr := strings.builder_make(); emit_decl(&bldr, "background-repeat", val, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 45, ok = true}
		}
	}

	// Text colors.
	if starts_with(b, "text-") {
		val := after_prefix(b, "text-")
		if css, ok := color_css(val, custom_colors); ok {
			bldr := strings.builder_make(); emit_decl(&bldr, "color", css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 46, ok = true}
		}
	}

	// Borders.
	if b == "border" do return {}
	if starts_with(b, "border-") {
		val := after_prefix(b, "border-")
		if is_one(val, []string{"solid", "dashed", "dotted", "double", "hidden", "none"}) {
			bldr := strings.builder_make(); emit_decl(&bldr, "border-style", val, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 47, ok = true}
		}
		if is_num_str(val) || val == "px" {
			bldr := strings.builder_make(); emit_decl(&bldr, "border-width", val == "px" ? "1px" : fmt.aprintf("%spx", val), important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 47, ok = true}
		}
		if inner, ok := arbitrary_inner(val); ok && looks_length_value(inner) {
			bldr := strings.builder_make(); emit_decl(&bldr, "border-width", inner, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 47, ok = true}
		}
		if css, ok := color_css(val, custom_colors); ok {
			bldr := strings.builder_make(); emit_decl(&bldr, "border-color", css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 48, ok = true}
		}
		// Side width/color: b-t-2, border-t-border.
		for side in ([]string{"t-", "r-", "b-", "l-", "x-", "y-"}) {
			if starts_with(val, side) {
				rest := after_prefix(val, side)
				s := side[:1]
				prop := "border-top-width"
				switch s {
				case "r": prop = "border-right-width"
				case "b": prop = "border-bottom-width"
				case "l": prop = "border-left-width"
				case "x": prop = "border-inline-width"
				case "y": prop = "border-block-width"
				}
				if is_num_str(rest) {
					bldr := strings.builder_make(); emit_decl(&bldr, prop, fmt.aprintf("%spx", rest), important)
					return Rule_Decl{decls = strings.to_string(bldr), priority = 47, ok = true}
				}
				if css, ok := color_css(rest, custom_colors); ok {
					if s == "t" {
						prop = "border-top-color"
					} else if s == "r" {
						prop = "border-right-color"
					} else if s == "b" {
						prop = "border-bottom-color"
					} else if s == "l" {
						prop = "border-left-color"
					} else if s == "x" {
						prop = "border-inline-color"
					} else {
						prop = "border-block-color"
					}
					bldr := strings.builder_make(); emit_decl(&bldr, prop, css, important)
					return Rule_Decl{decls = strings.to_string(bldr), priority = 48, ok = true}
				}
			}
		}
	}

	// Radius.
	if starts_with(b, "rounded") {
		rest := after_prefix(b, "rounded-")
		if b == "rounded" do rest = ""
		side := ""
		r := rest
		for s in ([]string{"t-", "r-", "b-", "l-", "s-", "e-"}) {
			if starts_with(rest, s) {
				side = rest[:1]
				r = after_prefix(rest, s)
				break
			} else if rest == s[:1] {
				side = rest
				r = ""
				break
			}
		}
		if css, ok := radius_css(r, custom_radii); ok {
			prop := "border-radius"
			bldr := strings.builder_make()
			if side == "t" {
				emit_decl(&bldr, "border-top-left-radius", css, important)
				emit_decl(&bldr, "border-top-right-radius", css, important)
			} else if side == "r" {
				emit_decl(&bldr, "border-top-right-radius", css, important)
				emit_decl(&bldr, "border-bottom-right-radius", css, important)
			} else if side == "b" {
				emit_decl(&bldr, "border-bottom-left-radius", css, important)
				emit_decl(&bldr, "border-bottom-right-radius", css, important)
			} else if side == "l" {
				emit_decl(&bldr, "border-top-left-radius", css, important)
				emit_decl(&bldr, "border-bottom-left-radius", css, important)
			} else {
				emit_decl(&bldr, prop, css, important)
			}
			return Rule_Decl{decls = strings.to_string(bldr), priority = side == "" ? 49 : 50, ok = true}
		}
	}

	// Rings.
	if starts_with(b, "ring-offset-") {
		val := after_prefix(b, "ring-offset-")
		bldr := strings.builder_make()
		if is_num_str(val) || val == "px" {
			emit_decl(&bldr, "--rune-ring-offset", val == "px" ? "1px" : fmt.aprintf("%spx", val), important)
		} else if css, ok := color_css(val, custom_colors); ok {
			emit_decl(&bldr, "--rune-ring-offset-color", css, important)
		} else {
			return {}
		}
		return Rule_Decl{decls = strings.to_string(bldr), priority = 51, ok = true}
	}
	if starts_with(b, "ring-") {
		val := after_prefix(b, "ring-")
		bldr := strings.builder_make()
		if is_one(val, []string{"inset"}) {
			emit_decl(&bldr, "--rune-ring-offset", "-1px", important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 51, ok = true}
		}
		if is_num_str(val) || val == "px" {
			w := val == "px" ? "1px" : fmt.aprintf("%spx", val)
			emit_decl(&bldr, "--rune-ring-w", w, important)
			emit_decl(&bldr, "box-shadow", "0 0 0 calc(var(--rune-ring-w) + var(--rune-ring-offset, 0px)) var(--rune-ring-offset-color, transparent), 0 0 0 var(--rune-ring-w) var(--rune-ring-color, var(--ring))", important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 52, ok = true}
		}
		if css, ok := color_css(val, custom_colors); ok {
			emit_decl(&bldr, "--rune-ring-color", css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 52, ok = true}
		}
	}

	// Shadows.
	if starts_with(b, "shadow") {
		val := after_prefix(b, "shadow-")
		if b == "shadow" do val = ""
		if custom_shadows != nil {
			if css, ok := custom_shadows^[val]; ok {
				bldr := strings.builder_make(); emit_decl(&bldr, "box-shadow", css, important)
				return Rule_Decl{decls = strings.to_string(bldr), priority = 53, ok = true}
			}
		}
		if is_one(val, []string{"", "sm", "md", "lg", "xl", "2xl", "inner", "none"}) || (val != "" && val[0] == '[') {
			if css, ok := shadow_css(val, custom_shadows); ok {
				bldr := strings.builder_make(); emit_decl(&bldr, "box-shadow", css, important)
				return Rule_Decl{decls = strings.to_string(bldr), priority = 53, ok = true}
			}
		} else if css, ok := color_css(val, custom_colors); ok {
			bldr := strings.builder_make(); emit_decl(&bldr, "--rune-shadow-color", css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 53, ok = true}
		}
	}

	// Opacity, cursor, misc numeric.
	if starts_with(b, "opacity-") {
		val := after_prefix(b, "opacity-")
		if inner, ok := arbitrary_inner(val); ok {
			bldr := strings.builder_make(); emit_decl(&bldr, "opacity", inner, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 54, ok = true}
		}
		if is_num_str(val) {
			f, ok := strconv.parse_f64(val)
			if ok {
				bldr := strings.builder_make(); emit_decl(&bldr, "opacity", fmt.aprintf("%g", f / 100.0), important)
				return Rule_Decl{decls = strings.to_string(bldr), priority = 54, ok = true}
			}
		}
	}
	if starts_with(b, "duration-") {
		val := after_prefix(b, "duration-")
		if inner, ok := arbitrary_inner(val); ok {
			val = inner
		} else if is_num_str(val) {
			val = fmt.aprintf("%sms", val)
		}
		bldr := strings.builder_make(); emit_decl(&bldr, "transition-duration", val, important)
		return Rule_Decl{decls = strings.to_string(bldr), priority = 55, ok = true}
	}
	if starts_with(b, "ease-") {
		val := after_prefix(b, "ease-")
		if custom_easings != nil {
			if css, ok := custom_easings^[val]; ok {
				bldr := strings.builder_make(); emit_decl(&bldr, "transition-timing-function", css, important)
				return Rule_Decl{decls = strings.to_string(bldr), priority = 55, ok = true}
			}
		}
		if val == "in" {
			val = "cubic-bezier(0.4, 0, 1, 1)"
		} else if val == "out" {
			val = "cubic-bezier(0, 0, 0.2, 1)"
		} else if val == "in-out" {
			val = "cubic-bezier(0.4, 0, 0.2, 1)"
		}
		bldr := strings.builder_make(); emit_decl(&bldr, "transition-timing-function", val, important)
		return Rule_Decl{decls = strings.to_string(bldr), priority = 55, ok = true}
	}
	if starts_with(b, "animate-") {
		val := after_prefix(b, "animate-")
		name := ""
		if custom_animations != nil {
			if css, ok := custom_animations^[val]; ok do name = css
		}
		if len(name) == 0 {
			switch val {
			case "spin": name = "rune-spin 1s linear infinite"
			case "ping": name = "rune-ping 1s cubic-bezier(0, 0, 0.2, 1) infinite"
			case "pulse": name = "rune-pulse 2s cubic-bezier(0.4, 0, 0.6, 1) infinite"
			case "bounce": name = "rune-bounce 1s infinite"
			}
		}
		if len(name) > 0 {
			bldr := strings.builder_make(); emit_decl(&bldr, "animation", name, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 55, ok = true}
		}
	}

	// Transforms (modern individual transform properties, composable via CSS vars).
	{
		body := b
		neg := false
		if starts_with(body, "-translate-") || starts_with(body, "-scale-") || starts_with(body, "-rotate-") {
			neg = true
			body = body[1:]
		}
		if starts_with(body, "translate-x-") || starts_with(body, "translate-y-") {
			axis := body[10] == 'x' ? "x" : "y"
			val := after_prefix(body, axis == "x" ? "translate-x-" : "translate-y-")
			css, ok := size_css(val, neg)
			if !ok do return {}
			bldr := strings.builder_make()
			if axis == "x" do emit_decl(&bldr, "--rune-tx", css, important)
			else do emit_decl(&bldr, "--rune-ty", css, important)
			emit_decl(&bldr, "translate", "var(--rune-tx, 0) var(--rune-ty, 0)", important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 60, ok = true}
		}
		if starts_with(body, "scale-") {
			val := after_prefix(body, "scale-")
			css := ""
			if inner, iok := arbitrary_inner(val); iok {
				css = inner
			} else if f, fok := strconv.parse_f64(val); fok {
				scale := f / 100.0
				if neg do scale = -scale
				css = fmt.aprintf("%g", scale)
			} else {
				return {}
			}
			bldr := strings.builder_make()
			emit_decl(&bldr, "--rune-scale", css, important)
			emit_decl(&bldr, "scale", "var(--rune-scale, 1)", important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 60, ok = true}
		}
		if starts_with(body, "rotate-") {
			val := after_prefix(body, "rotate-")
			css := ""
			if inner, ok := arbitrary_inner(val); ok {
				css = inner
			} else if is_num_str(val) {
				if neg do val = fmt.aprintf("-%s", val)
				css = fmt.aprintf("%sdeg", val)
			} else {
				return {}
			}
			bldr := strings.builder_make()
			emit_decl(&bldr, "rotate", css, important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 60, ok = true}
		}
	}
	if b == "backdrop-blur" || starts_with(b, "backdrop-blur-") {
		val := after_prefix(b, "backdrop-blur-")
		if b == "backdrop-blur" do val = ""
		if blur, ok := blur_value(val); ok {
			bldr := strings.builder_make()
			emit_decl(&bldr, "backdrop-filter", fmt.aprintf("blur(%s)", blur), important)
			return Rule_Decl{decls = strings.to_string(bldr), priority = 61, ok = true}
		}
	}
	for prefix in ([]string{"overflow-x-", "overflow-y-", "overflow-"}) {
		if starts_with(b, prefix) {
			val := after_prefix(b, prefix)
			if is_one(val, []string{"auto", "hidden", "clip", "visible", "scroll"}) {
				prop := prefix == "overflow-x-" ? "overflow-x" : (prefix == "overflow-y-" ? "overflow-y" : "overflow")
				bldr := strings.builder_make()
				emit_decl(&bldr, prop, val, important)
				return Rule_Decl{decls = strings.to_string(bldr), priority = 28, ok = true}
			}
		}
	}
	if starts_with(b, "place-items-") || starts_with(b, "place-content-") || starts_with(b, "place-self-") {
		prop := "place-items"
		val := after_prefix(b, "place-items-")
		if starts_with(b, "place-content-") { prop = "place-content"; val = after_prefix(b, "place-content-") }
		if starts_with(b, "place-self-") { prop = "place-self"; val = after_prefix(b, "place-self-") }
		bldr := strings.builder_make(); emit_decl(&bldr, prop, val, important)
		return Rule_Decl{decls = strings.to_string(bldr), priority = 35, ok = true}
	}

	// fill / stroke / outline colors.
	for prefix in ([]string{"fill-", "stroke-"}) {
		if starts_with(b, prefix) {
			val := after_prefix(b, prefix)
			if css, ok := color_css(val, custom_colors); ok {
				bldr := strings.builder_make(); emit_decl(&bldr, prefix == "fill-" ? "fill" : "stroke", css, important)
				return Rule_Decl{decls = strings.to_string(bldr), priority = 56, ok = true}
			}
		}
	}

	return {}
}

