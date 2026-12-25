#+build !js
package app

import "core:crypto"
import "core:fmt"
import "core:strings"
import "core:time"

rss_date :: proc(ts: i64) -> string {
	if ts <= 0 do return ""
	t := time.Time{_nsec = ts * 1_000_000_000}
	dt, ok := time.time_to_datetime(t)
	if !ok do return ""
	return fmt.aprintf("%04d-%02d-%02dT%02d:%02d:%02dZ", int(dt.year), int(dt.month), int(dt.day), int(dt.hour), int(dt.minute), int(dt.second))
}

site_url :: proc(path: string) -> string {
	base := strings.trim_right(base_url(), "/")
	if len(base) == 0 do return path
	return strings.concatenate([]string{base, path}, context.allocator)
}

build_rss_feed :: proc() -> string {
	b := strings.builder_make()
	strings.write_string(&b, `<?xml version="1.0" encoding="UTF-8"?>`)
	strings.write_string(&b, "\n<rss version=\"2.0\"><channel>")
	strings.write_string(&b, "<title>")
	strings.write_string(&b, xml_escape(site_name()))
	strings.write_string(&b, "</title><link>")
	strings.write_string(&b, xml_escape(site_url("/")))
	strings.write_string(&b, "</link><description>")
	rss_desc := site_name()
	if len(site_tagline()) > 0 do rss_desc = site_tagline()
	else if len(site_description()) > 0 do rss_desc = site_description()
	strings.write_string(&b, xml_escape(rss_desc))
	strings.write_string(&b, "</description>")
	stories := list_published(30)
	for s in stories {
		title := len(s.title) > 0 ? s.title : "Untitled"
		link := site_url(strings.concatenate([]string{"/story/", fmt.tprintf("%d", s.id)}, context.allocator))
		strings.write_string(&b, "<item><title>")
		strings.write_string(&b, xml_escape(title))
		strings.write_string(&b, "</title><link>")
		strings.write_string(&b, xml_escape(link))
		strings.write_string(&b, "</link><guid>")
		strings.write_string(&b, xml_escape(link))
		strings.write_string(&b, "</guid><description>")
		desc := len(s.subtitle) > 0 ? s.subtitle : excerpt(s.body, 240)
		strings.write_string(&b, xml_escape(desc))
		strings.write_string(&b, "</description><pubDate>")
		strings.write_string(&b, xml_escape(rss_date(s.published_at)))
		strings.write_string(&b, "</pubDate></item>")
	}
	strings.write_string(&b, "</channel></rss>\n")
	return strings.to_string(b)
}

build_sitemap :: proc() -> string {
	b := strings.builder_make()
	strings.write_string(&b, `<?xml version="1.0" encoding="UTF-8"?>`)
	strings.write_string(&b, "\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">")
	add_url :: proc(b: ^strings.Builder, loc: string, lastmod: string) {
		strings.write_string(b, "<url><loc>")
		strings.write_string(b, xml_escape(loc))
		strings.write_string(b, "</loc>")
		if len(lastmod) > 0 {
			strings.write_string(b, "<lastmod>")
			strings.write_string(b, xml_escape(lastmod))
			strings.write_string(b, "</lastmod>")
		}
		strings.write_string(b, "</url>")
	}
	add_url(&b, site_url("/"), "")
	stories := list_published(200)
	for s in stories {
		add_url(&b, site_url(strings.concatenate([]string{"/story/", fmt.tprintf("%d", s.id)}, context.allocator)), format_date(s.updated_at))
		u := strings.concatenate([]string{"/u/", s.author_username}, context.allocator)
		_ = u
	}
	for t in list_public_tags() {
		add_url(&b, site_url(strings.concatenate([]string{"/tag/", url_encode(t.slug)}, context.allocator)), "")
	}
	strings.write_string(&b, "</urlset>\n")
	return strings.to_string(b)
}

ensure_preview_token :: proc(story_id, actor_id: i64) -> (token: string, err: string) {
	st, ok := get_story(story_id)
	if !ok do return "", "Story not found."
	if !can_edit_story(actor_id, story_id) do return "", "You can only edit your own stories."
	if len(st.preview_token) > 0 do return st.preview_token, ""
	rnd: [16]u8
	crypto.rand_bytes(rnd[:])
	token = hex_encode(rnd[:])
	up := db_prepare("UPDATE stories SET preview_token = ?1 WHERE id = ?2")
	if up == nil do return "", "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, token)
	_ = sqlite3_bind_int64(up, 2, story_id)
	if sqlite3_step(up) != SQLITE_DONE do return "", "Could not create preview link."
	return token, ""
}

find_story_by_preview_token :: proc(token: string) -> (story: Story, ok: bool) {
	tok := strings.trim_space(token)
	if len(tok) == 0 do return {}, false
	sql := strings.concatenate([]string{STORY_SELECT, "WHERE s.preview_token = ?1 AND s.deleted_at = 0"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, tok)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	s := story_from_row(stmt)
	attach_story_tags(&s)
	return s, true
}
