package fragments_tag_suggestions

import "core:fmt"
import "core:slice"
import "core:strings"
import hg "huginn:core"
import app "muninn:lib"
import server "huginn:server"

Suggestion :: struct {
	name:  string,
	count: int,
	score: int,
}

fuzzy_score :: proc(query, name: string) -> int {
	if len(query) == 0 do return 1
	q := strings.to_lower(query, context.temp_allocator)
	n := strings.to_lower(name, context.temp_allocator)
	if q == n do return 1200
	if idx := strings.index(n, q); idx == 0 {
		return 1000 - len(name)
	} else if idx > 0 {
		return 800 - idx - len(name)
	}
	qi := 0
	last := -1
	first := -1
	gaps := 0
	for i in 0..<len(n) {
		if n[i] != q[qi] do continue
		if first < 0 do first = i
		if last >= 0 do gaps += i - last - 1
		last = i
		qi += 1
		if qi >= len(q) do break
	}
	if qi == len(q) do return 500 - gaps * 6 - len(name) - first * 2
	return -1
}

html_attr_escape :: proc(s: string) -> string {
	b := strings.builder_make()
	for i in 0..<len(s) {
		switch s[i] {
		case '&': strings.write_string(&b, "&amp;")
		case '<': strings.write_string(&b, "&lt;")
		case '>': strings.write_string(&b, "&gt;")
		case '"': strings.write_string(&b, "&quot;")
		case '\'': strings.write_string(&b, "&#39;")
		case: strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .GET {
		server.respond_text(res, 405, "method not allowed", "text/plain; charset=utf-8")
		return
	}
	if len(strings.trim_space(server.get_local(req, "uid"))) == 0 {
		server.respond_text(res, 401, "not signed in", "text/plain; charset=utf-8")
		return
	}
	query := strings.trim_space(app.theme_query_param(req.query, "q"))
	selected_raw := app.theme_query_param(req.query, "selected")
	selected := make(map[string]bool)
	for part in strings.split(selected_raw, ",", context.temp_allocator) {
		label := strings.trim_space(part)
		if len(label) > 0 do selected[strings.to_lower(label, context.temp_allocator)] = true
	}
	tags := app.list_public_tags()
	rows := make([dynamic]Suggestion, 0, 24)
	for t in tags {
		name := strings.trim_space(t.name)
		if len(name) == 0 do continue
		if selected[strings.to_lower(name, context.temp_allocator)] do continue
		score := fuzzy_score(query, name)
		if score < 0 do continue
		append(&rows, Suggestion{name = name, count = t.count, score = score})
	}
	slice.sort_by(rows[:], proc(a, b: Suggestion) -> bool {
		if a.score != b.score do return a.score > b.score
		if a.count != b.count do return a.count > b.count
		return a.name < b.name
	})
	limit := len(rows)
	if limit > 8 do limit = 8
	b := strings.builder_make()
	if limit == 0 {
		strings.write_string(&b, `<div class="andvari-tag-suggest-empty" data-tag-suggest-empty="1">`)
		strings.write_string(&b, app.html_escape_text(app.tr(app.site_locale(), "No matching tags")))
		strings.write_string(&b, `</div>`)
	} else {
		for row in rows[:limit] {
			strings.write_string(&b, `<button type="button" class="andvari-tag-suggest-item" data-tag-suggest-item="1" role="option" data-tag-suggestion="`)
			strings.write_string(&b, html_attr_escape(row.name))
			strings.write_string(&b, `" aria-selected="false"><span>`)
			strings.write_string(&b, app.html_escape_text(row.name))
			strings.write_string(&b, `</span><span class="andvari-tag-suggest-count">`)
			fmt.sbprintf(&b, "%d", row.count)
			strings.write_string(&b, `</span></button>`)
		}
	}
	server.set_header(res, "Vary", "X-Huginn-Fragment")
	server.respond_text(res, 200, strings.to_string(b), "text/html; charset=utf-8")
}
