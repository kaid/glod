package app

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"
parse_i64 :: proc(s: string) -> (i64, bool) {
	if len(s) == 0 do return 0, false
	v, ok := strconv.parse_i64(s)
	return v, ok
}

uid_from_local :: proc(uid: string) -> (i64, bool) {
	return parse_i64(uid)
}

parse_i64_or_zero :: proc(s: string) -> i64 {
	v, ok := parse_i64(s)
	if !ok do return 0
	return v
}

// ---------------------------------------------------------------------------
// Presentation helpers: word count, dates, safe Markdown -> HTML
// ---------------------------------------------------------------------------

word_count :: proc(text: string) -> int {
	plain := looks_like_html(text) ? strip_html_tags(text) : text
	count := 0
	in_word := false
	for i in 0..<len(plain) {
		ch := plain[i]
		is_space := ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r'
		if !is_space && !in_word {
			count += 1
			in_word = true
		} else if is_space {
			in_word = false
		}
	}
	return count
}

reading_time :: proc(text: string) -> int {
	words := word_count(text)
	mins := (words + 199) / 200
	if mins < 1 do mins = 1
	return mins
}

format_date :: proc(ts: i64) -> string {
	if ts <= 0 do return ""
	t := time.Time{_nsec = ts * 1_000_000_000}
	dt, ok := time.time_to_datetime(t)
	if !ok do return ""
	months := [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	mi := int(dt.month) - 1
	if mi < 0 || mi >= 12 do mi = 0
	return fmt.aprintf("%s %d, %d", months[mi], dt.day, dt.year)
}

html_escape_write :: proc(b: ^strings.Builder, s: string) {
	for i in 0..<len(s) {
		switch s[i] {
		case '&': strings.write_string(b, "&amp;")
		case '<': strings.write_string(b, "&lt;")
		case '>': strings.write_string(b, "&gt;")
		case '"': strings.write_string(b, "&quot;")
		case '\'': strings.write_string(b, "&#39;")
		case: strings.write_byte(b, s[i])
		}
	}
}

safe_url :: proc(url: string) -> bool {
	u := strings.trim_space(url)
	if len(u) == 0 do return false
	if strings.has_prefix(u, "http://") || strings.has_prefix(u, "https://") || strings.has_prefix(u, "mailto:") || strings.has_prefix(u, "/") || strings.has_prefix(u, "#") do return true
	return false
}

render_inline :: proc(text: string, out: ^strings.Builder) {
	i := 0
	for i < len(text) {
		ch := text[i]
		if ch == '`' {
			rel := strings.index_byte(text[i + 1:], '`')
			if rel > 0 {
				inner := text[i + 1:i + 1 + rel]
				strings.write_string(out, "<code>")
				html_escape_write(out, inner)
				strings.write_string(out, "</code>")
				i += rel + 2
				continue
			}
		}
		if ch == '[' {
			close_label := strings.index_byte(text[i + 1:], ']')
			if close_label > 0 {
				after := i + 1 + close_label + 1
				if after < len(text) && text[after] == '(' {
					close_url := strings.index_byte(text[after + 1:], ')')
					if close_url > 0 {
						label := text[i + 1:i + 1 + close_label]
						url := text[after + 1:after + 1 + close_url]
						if safe_url(url) {
							strings.write_string(out, "<a href=\"")
							html_escape_write(out, strings.trim_space(url))
							strings.write_string(out, "\" target=\"_blank\" rel=\"noopener noreferrer\">")
							render_inline(label, out)
							strings.write_string(out, "</a>")
							i = after + 1 + close_url + 1
							continue
						}
					}
				}
			}
		}
		if ch == '*' && i + 1 < len(text) && text[i + 1] == '*' {
			rel := strings.index(text[i + 2:], "**")
			if rel > 0 {
				strings.write_string(out, "<strong>")
				render_inline(text[i + 2:i + 2 + rel], out)
				strings.write_string(out, "</strong>")
				i += rel + 4
				continue
			}
		}
		if ch == '*' {
			rel := strings.index_byte(text[i + 1:], '*')
			if rel > 0 {
				strings.write_string(out, "<em>")
				render_inline(text[i + 1:i + 1 + rel], out)
				strings.write_string(out, "</em>")
				i += rel + 2
				continue
			}
		}
		switch ch {
		case '&': strings.write_string(out, "&amp;")
		case '<': strings.write_string(out, "&lt;")
		case '>': strings.write_string(out, "&gt;")
		case '"': strings.write_string(out, "&quot;")
		case '\'': strings.write_string(out, "&#39;")
		case: strings.write_byte(out, ch)
		}
		i += 1
	}
}

is_ordered_line :: proc(trimmed: string) -> bool {
	i := 0
	for i < len(trimmed) && trimmed[i] >= '0' && trimmed[i] <= '9' do i += 1
	return i > 0 && i + 1 < len(trimmed) && trimmed[i] == '.' && trimmed[i + 1] == ' '
}

markdown_to_html :: proc(body: string) -> string {
	out := strings.builder_make()
	lines, _ := strings.split_lines(body)
	i := 0
	for i < len(lines) {
		trimmed := strings.trim_space(lines[i])
		if len(trimmed) == 0 {
			i += 1
			continue
		}
		if strings.has_prefix(trimmed, "```") {
			i += 1
			strings.write_string(&out, "<pre><code>")
			for i < len(lines) && !strings.has_prefix(strings.trim_space(lines[i]), "```") {
				html_escape_write(&out, lines[i])
				strings.write_byte(&out, '\n')
				i += 1
			}
			if i < len(lines) do i += 1
			strings.write_string(&out, "</code></pre>")
			continue
		}
		if strings.has_prefix(trimmed, "### ") {
			strings.write_string(&out, "<h3>")
			render_inline(strings.trim_space(trimmed[4:]), &out)
			strings.write_string(&out, "</h3>")
			i += 1
			continue
		}
		if strings.has_prefix(trimmed, "## ") {
			strings.write_string(&out, "<h2>")
			render_inline(strings.trim_space(trimmed[3:]), &out)
			strings.write_string(&out, "</h2>")
			i += 1
			continue
		}
		if strings.has_prefix(trimmed, "# ") {
			strings.write_string(&out, "<h2>")
			render_inline(strings.trim_space(trimmed[2:]), &out)
			strings.write_string(&out, "</h2>")
			i += 1
			continue
		}
		if trimmed == "---" || trimmed == "***" {
			strings.write_string(&out, "<hr />")
			i += 1
			continue
		}
		if strings.has_prefix(trimmed, "> ") {
			strings.write_string(&out, "<blockquote><p>")
			first := true
			for i < len(lines) {
				t := strings.trim_space(lines[i])
				if !strings.has_prefix(t, "> ") do break
				if !first do strings.write_byte(&out, ' ')
				render_inline(strings.trim_space(t[2:]), &out)
				first = false
				i += 1
			}
			strings.write_string(&out, "</p></blockquote>")
			continue
		}
		if strings.has_prefix(trimmed, "- ") || strings.has_prefix(trimmed, "* ") {
			strings.write_string(&out, "<ul>")
			for i < len(lines) {
				t := strings.trim_space(lines[i])
				if !(strings.has_prefix(t, "- ") || strings.has_prefix(t, "* ")) do break
				strings.write_string(&out, "<li>")
				render_inline(strings.trim_space(t[2:]), &out)
				strings.write_string(&out, "</li>")
				i += 1
			}
			strings.write_string(&out, "</ul>")
			continue
		}
		if is_ordered_line(trimmed) {
			strings.write_string(&out, "<ol>")
			for i < len(lines) {
				t := strings.trim_space(lines[i])
				if !is_ordered_line(t) do break
				dot := strings.index_byte(t, '.')
				strings.write_string(&out, "<li>")
				render_inline(strings.trim_space(t[dot + 1:]), &out)
				strings.write_string(&out, "</li>")
				i += 1
			}
			strings.write_string(&out, "</ol>")
			continue
		}
		b := strings.builder_make()
		first := true
		for i < len(lines) {
			t := strings.trim_space(lines[i])
			if len(t) == 0 do break
			if !first && (strings.has_prefix(t, "# ") || strings.has_prefix(t, "## ") || strings.has_prefix(t, "### ") || strings.has_prefix(t, "> ") || strings.has_prefix(t, "- ") || strings.has_prefix(t, "```") || is_ordered_line(t)) do break
			if !first do strings.write_byte(&b, ' ')
			strings.write_string(&b, t)
			first = false
			i += 1
		}
		strings.write_string(&out, "<p>")
		render_inline(strings.to_string(b), &out)
		strings.write_string(&out, "</p>")
	}
	return strings.to_string(out)
}

truncate_utf8 :: proc(s: string, max_len: int) -> string {
	if max_len <= 0 do return ""
	if len(s) <= max_len do return s
	cut := max_len
	for cut > 0 && (s[cut] & 0xC0) == 0x80 do cut -= 1
	return s[:cut]
}

excerpt :: proc(body: string, max_len := 160) -> string {
	source := looks_like_html(body) ? strip_html_tags(body) : body
	bare := strings.builder_make()
	in_space := false
	for i in 0..<len(source) {
		ch := source[i]
		if ch == '\n' || ch == '\r' || ch == '\t' || ch == ' ' {
			if !in_space do strings.write_byte(&bare, ' ')
			in_space = true
		} else {
			// strip common Markdown control characters for the feed excerpt
			if ch == '#' || ch == '*' || ch == '`' || ch == '>' do continue
			strings.write_byte(&bare, ch)
			in_space = false
		}
	}
	text := strings.trim_space(strings.to_string(bare))
	if len(text) > max_len do return strings.concatenate([]string{truncate_utf8(text, max_len), "…"}, context.allocator)
	return text
}

html_escape_text :: proc(s: string) -> string {
	b := strings.builder_make()
	html_escape_write(&b, s)
	return strings.to_string(b)
}

// Convert FTS5 highlight/snippet markers (0x01/0x02) into escaped HTML with <mark>.
highlight_to_html :: proc(raw: string) -> string {
	b := strings.builder_make()
	in_mark := false
	for i in 0..<len(raw) {
		ch := raw[i]
		if ch == 1 {
			if !in_mark {
				strings.write_string(&b, "<mark>")
				in_mark = true
			}
			continue
		}
		if ch == 2 {
			if in_mark {
				strings.write_string(&b, "</mark>")
				in_mark = false
			}
			continue
		}
		switch ch {
		case '&': strings.write_string(&b, "&amp;")
		case '<': strings.write_string(&b, "&lt;")
		case '>': strings.write_string(&b, "&gt;")
		case '"': strings.write_string(&b, "&quot;")
		case '\'': strings.write_string(&b, "&#39;")
		case: strings.write_byte(&b, ch)
		}
	}
	if in_mark do strings.write_string(&b, "</mark>")
	return strings.to_string(b)
}

json_escape :: proc(s: string) -> string {
	b := strings.builder_make()
	for i in 0..<len(s) {
		switch s[i] {
		case '"': strings.write_string(&b, "\\\"")
		case '\\': strings.write_string(&b, "\\\\")
		case '\n': strings.write_string(&b, "\\n")
		case '\r': strings.write_string(&b, "\\r")
		case '\t': strings.write_string(&b, "\\t")
		case: strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}



// ---------------------------------------------------------------------------
// Rich-text (WYSIWYG) helpers: safe HTML + Markdown support
// ---------------------------------------------------------------------------

body_has_content :: proc(body: string) -> bool {
	plain := strings.trim_space(body)
	if looks_like_html(plain) do plain = strings.trim_space(strip_html_tags(plain))
	return len(plain) > 0
}

looks_like_html :: proc(body: string) -> bool {
	t := strings.trim_space(body)
	if len(t) < 3 || t[0] != '<' do return false
	// Markdown autolinks/HTML comments are rare; treat anything starting with a
	// tag-like construct as rich text.
	return strings.contains(t, ">")
}

html_escape_attr :: proc(b: ^strings.Builder, s: string) {
	for i in 0..<len(s) {
		switch s[i] {
		case '&': strings.write_string(b, "&amp;")
		case '<': strings.write_string(b, "&lt;")
		case '>': strings.write_string(b, "&gt;")
		case '"': strings.write_string(b, "&quot;")
		case '\'': strings.write_string(b, "&#39;")
		case: strings.write_byte(b, s[i])
		}
	}
}

write_text_safe :: proc(b: ^strings.Builder, s: string) {
	for i := 0; i < len(s); {
		ch := s[i]
		if ch == '<' {
			strings.write_string(b, "&lt;")
			i += 1
		} else if ch == '>' {
			strings.write_string(b, "&gt;")
			i += 1
		} else if ch == '&' {
			// Preserve existing entities such as &amp; / &#39;, escape bare &.
			j := i + 1
			is_entity := false
			if j < len(s) && s[j] == '#' do j += 1
			start := j
			for j < len(s) && j - start < 10 && ((s[j] >= 'a' && s[j] <= 'z') || (s[j] >= 'A' && s[j] <= 'Z') || (s[j] >= '0' && s[j] <= '9')) do j += 1
			if j > start && j < len(s) && s[j] == ';' do is_entity = true
			if is_entity {
				strings.write_string(b, s[i:j + 1])
				i = j + 1
			} else {
				strings.write_string(b, "&amp;")
				i += 1
			}
		} else {
			strings.write_byte(b, ch)
			i += 1
		}
	}
}
