package app

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"

is_allowed_html_tag :: proc(tag: string) -> bool {
	switch tag {
	case "p", "br", "h2", "h3", "blockquote", "pre", "code", "ul", "ol", "li", "strong", "b", "em", "i", "a", "hr", "figure", "figcaption", "img":
		return true
	}
	return false
}

html_tag_name :: proc(raw: string) -> (name: string, closing: bool) {
	s := strings.trim_space(raw)
	if len(s) == 0 do return "", false
	if s[0] == '/' {
		closing = true
		s = strings.trim_space(s[1:])
	}
	if strings.has_suffix(s, "/") do s = strings.trim_space(s[:len(s) - 1])
	end := 0
	for end < len(s) {
		ch := s[end]
		if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' do break
		end += 1
	}
	name = strings.to_lower(s[:end], context.temp_allocator)
	if name == "div" do name = "p"
	if name == "b" do name = "strong"
	if name == "i" do name = "em"
	return name, closing
}

html_find_href :: proc(raw: string) -> (string, bool) {
	lower := strings.to_lower(raw, context.temp_allocator)
	idx := strings.index(lower, "href")
	if idx < 0 do return "", false
	p := idx + 4
	for p < len(raw) && (raw[p] == ' ' || raw[p] == '\t' || raw[p] == '\n' || raw[p] == '\r') do p += 1
	if p >= len(raw) || raw[p] != '=' do return "", false
	p += 1
	for p < len(raw) && (raw[p] == ' ' || raw[p] == '\t' || raw[p] == '\n' || raw[p] == '\r') do p += 1
	if p >= len(raw) do return "", false
	if raw[p] == '"' || raw[p] == '\'' {
		q := raw[p]
		p += 1
		start := p
		for p < len(raw) && raw[p] != q do p += 1
		return raw[start:p], true
	}
	start := p
	for p < len(raw) && raw[p] != ' ' && raw[p] != '\t' && raw[p] != '\n' && raw[p] != '\r' do p += 1
	return raw[start:p], true
}

html_find_attr :: proc(raw, attr_name: string) -> (string, bool) {
	lower := strings.to_lower(raw, context.temp_allocator)
	idx := strings.index(lower, strings.to_lower(attr_name, context.temp_allocator))
	if idx < 0 do return "", false
	p := idx + len(attr_name)
	for p < len(raw) && (raw[p] == ' ' || raw[p] == '\t' || raw[p] == '\n' || raw[p] == '\r') do p += 1
	if p >= len(raw) || raw[p] != '=' do return "", false
	p += 1
	for p < len(raw) && (raw[p] == ' ' || raw[p] == '\t' || raw[p] == '\n' || raw[p] == '\r') do p += 1
	if p >= len(raw) do return "", false
	if raw[p] == '"' || raw[p] == '\'' {
		q := raw[p]
		p += 1
		start := p
		for p < len(raw) && raw[p] != q do p += 1
		return raw[start:p], true
	}
	start := p
	for p < len(raw) && raw[p] != ' ' && raw[p] != '\t' && raw[p] != '\n' && raw[p] != '\r' do p += 1
	return raw[start:p], true
}

html_url_has_unsafe_chars :: proc(u: string) -> bool {
	for i in 0..<len(u) {
		if u[i] < 32 || u[i] == 127 || u[i] == '\\' do return true
	}
	return false
}

html_safe_image_url :: proc(url: string) -> bool {
	u := strings.trim_space(url)
	if len(u) == 0 || html_url_has_unsafe_chars(u) do return false
	if strings.has_prefix(u, "//") do return false
	return strings.has_prefix(u, "http://") || strings.has_prefix(u, "https://") || strings.has_prefix(u, "/uploads/") || strings.has_prefix(u, "/")
}

html_safe_url :: proc(url: string) -> bool {
	u := strings.trim_space(url)
	if len(u) == 0 || html_url_has_unsafe_chars(u) do return false
	if strings.has_prefix(u, "//") do return false
	return strings.has_prefix(u, "http://") || strings.has_prefix(u, "https://") || strings.has_prefix(u, "mailto:") || strings.has_prefix(u, "/") || strings.has_prefix(u, "#")
}

sanitize_html :: proc(input: string) -> string {
	out := strings.builder_make()
	stack := make([dynamic]string, 0, 8, context.temp_allocator)
	defer delete(stack)
	i := 0
	for i < len(input) {
		if input[i] == '<' {
			if strings.has_prefix(input[i:], "<!--") {
				end := strings.index(input[i + 4:], "-->")
				if end < 0 do break
				i = i + 4 + end + 3
				continue
			}
			// Find matching '>' (attributes may contain quoted >).
			j := i + 1
			quote: u8 = 0
			for j < len(input) {
				ch := input[j]
				if quote != 0 {
					if ch == quote do quote = 0
				} else if ch == '"' || ch == '\'' {
					quote = ch
				} else if ch == '>' {
					break
				}
				j += 1
			}
			if j >= len(input) do break
			raw := input[i + 1:j]
			name, closing := html_tag_name(raw)
			i = j + 1
			if !is_allowed_html_tag(name) do continue
			if closing {
				idx := -1
				for k := len(stack) - 1; k >= 0; k -= 1 {
					if stack[k] == name {
						idx = k
						break
					}
				}
				if idx >= 0 {
					for len(stack) - 1 >= idx {
						t := pop(&stack)
						strings.write_string(&out, "</")
						strings.write_string(&out, t)
						strings.write_byte(&out, '>')
					}
				}
				continue
			}
			if name == "br" {
				strings.write_string(&out, "<br>")
				continue
			}
			if name == "hr" {
				strings.write_string(&out, "<hr>")
				continue
			}
			if name == "img" {
				if src, sok := html_find_attr(raw, "src"); sok && html_safe_image_url(src) {
					alt := ""
					if av, aok := html_find_attr(raw, "alt"); aok do alt = av
					strings.write_string(&out, "<img src=\"")
					html_escape_attr(&out, strings.trim_space(src))
					strings.write_string(&out, "\" alt=\"")
					html_escape_attr(&out, alt)
					strings.write_string(&out, "\">")
				}
				continue
			}
			// Auto-close paragraph before block elements (browser contenteditable
			// sometimes nests them inside <p>).
			block_tag := name == "p" || name == "h2" || name == "h3" || name == "blockquote" || name == "pre" || name == "ul" || name == "ol" || name == "figure"
			if block_tag && len(stack) > 0 && stack[len(stack) - 1] == "p" {
				pop(&stack)
				strings.write_string(&out, "</p>")
			}
			strings.write_byte(&out, '<')
			strings.write_string(&out, name)
			if name == "a" {
				if href, ok := html_find_href(raw); ok && html_safe_url(href) {
					strings.write_string(&out, " href=\"")
					html_escape_attr(&out, strings.trim_space(href))
					strings.write_string(&out, "\" target=\"_blank\" rel=\"noopener noreferrer\"")
				}
			}
			strings.write_byte(&out, '>')
			append(&stack, strings.clone(name, context.temp_allocator))
		} else {
			start := i
			for i < len(input) && input[i] != '<' do i += 1
			write_text_safe(&out, input[start:i])
		}
	}
	for len(stack) > 0 {
		t := pop(&stack)
		strings.write_string(&out, "</")
		strings.write_string(&out, t)
		strings.write_byte(&out, '>')
	}
	return strings.to_string(out)
}

strip_html_tags :: proc(html: string) -> string {
	out := strings.builder_make()
	i := 0
	for i < len(html) {
		if html[i] == '<' {
			j := strings.index_byte(html[i:], '>')
			if j < 0 do break
			// Block-ish tags contribute a space separator for word counting.
			tag_raw := html[i + 1:i + j]
			lower := strings.to_lower(tag_raw, context.temp_allocator)
			if strings.has_prefix(lower, "/") || strings.has_prefix(lower, "br") do strings.write_byte(&out, ' ')
			i = i + j + 1
			continue
		}
		// Decode basic entities while copying text.
		if html[i] == '&' {
			if strings.has_prefix(html[i:], "&amp;") { strings.write_byte(&out, '&'); i += 5; continue }
			if strings.has_prefix(html[i:], "&lt;") { strings.write_byte(&out, '<'); i += 4; continue }
			if strings.has_prefix(html[i:], "&gt;") { strings.write_byte(&out, '>'); i += 4; continue }
			if strings.has_prefix(html[i:], "&quot;") { strings.write_byte(&out, '"'); i += 6; continue }
			if strings.has_prefix(html[i:], "&#39;") { strings.write_byte(&out, '\''); i += 5; continue }
			if strings.has_prefix(html[i:], "&nbsp;") { strings.write_byte(&out, ' '); i += 6; continue }
		}
		strings.write_byte(&out, html[i])
		i += 1
	}
	return strings.to_string(out)
}

// Convert Markdown or already-rich HTML into sanitized rich HTML for the
// WYSIWYG editor / article renderer.
editor_html :: proc(body: string) -> string {
	if looks_like_html(body) do return sanitize_html(body)
	return markdown_to_html(body)
}

story_html :: proc(body: string) -> string {
	if looks_like_html(body) do return sanitize_html(body)
	return markdown_to_html(body)
}


// ---------------------------------------------------------------------------
// Text diff helpers for revision comparison
// ---------------------------------------------------------------------------

html_to_diff_text :: proc(html: string) -> string {
	b := strings.builder_make()
	i := 0
	for i < len(html) {
		if html[i] == '<' {
			end := strings.index_byte(html[i:], '>')
			if end < 0 do break
			raw := html[i + 1:i + end]
			trimmed := strings.trim_space(raw)
			lower := strings.to_lower(trimmed, context.temp_allocator)
			is_close := len(lower) > 0 && lower[0] == '/'
			name := is_close ? lower[1:] : lower
			if sp := strings.index_any(name, " \t\r\n"); sp >= 0 do name = name[:sp]
			block := name == "p" || name == "h1" || name == "h2" || name == "h3" || name == "h4" ||
				name == "li" || name == "blockquote" || name == "pre" || name == "figure" ||
				name == "figcaption" || name == "div" || name == "section" || name == "article" ||
				name == "br" || name == "hr"
			if block do strings.write_byte(&b, '\n')
			i += end + 1
			continue
		}
		strings.write_byte(&b, html[i])
		i += 1
	}
	plain := strip_html_tags(strings.to_string(b))
	// Trim trailing empty lines.
	t := plain
	for len(t) > 0 && (t[len(t)-1] == '\n' || t[len(t)-1] == '\r' || t[len(t)-1] == ' ') do t = t[:len(t)-1]
	return t
}

split_diff_lines :: proc(s: string) -> []string {
	out := make([dynamic]string, 0, 8)
	start := 0
	for i := 0; i <= len(s); i += 1 {
		if i == len(s) || s[i] == '\n' {
			line := s[start:i]
			if len(line) > 0 && line[len(line)-1] == '\r' do line = line[:len(line)-1]
			append(&out, line)
			start = i + 1
		}
	}
	if len(out) == 1 && len(out[0]) == 0 do clear(&out)
	return out[:]
}

make_diff_line :: proc(kind: int, text: string) -> Diff_Line {
	text_value := len(text) == 0 ? " " : text
	switch kind {
	case 1:
		return Diff_Line{prefix = "+", prefix_class = "diff-prefix diff-add", row_class = "diff-row diff-add", text = text_value}
	case -1:
		return Diff_Line{prefix = "-", prefix_class = "diff-prefix diff-del", row_class = "diff-row diff-del", text = text_value}
	}
	return Diff_Line{prefix = " ", prefix_class = "diff-prefix diff-same", row_class = "diff-row diff-same", text = text_value}
}

diff_text_lines :: proc(old_text, new_text: string) -> []Diff_Line {
	a := split_diff_lines(old_text)
	b := split_diff_lines(new_text)
	n := len(a)
	m := len(b)
	out := make([dynamic]Diff_Line, 0, n + m + 1)
	if n == 0 && m == 0 {
		append(&out, make_diff_line(0, ""))
		return out[:]
	}
	if n > 320 || m > 320 {
		maxn := max(n, m)
		for i in 0..<maxn {
			x := i < n ? a[i] : ""
			y := i < m ? b[i] : ""
			if x == y {
				if i < n || i < m do append(&out, make_diff_line(0, x))
			} else {
				if i < n do append(&out, make_diff_line(-1, x))
				if i < m do append(&out, make_diff_line(1, y))
			}
		}
		return out[:]
	}
	cols := m + 1
	dp := make([]int, (n + 1) * cols)
	defer delete(dp)
	for i := n - 1; i >= 0; i -= 1 {
		for j := m - 1; j >= 0; j -= 1 {
			if a[i] == b[j] {
				dp[i * cols + j] = dp[(i + 1) * cols + j + 1] + 1
			} else {
				x := dp[(i + 1) * cols + j]
				y := dp[i * cols + j + 1]
				dp[i * cols + j] = max(x, y)
			}
		}
	}
	i, j := 0, 0
	for i < n && j < m {
		if a[i] == b[j] {
			append(&out, make_diff_line(0, a[i]))
			i += 1; j += 1
		} else if dp[(i + 1) * cols + j] >= dp[i * cols + j + 1] {
			append(&out, make_diff_line(-1, a[i]))
			i += 1
		} else {
			append(&out, make_diff_line(1, b[j]))
			j += 1
		}
	}
	for i < n {
		append(&out, make_diff_line(-1, a[i]))
		i += 1
	}
	for j < m {
		append(&out, make_diff_line(1, b[j]))
		j += 1
	}
	return out[:]
}


// ---------------------------------------------------------------------------
// datetime-local parsing / formatting (UTC, accepts optional seconds)
// ---------------------------------------------------------------------------

parse_datetime_local :: proc(s: string) -> (i64, bool) {
	t := strings.trim_space(s)
	if len(t) < 16 do return 0, false
	if t[4] != '-' || t[7] != '-' || (t[10] != 'T' && t[10] != ' ') || t[13] != ':' do return 0, false
	parse_num :: proc(text: string) -> (int, bool) {
		v := 0
		for i in 0..<len(text) {
			c := text[i]
			if c < '0' || c > '9' do return 0, false
			v = v * 10 + int(c - '0')
		}
		return v, true
	}
	year, yok := parse_num(t[0:4]); month, mok := parse_num(t[5:7]); day, dok := parse_num(t[8:10])
	hour, hok := parse_num(t[11:13]); minute, miok := parse_num(t[14:16])
	if !yok || !mok || !dok || !hok || !miok do return 0, false
	second := 0
	if len(t) >= 19 && t[16] == ':' {
		sec, sok := parse_num(t[17:19]); if !sok do return 0, false
		second = sec
	}
	if month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || second > 59 do return 0, false
	tm, ok := time.components_to_time(year, month, day, hour, minute, second)
	if !ok do return 0, false
	return i64(tm._nsec / 1_000_000_000), true
}

format_datetime_local :: proc(ts: i64) -> string {
	if ts <= 0 do return ""
	t := time.Time{_nsec = ts * 1_000_000_000}
	dt, ok := time.time_to_datetime(t)
	if !ok do return ""
	return fmt.aprintf("%04d-%02d-%02dT%02d:%02d", int(dt.year), int(dt.month), int(dt.day), int(dt.hour), int(dt.minute))
}

format_datetime_utc :: proc(ts: i64) -> string {
	if ts <= 0 do return ""
	t := time.Time{_nsec = ts * 1_000_000_000}
	dt, ok := time.time_to_datetime(t)
	if !ok do return ""
	return fmt.aprintf("%s %02d:%02d UTC", format_date(ts), int(dt.hour), int(dt.minute))
}


media_href :: proc(q := "", sort := "", page := 1, base := "/workspace/media") -> string {
	b := strings.builder_make()
	strings.write_string(&b, base)
	if len(q) > 0 {
		strings.write_string(&b, "?q=")
		strings.write_string(&b, url_encode(q))
	} else if len(sort) > 0 || page > 1 {
		strings.write_string(&b, "?")
	}
	sep := len(q) > 0
	if len(sort) > 0 {
		if sep do strings.write_byte(&b, '&')
		strings.write_string(&b, "sort=")
		strings.write_string(&b, url_encode(sort))
		sep = true
	}
	if page > 1 {
		if sep do strings.write_byte(&b, '&')
		strings.write_string(&b, "page=")
		strings.write_string(&b, fmt.tprintf("%d", page))
	}
	if !sep do strings.write_string(&b, "media")
	return strings.to_string(b)
}

Email_Settings :: struct {
	host:     string,
	port:     string,
	user:     string,
	from:     string,
	tls_mode: string,
	tls_label: string,
	has_password: bool,
	configured: bool,
	summary:  string,
}

origin_from_host :: proc(host, proto: string) -> string {
	h := strings.trim_space(host)
	if len(h) == 0 || len(h) > 255 do return ""
	for i in 0..<len(h) {
		ch := h[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '.' || ch == '-' || ch == ':' || ch == '[' || ch == ']'
		if !ok do return ""
	}
	p := strings.to_lower(strings.trim_space(proto), context.allocator)
	if p != "https" do p = "http"
	return fmt.aprintf("%s://%s", p, h)
}

Presence_Person :: struct {
	id:           i64,
	username:     string,
	display_name: string,
	initial:      string,
	avatar:       string,
	editing:      bool,
}

Presence_Lease_View :: struct {
	display_name: string,
	username:     string,
	tab_id:       string,
	mine:         bool,
}

Presence_View :: struct {
	active:           []Presence_Person,
	has_lease:        bool,
	lease:            Presence_Lease_View,
	own_editing_tabs: int,
}

Presence_Story_View :: struct {
	story_id_raw: string,
	people:       []Presence_Person,
}
