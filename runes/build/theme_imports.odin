package build

import "core:fmt"
import "core:os"
import "core:strings"

theme_path_dir :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' || path[i] == '\\' do return path[:i]
	}
	return "."
}

theme_path_join :: proc(base_file, rel: string) -> string {
	if len(rel) == 0 do return rel
	if rel[0] == '/' do return rel
	dir := theme_path_dir(base_file)
	if dir == "." || len(dir) == 0 do return rel
	return strings.concatenate([]string{dir, "/", rel}, context.allocator)
}

@(private = "file")
theme_import_target :: proc(inner: string) -> (target: string, ok: bool) {
	raw := strings.trim_space(inner)
	if len(raw) == 0 do return "", false
	if strings.has_prefix(raw, "url(") {
		end := strings.index_byte(raw, ')')
		if end < 0 do return "", false
		raw = strings.trim_space(raw[4:end])
		if len(raw) >= 2 && ((raw[0] == '"' && raw[len(raw)-1] == '"') || (raw[0] == '\'' && raw[len(raw)-1] == '\'')) {
			raw = raw[1:len(raw)-1]
		}
		return raw, len(raw) > 0
	}
	if raw[0] == '"' || raw[0] == '\'' {
		quote := raw[0]
		end := strings.index_byte(raw[1:], quote)
		if end < 0 do return "", false
		return raw[1:1 + end], true
	}
	return "", false
}

@(private = "file")
theme_is_remote_import :: proc(target: string) -> bool {
	return strings.has_prefix(target, "http://") || strings.has_prefix(target, "https://") || strings.has_prefix(target, "//") || strings.has_prefix(target, "data:")
}

theme_imports_expand_file :: proc(path: string, depth: int) -> (out: string, err: string) {
	if depth > 16 do return "", "theme @import nesting is too deep"
	data, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil do return "", fmt.tprintf("cannot read theme import %s", path)
	defer delete(data, context.allocator)
	src := string(data)
	b := strings.builder_make()
	pos := 0
	for pos < len(src) {
		ch := src[pos]
		if ch == '/' && pos + 1 < len(src) && src[pos + 1] == '*' {
			end := strings.index(src[pos + 2:], "*/")
			if end < 0 {
				strings.write_string(&b, src[pos:])
				break
			}
			stop := pos + 2 + end + 2
			strings.write_string(&b, src[pos:stop])
			pos = stop
			continue
		}
		if ch == '"' || ch == '\'' {
			quote := ch
			end := pos + 1
			for end < len(src) {
				if src[end] == '\\' && end + 1 < len(src) {
					end += 2
					continue
				}
				if src[end] == quote {
					end += 1
					break
				}
				end += 1
			}
			strings.write_string(&b, src[pos:end])
			pos = end
			continue
		}
		if ch == '@' && strings.has_prefix(src[pos:], "@import") {
			after := pos + len("@import")
			if after >= len(src) || !(src[after] == ' ' || src[after] == '\t' || src[after] == '\n' || src[after] == '\r' || src[after] == '"' || src[after] == '\'' || src[after] == 'u') {
				strings.write_byte(&b, ch)
				pos += 1
				continue
			}
			semi := strings.index_byte(src[after:], ';')
			if semi < 0 do return "", fmt.tprintf("@import without ';' in %s", path)
			inner := src[after:after + semi]
			target, tok := theme_import_target(inner)
			if !tok do return "", fmt.tprintf("invalid @import in %s", path)
			if theme_is_remote_import(target) {
				strings.write_string(&b, src[pos:after + semi + 1])
			} else {
				resolved := theme_path_join(path, target)
				expanded, ierr := theme_imports_expand_file(resolved, depth + 1)
				if len(ierr) > 0 do return "", ierr
				strings.write_string(&b, expanded)
				strings.write_byte(&b, '\n')
				delete(expanded)
			}
			pos = after + semi + 1
			continue
		}
		strings.write_byte(&b, ch)
		pos += 1
	}
	return strings.to_string(b), ""
}

expand_theme_imports :: proc(path: string) -> (css: string, ok: bool, err: string) {
	css, err = theme_imports_expand_file(path, 0)
	if len(err) > 0 do return "", false, err
	return css, true, ""
}
