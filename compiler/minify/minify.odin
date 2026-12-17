// Package minify: build-time asset minifiers used by `huginc` (embedded public
// assets, runes.css, app.wasm) and by the SFC code generator (scoped component
// CSS). Everything is intentionally self-contained: no external
// tools, no network, deterministic output, safe to run on every build.
//
// Philosophy: conservative. We never rewrite tokens inside strings, template
// literals or regex literals, we keep newlines in JavaScript for ASI safety,
// and we bail out (returning the input untouched) when a format looks corrupt.
package minify

import "core:strings"

// ---------------------------------------------------------------------------
// CSS
// ---------------------------------------------------------------------------

CSS_KEEP_BEFORE :: []u8{'{', '}', ',', ';', ':', '>', '(', ')', '~'}

css :: proc(src: string, allocator := context.allocator) -> string {
	out := make([dynamic]u8, 0, len(src) + 8, allocator)
	i := 0
	pending_space := false
	last: u8 = 0
	for i < len(src) {
		ch := src[i]
		if ch == '/' && i + 1 < len(src) && src[i + 1] == '*' {
			j := i + 2
			for j + 1 < len(src) && !(src[j] == '*' && src[j + 1] == '/') do j += 1
			i = min(j + 2, len(src))
			pending_space = true
			continue
		}
		if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '\f' {
			pending_space = true
			i += 1
			continue
		}
		if ch == '}' && len(out) > 0 && out[len(out) - 1] == ';' {
			pop(&out)
			last = len(out) > 0 ? out[len(out) - 1] : 0
		}
		if pending_space && last != 0 && !is_css_glue(last) && !is_css_glue(ch) {
			append(&out, ' ')
		}
		pending_space = false
		append(&out, ch)
		last = ch
		i += 1
	}
	return strings.clone(string(out[:]), allocator)
}

@(private = "file")
is_css_glue :: proc(ch: u8) -> bool {
	for c in CSS_KEEP_BEFORE {
		if c == ch do return true
	}
	return false
}

// ---------------------------------------------------------------------------
// JavaScript
// ---------------------------------------------------------------------------

js :: proc(src: string, allocator := context.allocator) -> string {
	out := make([dynamic]u8, 0, len(src) + 8, allocator)
	i := 0
	pending_space := false
	pending_newline := false
	last: u8 = 0
	for i < len(src) {
		ch := src[i]
		if ch == '/' && i + 1 < len(src) && src[i + 1] == '/' {
			for i < len(src) && src[i] != '\n' do i += 1
			pending_space = true
			continue
		}
		if ch == '/' && i + 1 < len(src) && src[i + 1] == '*' {
			j := i + 2
			for j + 1 < len(src) && !(src[j] == '*' && src[j + 1] == '/') do j += 1
			i = min(j + 2, len(src))
			pending_space = true
			continue
		}
		if ch == '\n' {
			pending_space = true
			pending_newline = true
			i += 1
			continue
		}
		if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\f' {
			pending_space = true
			i += 1
			continue
		}
		if pending_space {
			if pending_newline {
				// Preserve line breaks: removing them can change semantics via ASI.
				if len(out) > 0 && out[len(out) - 1] != '\n' do append(&out, '\n')
			} else if js_need_space(last, ch) {
				append(&out, ' ')
			}
			pending_space = false
			pending_newline = false
		}
		if ch == '"' || ch == '\'' || ch == '`' {
			if !copy_js_literal(src, &i, &out) do return strings.clone(src, allocator)
			last = out[len(out) - 1]
			continue
		}
		if ch == '/' && (js_starts_regex(last) || js_after_regex_keyword(out[:])) {
			if !copy_js_regex(src, &i, &out) do return strings.clone(src, allocator)
			last = out[len(out) - 1]
			continue
		}
		append(&out, ch)
		last = ch
		i += 1
	}
	// Trim leading/trailing blank lines.
	start := 0
	for start < len(out) && out[start] == '\n' do start += 1
	end := len(out)
	for end > start && (out[end - 1] == '\n' || out[end - 1] == ' ') do end -= 1
	return strings.clone(string(out[start:end]), allocator)
}

@(private = "file")
copy_js_literal :: proc(src: string, i: ^int, out: ^[dynamic]u8) -> bool {
	quote := src[i^]
	append(out, quote)
	i^ += 1
	for i^ < len(src) {
		c := src[i^]
		append(out, c)
		i^ += 1
		if c == '\\' {
			if i^ >= len(src) do return false
			append(out, src[i^])
			i^ += 1
			continue
		}
		if c == quote do return true
	}
	return false
}

// `return /re/`, `typeof /re/`, `case /re/:` … start a regex even though the
// previous character is a word character.
REGEX_KEYWORDS :: []string{"return", "typeof", "instanceof", "in", "of", "case", "do", "else", "yield", "await", "delete", "void", "new", "throw"}

@(private = "file")
js_after_regex_keyword :: proc(out: []u8) -> bool {
	end := len(out)
	for end > 0 && (out[end - 1] == ' ' || out[end - 1] == '\n') do end -= 1
	start := end
	for start > 0 && is_js_word(out[start - 1]) do start -= 1
	if start == end do return false
	word := string(out[start:end])
	for kw in REGEX_KEYWORDS {
		if word == kw do return true
	}
	return false
}

// A `/` starts a regex literal (rather than division) after punctuation,
// keywords or at the start of an expression. Anything identifier-like or a
// closing paren/bracket means division.
@(private = "file")
js_starts_regex :: proc(prev: u8) -> bool {
	if prev == 0 do return true
	if is_js_word(prev) do return false
	if prev == ')' || prev == ']' || prev == '"' || prev == '\'' || prev == '`' do return false
	return true
}

@(private = "file")
copy_js_regex :: proc(src: string, i: ^int, out: ^[dynamic]u8) -> bool {
	append(out, '/')
	i^ += 1
	in_class := false
	for i^ < len(src) {
		c := src[i^]
		append(out, c)
		i^ += 1
		if c == '\\' {
			if i^ >= len(src) do return false
			append(out, src[i^])
			i^ += 1
			continue
		}
		if c == '[' do in_class = true
		else if c == ']' do in_class = false
		else if c == '/' && !in_class do break
		else if c == '\n' do return false
	}
	// Flags
	for i^ < len(src) && is_js_word(src[i^]) {
		append(out, src[i^])
		i^ += 1
	}
	return true
}

@(private = "file")
is_js_word :: proc(ch: u8) -> bool {
	return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '$'
}

// Keep a space when tokens would otherwise merge into a different token or a
// comment (e.g. `return /re/`, `a - -b`, `a / *b`).
@(private = "file")
js_need_space :: proc(prev, next: u8) -> bool {
	if prev == 0 || next == 0 do return false
	// Merging two word characters would change tokenization (`typeof x`).
	if is_js_word(prev) && is_js_word(next) do return true
	// A keyword followed by `/` or `[` would otherwise become division/indexing.
	if is_js_word(prev) && (next == '/' || next == '[') do return true
	// Avoid creating `--`, `++`, `/*`, `//` from separate operators.
	if (prev == '+' || prev == '-' || prev == '/' || prev == '*') && (next == '+' || next == '-' || next == '/' || next == '*') do return true
	return false
}

// ---------------------------------------------------------------------------
// SVG
// ---------------------------------------------------------------------------

svg :: proc(src: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	i := 0
	pending_space := false
	for i < len(src) {
		ch := src[i]
		if ch == '<' && i + 3 < len(src) && src[i + 1] == '!' && src[i + 2] == '-' && src[i + 3] == '-' {
			j := i + 4
			for j + 2 < len(src) && !(src[j] == '-' && src[j + 1] == '-' && src[j + 2] == '>') do j += 1
			i = min(j + 3, len(src))
			pending_space = true
			continue
		}
		if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '\f' {
			pending_space = true
			i += 1
			continue
		}
		if pending_space {
			prev := last_byte(b)
			// Whitespace between tags or around attributes is irrelevant.
			if prev != 0 && prev != '>' && prev != '<' && ch != '>' && ch != '<' && ch != '/' do strings.write_byte(&b, ' ')
		}
		pending_space = false
		strings.write_byte(&b, ch)
		i += 1
	}
	return strings.to_string(b)
}

@(private = "file")
last_byte :: proc(b: strings.Builder) -> u8 {
	s := strings.to_string(b)
	if len(s) == 0 do return 0
	return s[len(s) - 1]
}

// ---------------------------------------------------------------------------
// WebAssembly
// ---------------------------------------------------------------------------

WASM_MAGIC :: []u8{0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00}

wasm_bytes :: proc(data: []u8, allocator := context.allocator) -> []u8 {
	if len(data) < 8 do return clone_bytes(data, allocator)
	magic := WASM_MAGIC
	for i in 0 ..< 8 {
		if data[i] != magic[i] do return clone_bytes(data, allocator)
	}
	out := make([dynamic]u8, 0, len(data), allocator)
	append(&out, ..data[:8])
	i := 8
	for i < len(data) {
		sec_id := data[i]
		i += 1
		size, n, ok := read_uleb(data, i)
		if !ok {
			// Corrupt stream: keep the rest untouched.
			append(&out, ..data[i - 1:])
			break
		}
		i += n
		end := i + int(size)
		if end > len(data) do end = len(data)
		// Custom sections (id 0) carry debug names, producers and other tooling
		// metadata. Dropping them does not change execution.
		if sec_id != 0 {
			append(&out, sec_id)
			append(&out, ..data[i - n:i])
			append(&out, ..data[i:end])
		}
		i = end
	}
	return out[:]
}

@(private = "file")
read_uleb :: proc(data: []u8, start: int) -> (value: u32, size: int, ok: bool) {
	result: u32
	shift := uint(0)
	i := start
	for i < len(data) {
		b := data[i]
		result |= u32(b & 0x7F) << shift
		i += 1
		if b & 0x80 == 0 {
			return result, i - start, true
		}
		shift += 7
		if shift > 28 do return 0, 0, false
	}
	return 0, 0, false
}

// ---------------------------------------------------------------------------
// PNG (strip metadata chunks) and JPEG (strip EXIF/XMP/comment segments)
// ---------------------------------------------------------------------------

png_bytes :: proc(data: []u8, allocator := context.allocator) -> []u8 {
	if len(data) < 8 do return clone_bytes(data, allocator)
	sig := []u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}
	head := sig
	for i in 0 ..< 8 {
		if data[i] != head[i] do return clone_bytes(data, allocator)
	}
	out := make([dynamic]u8, 0, len(data), allocator)
	append(&out, ..data[:8])
	i := 8
	for i + 12 <= len(data) {
		length := u32(data[i]) << 24 | u32(data[i + 1]) << 16 | u32(data[i + 2]) << 8 | u32(data[i + 3])
		kind := string(data[i + 4:i + 8])
		end := i + 12 + int(length)
		if end > len(data) do return clone_bytes(data, allocator)
		if !png_strip_chunk(kind) {
			append(&out, ..data[i:end])
		}
		i = end
		if kind == "IEND" do break
	}
	if i < len(data) do append(&out, ..data[i:])
	return out[:]
}

@(private = "file")
png_strip_chunk :: proc(kind: string) -> bool {
	switch kind {
	case "tEXt", "zTXt", "iTXt", "eXIf", "tIME", "bKGD", "hIST", "sBIT":
		return true
	}
	return false
}

jpeg_bytes :: proc(data: []u8, allocator := context.allocator) -> []u8 {
	if len(data) < 4 || data[0] != 0xFF || data[1] != 0xD8 do return clone_bytes(data, allocator)
	out := make([dynamic]u8, 0, len(data), allocator)
	append(&out, data[0], data[1])
	i := 2
	for i + 1 < len(data) {
		if data[i] != 0xFF {
			append(&out, ..data[i:])
			break
		}
		marker := data[i + 1]
		if marker == 0xD9 {
			append(&out, data[i], data[i + 1])
			i += 2
			break
		}
		if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) {
			append(&out, data[i], data[i + 1])
			i += 2
			continue
		}
		if i + 3 >= len(data) {
			append(&out, ..data[i:])
			break
		}
		length := int(data[i + 2]) << 8 | int(data[i + 3])
		end := i + 2 + length
		if end > len(data) {
			append(&out, ..data[i:])
			break
		}
		drop := false
		if marker == 0xFE { // COM
			drop = true
		} else if marker >= 0xE1 && marker <= 0xEF {
			// Keep ICC profiles (APP2 "ICC_PROFILE"), drop EXIF/XMP/IPTC/etc.
			if marker == 0xE2 && end - (i + 4) >= 11 && string(data[i + 4:i + 15]) == "ICC_PROFILE" {
				drop = false
			} else {
				drop = true
			}
		}
		if !drop {
			append(&out, ..data[i:end])
		}
		i = end
		// Entropy-coded scan data follows SOS; copy verbatim up to EOI.
		if marker == 0xDA {
			j := i
			for j + 1 < len(data) {
				if data[j] == 0xFF && data[j + 1] != 0x00 && !(data[j + 1] >= 0xD0 && data[j + 1] <= 0xD7) do break
				j += 1
			}
			if j + 1 < len(data) && data[j] == 0xFF && data[j + 1] == 0xD9 {
				append(&out, ..data[i:j + 2])
				i = j + 2
				break
			}
			append(&out, ..data[i:])
			i = len(data)
			break
		}
	}
	if i < len(data) do append(&out, ..data[i:])
	return out[:]
}

// ---------------------------------------------------------------------------
// Dispatch by file name
// ---------------------------------------------------------------------------

asset :: proc(name: string, data: []u8, allocator := context.allocator) -> []u8 {
	ext := ""
	for i := len(name) - 1; i >= 0; i -= 1 {
		if name[i] == '.' {
			ext = strings.to_lower(name[i + 1:], context.allocator)
			break
		}
	}
	switch ext {
	case "js", "mjs", "cjs":
		text := string(data)
		mined := js(text, allocator)
		return transmute([]u8)mined
	case "css":
		text := string(data)
		mined := css(text, allocator)
		return transmute([]u8)mined
	case "svg":
		text := string(data)
		mined := svg(text, allocator)
		return transmute([]u8)mined
	case "wasm":
		return wasm_bytes(data, allocator)
	case "png":
		return png_bytes(data, allocator)
	case "jpg", "jpeg":
		return jpeg_bytes(data, allocator)
	}
	return clone_bytes(data, allocator)
}

@(private = "file")
clone_bytes :: proc(data: []u8, allocator := context.allocator) -> []u8 {
	if len(data) == 0 do return nil
	out := make([]u8, len(data), allocator)
	copy(out, data)
	return out
}
