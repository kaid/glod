package build

import "core:fmt"
import "core:strconv"
import "core:strings"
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
