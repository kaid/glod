// Candidate scanner: extracts class candidates from string literals in source
// files. It is intentionally rule-agnostic; the CSS generator filters unknown
// candidates, so comments/ordinary words produce no output.
package build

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
		for i < len(literal) && (literal[i] == ' ' || literal[i] == '\t' || literal[i] == '\n' || literal[i] == '\r') do i += 1
		start := i
		for i < len(literal) && literal[i] != ' ' && literal[i] != '\t' && literal[i] != '\n' && literal[i] != '\r' do i += 1
		if start >= i do continue
		token := literal[start:i]
		// Drop surrounding punctuation common in HTML/attribute fragments.
		for len(token) > 0 && (token[0] == ';' || token[0] == ',' || token[0] == '"' || token[0] == '\'') do token = token[1:]
		for len(token) > 0 && (token[len(token) - 1] == ';' || token[len(token) - 1] == ',' || token[len(token) - 1] == '"' || token[len(token) - 1] == '\'') do token = token[:len(token) - 1]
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
		strings.has_suffix(path, ".htm")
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
