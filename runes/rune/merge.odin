// Rune runtime: zero-dependency class composition + deterministic conflict merging.
// Compiles on native and js_wasm32; no OS/filesystem imports.
package rune

import "core:strings"

Merge_Token :: struct {
	class:   string,
	variant: string,
	base:    string,
	group:   string,
}

// Split top-level variant prefix from the utility base. Colons inside [...]
// arbitrary values (e.g. bg-[url(a:b)]) do not split.
split_variant_base :: proc(class: string) -> (variant, base: string) {
	depth := 0
	last_colon := -1
	for i in 0..<len(class) {
		switch class[i] {
		case '[': depth += 1
		case ']': if depth > 0 do depth -= 1
		case ':':
			if depth == 0 do last_colon = i
		}
	}
	if last_colon >= 0 do return class[:last_colon + 1], class[last_colon + 1:]
	return "", class
}

strip_important_negative :: proc(base: string) -> string {
	b := base
	if len(b) > 0 && b[0] == '!' do b = b[1:]
	if len(b) > 0 && b[0] == '-' do b = b[1:]
	return b
}

starts :: proc(s, prefix: string) -> bool {
	return strings.has_prefix(s, prefix)
}

is_one_of :: proc(s: string, values: []string) -> bool {
	for v in values do if s == v do return true
	return false
}

is_numeric_value :: proc(s: string) -> bool {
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

// Property group used for conflict detection. Two tokens with the same group
// (or conflicting directional groups) and equal variant prefix override.
class_group :: proc(base: string) -> string {
	b := strip_important_negative(base)
	if len(b) == 0 do return strings.concatenate([]string{"unknown:", base}, context.temp_allocator)

	// Display / position / layout keywords.
	if is_one_of(b, []string{"block", "inline-block", "inline", "flex", "inline-flex", "grid", "inline-grid", "hidden", "contents", "table", "table-row", "table-cell", "flow-root", "list-item"}) {
		return "display"
	}
	if is_one_of(b, []string{"static", "fixed", "absolute", "relative", "sticky"}) do return "position"
	if is_one_of(b, []string{"visible", "invisible", "collapse"}) do return "visibility"
	if is_one_of(b, []string{"italic", "not-italic"}) do return "font-style"
	if is_one_of(b, []string{"underline", "no-underline", "line-through", "overline"}) do return "text-decoration-line"
	if is_one_of(b, []string{"uppercase", "lowercase", "capitalize", "normal-case"}) do return "text-transform"
	if is_one_of(b, []string{"truncate", "text-ellipsis", "text-clip"}) do return "text-overflow"
	if is_one_of(b, []string{"antialiased", "subpixel-antialiased"}) do return "font-smoothing"
	if b == "border" || b == "ring" || b == "shadow" || b == "rounded" do return b

	// Directional spacing / radii / border sides.
	for prefix in ([]string{"space-x-", "space-y-", "gap-x-", "gap-y-", "gap-"}) {
		if starts(b, prefix) do return prefix[:len(prefix) - 1]
	}
	spacing_bases := []string{"p", "px", "py", "pt", "pr", "pb", "pl", "ps", "pe", "m", "mx", "my", "mt", "mr", "mb", "ml", "ms", "me"}
	for item in spacing_bases {
		prefix := strings.concatenate([]string{item, "-"}, context.temp_allocator)
		if b == item || starts(b, prefix) {
			sb := item
			family := "pad_"
			if sb[0] == 'm' {
				family = "mar_"
				if len(sb) > 1 do sb = sb[1:]
			} else if len(sb) > 1 {
				sb = sb[1:]
			}
			if sb == "x" do sb = "px"
			if sb == "y" do sb = "py"
			return strings.concatenate([]string{family, sb}, context.temp_allocator)
		}
	}

	// Sizing.
	for prefix in ([]string{"min-w-", "max-w-", "min-h-", "max-h-", "size-", "w-", "h-", "basis-", "inset-x-", "inset-y-", "inset-", "top-", "right-", "bottom-", "left-", "translate-x-", "translate-y-", "scale-", "rotate-", "z-", "order-", "aspect-", "columns-"}) {
		if starts(b, prefix) do return prefix[:len(prefix) - 1]
	}
	if b == "inset" || b == "size" do return b

	// Typography sizes/weights/tracking.
	if starts(b, "text-") {
		rest := b[len("text-"):]
		if is_one_of(rest, []string{"xs", "sm", "base", "lg", "xl", "2xl", "3xl", "4xl", "5xl", "6xl", "7xl", "8xl", "9xl"}) do return "font-size"
		if is_one_of(rest, []string{"left", "center", "right", "justify", "start", "end"}) do return "text-align"
		if starts(rest, "wrap") || is_one_of(rest, []string{"nowrap", "balance", "pretty"}) do return "text-wrap"
		if starts(rest, "[") && (strings.contains(rest, "px") || strings.contains(rest, "rem") || strings.contains(rest, "em") || strings.contains(rest, "calc(")) do return "font-size"
		return "text-color"
	}
	if starts(b, "font-") {
		rest := b[len("font-"):]
		if is_one_of(rest, []string{"sans", "serif", "mono"}) do return "font-family"
		return "font-weight"
	}
	if starts(b, "leading-") do return "line-height"
	if starts(b, "tracking-") do return "letter-spacing"

	// Colors and background sub-properties.
	if starts(b, "bg-") {
		rest := b[len("bg-"):]
		if is_one_of(rest, []string{"cover", "contain", "auto"}) do return "bg-size"
		if is_one_of(rest, []string{"center", "top", "bottom", "left", "right", "top-left", "top-right", "bottom-left", "bottom-right"}) do return "bg-position"
		if starts(rest, "clip-") do return "bg-clip"
		if starts(rest, "origin-") do return "bg-origin"
		if is_one_of(rest, []string{"fixed", "local", "scroll"}) do return "bg-attachment"
		if starts(rest, "gradient-") do return "bg-image"
		return "bg-color"
	}
	if starts(b, "border-") {
		rest := b[len("border-"):]
		if is_one_of(rest, []string{"solid", "dashed", "dotted", "double", "hidden", "none"}) do return "border-style"
		if starts(rest, "t-") || starts(rest, "b-") || starts(rest, "l-") || starts(rest, "r-") || starts(rest, "x-") || starts(rest, "y-") {
			side := rest[:1]
			val := rest[2:]
			if is_numeric_value(val) || val == "px" do return strings.concatenate([]string{"border-width-", side}, context.temp_allocator)
			return strings.concatenate([]string{"border-color-", side}, context.temp_allocator)
		}
		if is_numeric_value(rest) || rest == "px" || rest == "0" do return "border-width"
		if starts(rest, "[") && (strings.contains(rest, "px") || strings.contains(rest, "rem")) do return "border-width"
		return "border-color"
	}
	if starts(b, "ring-offset-") {
		rest := b[len("ring-offset-"):]
		if is_numeric_value(rest) || rest == "px" do return "ring-offset-width"
		return "ring-offset-color"
	}
	if starts(b, "ring-") {
		rest := b[len("ring-"):]
		if is_numeric_value(rest) || rest == "px" || rest == "0" do return "ring-width"
		if rest == "inset" do return "ring-inset"
		return "ring-color"
	}
	if starts(b, "rounded-") {
		rest := b[len("rounded-"):]
		for side in ([]string{"t", "r", "b", "l", "s", "e"}) {
			if rest == side || starts(rest, strings.concatenate([]string{side, "-"}, context.temp_allocator)) do return strings.concatenate([]string{"rounded-", side}, context.temp_allocator)
		}
		return "rounded"
	}
	if starts(b, "shadow-") {
		rest := b[len("shadow-"):]
		if is_one_of(rest, []string{"sm", "md", "lg", "xl", "2xl", "inner", "none"}) do return "shadow"
		return "shadow-color"
	}
	if starts(b, "flex-") {
		rest := b[len("flex-"):]
		if is_one_of(rest, []string{"row", "row-reverse", "col", "col-reverse"}) do return "flex-direction"
		if is_one_of(rest, []string{"wrap", "wrap-reverse", "nowrap"}) do return "flex-wrap"
		return "flex"
	}
	if starts(b, "grid-cols-") do return "grid-cols"
	if starts(b, "grid-rows-") do return "grid-rows"
	if starts(b, "col-span-") || starts(b, "col-start-") || starts(b, "col-end-") do return "col"
	if starts(b, "row-span-") || starts(b, "row-start-") || starts(b, "row-end-") do return "row"
	if strings.has_prefix(b, "-translate-") do return "translate"
	if starts(b, "translate-") do return "translate"
	if starts(b, "items-") || starts(b, "justify-") || starts(b, "content-") || starts(b, "self-") || starts(b, "place-") do return b[:strings.index_byte(b, '-')]
	if starts(b, "overflow-") || b == "overflow" {
		rest := strings.trim_prefix(b, "overflow-")
		if starts(rest, "x-") do return "overflow-x"
		if starts(rest, "y-") do return "overflow-y"
		return "overflow"
	}
	if starts(b, "object-") do return "object"
	if starts(b, "opacity-") do return "opacity"
	if starts(b, "gap-") do return "gap"
	if starts(b, "cursor-") do return "cursor"
	if starts(b, "select-") do return "user-select"
	if starts(b, "pointer-events-") do return "pointer-events"
	if starts(b, "transition") || starts(b, "duration-") || starts(b, "ease-") || starts(b, "delay-") do return "transition"
	if starts(b, "animate-") do return "animate"
	if starts(b, "fill-") do return "fill"
	if starts(b, "stroke-") do return "stroke"
	if starts(b, "outline-") || b == "outline" do return "outline"
	if starts(b, "divide-") do return "divide"
	if starts(b, "whitespace-") do return "whitespace"
	if starts(b, "break-") do return "word-break"
	if starts(b, "align-") do return "vertical-align"
	if starts(b, "decoration-") do return "text-decoration"
	if starts(b, "sr-only") || b == "sr-only" do return "sr"
	return strings.concatenate([]string{"unknown:", b}, context.temp_allocator)
}

spacing_side :: proc(group: string) -> string {
	if strings.has_prefix(group, "pad_") do return group[4:]
	if strings.has_prefix(group, "mar_") do return group[4:]
	return ""
}

// Does a newly appended token conflict with an existing token's group?
group_conflicts :: proc(new_group, old_group: string) -> bool {
	if new_group == old_group do return true
	new_side := spacing_side(new_group)
	old_side := spacing_side(old_group)
	if len(new_side) > 0 && len(old_side) > 0 {
		if new_group[:4] != old_group[:4] do return false
		if new_side == "p" do return true // shorthand padding clears any prior side
		if new_side == "px" do return old_side == "pl" || old_side == "pr" || old_side == "ps" || old_side == "pe"
		if new_side == "py" do return old_side == "pt" || old_side == "pb"
		return false
	}
	if new_group == "rounded" && strings.has_prefix(old_group, "rounded-") do return true
	if strings.has_prefix(new_group, "rounded-") && old_group == "rounded" do return true
	if new_group == "border-width" && strings.has_prefix(old_group, "border-width-") do return true
	if new_group == "ring-width" && old_group == "ring-width" do return true
	if new_group == "shadow" && old_group == "shadow-color" do return false
	if new_group == "size" do return old_group == "w" || old_group == "h" || old_group == "size"
	return false
}

// Combine class fragments, dropping empty parts and resolving conflicts
// deterministically. Right-most classes win within the same variant prefix.
cx :: proc(parts: ..string) -> string {
	tokens := make([dynamic]Merge_Token, 0, 8, context.temp_allocator)
	defer delete(tokens)

	for part in parts {
		if len(part) == 0 do continue
		i := 0
		for i < len(part) {
			for i < len(part) && (part[i] == ' ' || part[i] == '\t' || part[i] == '\n' || part[i] == '\r') do i += 1
			start := i
			for i < len(part) && part[i] != ' ' && part[i] != '\t' && part[i] != '\n' && part[i] != '\r' do i += 1
			if start >= i do continue
			class := part[start:i]
			variant, base := split_variant_base(class)
			group := class_group(base)
			// Remove conflicts with identical variant prefix.
			write := 0
			for j in 0..<len(tokens) {
				old := tokens[j]
				conflict := old.variant == variant && (old.class == class || group_conflicts(group, old.group))
				if !conflict {
					tokens[write] = old
					write += 1
				}
			}
			resize(&tokens, write)
			append(&tokens, Merge_Token{class = class, variant = variant, base = base, group = group})
		}
	}

	b := strings.builder_make()
	for tok, i in tokens {
		if i > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, tok.class)
	}
	return strings.to_string(b)
}

// Alias with a direct name for callers that want merging semantics explicitly.
merge :: proc(parts: ..string) -> string {
	return cx(..parts)
}
