// Candidate scanner: extracts class candidates from string literals in source
// files. It is intentionally rule-agnostic; the CSS generator filters unknown
// candidates, so comments/ordinary words produce no output.
package build

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

Scan_Result :: struct {
	candidates: []string,
	files:      int,
}

scan_text_into :: proc(source: string, set: ^map[string]bool) {
	i := 0
	n := len(source)
	for i < n {
		c := source[i]
		// Line comment.
		if c == '/' && i + 1 < n && source[i + 1] == '/' {
			i += 2
			for i < n && source[i] != '\n' do i += 1
			continue
		}
		// Block comment.
		if c == '/' && i + 1 < n && source[i + 1] == '*' {
			i += 2
			for i + 1 < n && !(source[i] == '*' && source[i + 1] == '/') do i += 1
			if i + 1 < n do i += 2
			continue
		}
		// Double-quoted / single-quoted string literal.
		if c == '"' || c == '\'' {
			quote := c
			i += 1
			lit := strings.builder_make()
			for i < n {
				ch := source[i]
				if ch == '\\' && i + 1 < n {
					i += 1
					switch source[i] {
					case 'n': strings.write_byte(&lit, '\n')
					case 't': strings.write_byte(&lit, '\t')
					case 'r': strings.write_byte(&lit, '\r')
					case: strings.write_byte(&lit, source[i])
					}
					i += 1
					continue
				}
				if ch == quote {
					i += 1
					break
				}
				strings.write_byte(&lit, ch)
				i += 1
			}
			scan_literal_into(strings.to_string(lit), set)
			continue
		}
		// Backtick raw string literal (Odin raw strings).
		if c == '`' {
			i += 1
			start := i
			for i < n && source[i] != '`' do i += 1
			scan_literal_into(source[start:i], set)
			if i < n do i += 1
			continue
		}
		i += 1
	}
}

scan_literal_into :: proc(literal: string, set: ^map[string]bool) {
	i := 0
	for i < len(literal) {
		// Skip whitespace and HTML/attribute punctuation.
		for i < len(literal) {
			ch := literal[i]
			if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '"' || ch == '\'' || ch == '<' || ch == '>' || ch == '=' || ch == '{' || ch == '}' || ch == ';' || ch == ',' {
				i += 1
				continue
			}
			break
		}
		if i >= len(literal) do break
		start := i
		depth := 0
		for i < len(literal) {
			ch := literal[i]
			if ch == '[' {
				depth += 1
				i += 1
				continue
			}
			if ch == ']' {
				if depth > 0 do depth -= 1
				i += 1
				continue
			}
			if depth == 0 {
				if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '"' || ch == '\'' || ch == '<' || ch == '>' || ch == '=' || ch == '{' || ch == '}' || ch == ';' || ch == ',' {
					break
				}
			}
			i += 1
		}
		token := literal[start:i]
		if len(token) > 0 {
			key := strings.clone(token, context.allocator)
			if key in set^ {
				delete(key)
			} else {
				set^[key] = true
			}
		}
	}
}

scan_ext_supported :: proc(path: string) -> bool {
	return strings.has_suffix(path, ".hg") ||
		strings.has_suffix(path, ".odin") ||
		strings.has_suffix(path, ".html") ||
		strings.has_suffix(path, ".htm") ||
		strings.has_suffix(path, ".js") ||
		strings.has_suffix(path, ".mjs") ||
		strings.has_suffix(path, ".cjs") ||
		strings.has_suffix(path, ".jsx") ||
		strings.has_suffix(path, ".ts") ||
		strings.has_suffix(path, ".tsx")
}

should_skip_dir :: proc(name: string) -> bool {
	if len(name) == 0 do return true
	if name[0] == '.' do return true
	return name == "node_modules" || name == "gen" || name == "build" || name == "target" || name == "dist"
}

scan_dir_recursive :: proc(dir: string, set: ^map[string]bool, files: ^int) -> bool {
	entries, derr := os.read_all_directory_by_path(dir, context.allocator)
	if derr != nil do return false
	defer os.file_info_slice_delete(entries, context.allocator)
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
	for e in entries {
		if e.type == .Directory {
			if should_skip_dir(e.name) do continue
			scan_dir_recursive(e.fullpath, set, files) or_return
		} else if scan_ext_supported(e.name) {
			data, rerr := os.read_entire_file(e.fullpath, context.allocator)
			if rerr != nil do continue
			scan_text_into(string(data), set)
			delete(data)
			files^ += 1
		}
	}
	return true
}

scan_content_dirs :: proc(dirs: []string) -> (result: Scan_Result, ok: bool) {
	set := make(map[string]bool)
	defer {
		for k in set do delete(k)
		delete(set)
	}
	files := 0
	for dir in dirs {
		if !scan_dir_recursive(dir, &set, &files) {
			return result, false
		}
	}
	out := make([]string, len(set))
	idx := 0
	for k in set {
		out[idx] = strings.clone(k, context.allocator)
		idx += 1
	}
	slice.sort(out)
	result.candidates = out
	result.files = files
	return result, true
}

free_scan_result :: proc(res: ^Scan_Result) {
	for c in res.candidates do delete(c)
	delete(res.candidates)
	res.candidates = nil
}

// Build a combined candidate map from an explicit text source (tests / embed
// integrations).
scan_text :: proc(source: string) -> []string {
	set := make(map[string]bool)
	defer {
		for k in set do delete(k)
		delete(set)
	}
	scan_text_into(source, &set)
	out := make([]string, len(set))
	idx := 0
	for k in set {
		out[idx] = strings.clone(k, context.allocator)
		idx += 1
	}
	slice.sort(out)
	return out
}


// ---------------------------------------------------------------------------
// Safelist support: literal classes and prefix wildcards (e.g. bg-*, p-*)
// ---------------------------------------------------------------------------

safelist_expand :: proc(entry: string) -> []string {
	e := strings.trim_space(entry)
	if len(e) == 0 || strings.has_prefix(e, "#") || strings.has_prefix(e, "//") do return nil
	star := strings.index_byte(e, '*')
	if star < 0 {
		out := make([dynamic]string, 0, 1)
		append(&out, strings.clone(e, context.allocator))
		return out[:]
	}
	prefix := e[:star]
	suffix := e[star + 1:]
	vals := make([dynamic]string, 0, 64)
	defer delete(vals)
	base := prefix
	if colon := strings.last_index_byte(base, ':'); colon >= 0 do base = base[colon + 1:]
	add_word := proc(vals: ^[dynamic]string, words: []string) {
		for w in words do append(vals, w)
	}
	add_nums := proc(vals: ^[dynamic]string) {
		for n in 0..=96 do append(vals, fmt.aprintf("%d", n))
	}
	is_spacing := strings.has_suffix(base, "p-") || strings.has_suffix(base, "m-") ||
		strings.has_suffix(base, "px-") || strings.has_suffix(base, "py-") ||
		strings.has_suffix(base, "pt-") || strings.has_suffix(base, "pr-") ||
		strings.has_suffix(base, "pb-") || strings.has_suffix(base, "pl-") ||
		strings.has_suffix(base, "mx-") || strings.has_suffix(base, "my-") ||
		strings.has_suffix(base, "mt-") || strings.has_suffix(base, "mr-") ||
		strings.has_suffix(base, "mb-") || strings.has_suffix(base, "ml-") ||
		strings.has_suffix(base, "gap-") || strings.has_suffix(base, "gap-x-") ||
		strings.has_suffix(base, "gap-y-") || strings.has_suffix(base, "space-x-") ||
		strings.has_suffix(base, "space-y-") || strings.has_suffix(base, "top-") ||
		strings.has_suffix(base, "right-") || strings.has_suffix(base, "bottom-") ||
		strings.has_suffix(base, "left-") || strings.has_suffix(base, "inset-")
	is_color := strings.has_suffix(base, "bg-") || strings.has_suffix(base, "text-") ||
		strings.has_suffix(base, "border-") || strings.has_suffix(base, "ring-") ||
		strings.has_suffix(base, "fill-") || strings.has_suffix(base, "stroke-") ||
		strings.has_suffix(base, "from-") || strings.has_suffix(base, "via-") ||
		strings.has_suffix(base, "to-") || strings.has_suffix(base, "outline-") ||
		strings.has_suffix(base, "accent-") || strings.has_suffix(base, "caret-") ||
		strings.has_suffix(base, "divide-") || strings.has_suffix(base, "shadow-")
	is_size := strings.has_suffix(base, "w-") || strings.has_suffix(base, "h-") ||
		strings.has_suffix(base, "size-") || strings.has_suffix(base, "min-w-") ||
		strings.has_suffix(base, "max-w-") || strings.has_suffix(base, "min-h-") ||
		strings.has_suffix(base, "max-h-")
	if strings.has_suffix(base, "opacity-") || strings.has_prefix(base, "opacity-") {
		for n in 0..=20 do append(&vals, fmt.aprintf("%d", n * 5))
	} else if is_spacing {
		add_nums(&vals)
		add_word(&vals, []string{"px", "0.5", "1.5", "2.5", "3.5", "auto"})
	} else if is_color {
		add_word(&vals, []string{
			"primary", "primary-foreground", "secondary", "secondary-foreground",
			"accent", "accent-foreground", "destructive", "destructive-foreground",
			"muted", "muted-foreground", "card", "card-foreground", "popover",
			"popover-foreground", "background", "foreground", "border", "input",
			"ring", "transparent", "current", "black", "white", "red-500", "green-500",
			"blue-500", "yellow-500", "gray-500", "slate-500", "zinc-500",
			"xs", "sm", "base", "lg", "xl", "2xl", "3xl", "4xl", "5xl",
			"left", "center", "right", "justify",
		})
	} else if is_size {
		add_word(&vals, []string{"auto", "full", "screen", "min", "max", "fit"})
		add_word(&vals, []string{"1/2", "1/3", "2/3", "1/4", "3/4", "1/5", "2/5", "3/5", "4/5", "1/6", "5/6", "1/12", "5/12", "7/12", "11/12"})
		add_nums(&vals)
		add_word(&vals, []string{"xs", "sm", "md", "lg", "xl", "2xl", "3xl", "4xl", "5xl", "prose", "screen-sm", "screen-md", "screen-lg", "screen-xl", "screen-2xl"})
	} else if strings.has_prefix(base, "rounded-") {
		add_word(&vals, []string{"none", "sm", "md", "lg", "xl", "2xl", "3xl", "full"})
	} else if strings.has_prefix(base, "z-") {
		add_word(&vals, []string{"0", "10", "20", "30", "40", "50", "auto"})
	} else if strings.has_prefix(base, "col-span-") || strings.has_prefix(base, "row-span-") || strings.has_prefix(base, "grid-cols-") {
		add_word(&vals, []string{"1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "full"})
	} else {
		add_word(&vals, []string{"0", "1", "2", "3", "4", "5", "6", "8", "10", "12", "16", "24", "32", "40", "48", "64"})
		add_word(&vals, []string{"sm", "md", "lg", "xl", "2xl", "full", "auto", "none", "flex", "block", "hidden", "primary", "muted", "round"})
	}
	out := make([dynamic]string, 0, len(vals))
	for v in vals {
		append(&out, fmt.aprintf("%s%s%s", prefix, v, suffix))
	}
	return out[:]
}

scan_safelist_file :: proc(path: string) -> (out: []string, ok: bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil do return nil, false
	defer delete(data)
	seen := make(map[string]bool)
	defer {
		for k in seen do delete(k)
		delete(seen)
	}
	res := make([dynamic]string, 0, 32)
	text := string(data)
	for line in strings.split_lines(text, context.temp_allocator) {
		l := strings.trim_space(line)
		if hash := strings.index_byte(l, '#'); hash >= 0 do l = strings.trim_space(l[:hash])
		if len(l) == 0 do continue
		for token in strings.split(l, " ", context.temp_allocator) {
			t := strings.trim_space(token)
			if len(t) == 0 do continue
			expanded := safelist_expand(t)
			for e in expanded {
				if e in seen {
					delete(e)
				} else {
					seen[strings.clone(e, context.allocator)] = true
					append(&res, strings.clone(e, context.allocator))
					delete(e)
				}
			}
			delete(expanded)
		}
	}
	return res[:], true
}
