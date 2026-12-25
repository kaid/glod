package app

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"

SESSION_COOKIE :: "muninn_session"

session_cookie_secure :: proc() -> bool {
	return strings.has_prefix(base_url(), "https://")
}
SESSION_MAX_AGE :: 604800
CLAP_MAX :: 50

i64_string :: proc(v: i64) -> string {
	return fmt.aprintf("%d", v)
}

normalize_registration_mode :: proc(raw: string) -> string {
	switch strings.to_lower(strings.trim_space(raw), context.allocator) {
	case "invite", "invite_only": return "invite"
	case "closed", "disabled", "off": return "closed"
	}
	return "open"
}

same_text :: proc(a, b: string) -> bool {
	return strings.equal_fold(a, b)
}

trim :: proc(s: string) -> string {
	t := strings.trim_space(s)
	// Strip zero-width sentinel chars that can survive empty SSR text nodes.
	for len(t) >= 3 && t[0] == 0xE2 && t[1] == 0x80 && t[2] == 0x8B do t = t[3:]
	for len(t) >= 3 && t[len(t) - 3] == 0xE2 && t[len(t) - 2] == 0x80 && t[len(t) - 1] == 0x8B do t = t[:len(t) - 3]
	return strings.trim_space(t)
}

input_text :: proc(s: string) -> string {
	return s
}

write_path :: proc(id: i64) -> string {
	return fmt.aprintf("/workspace/write?id=%d", id)
}

story_path :: proc(id: i64) -> string {
	default_url := fmt.aprintf("/story/%d", id)
	return permalink_url_for("story", id, "", default_url)
}

preview_path :: proc(id: i64, token: string) -> string {
	return fmt.aprintf("/story/%d?preview=%s", id, token)
}

notes_path :: proc(id: i64) -> string {
	return fmt.aprintf("/workspace/story/%d/notes", id)
}

team_path :: proc(id: i64) -> string {
	return fmt.aprintf("/workspace/story/%d/team", id)
}

My_Story_Filter :: struct {
	filter:   string,
	q:        string,
	tag:      string,
	sort:     string,
	page:     int,
	per_page: int,
}

me_stories_href :: proc(filter, q, tag, sort: string, page: int) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "/workspace/stories?scope=mine")
	sep := true
	add :: proc(b: ^strings.Builder, sep: ^bool, key, value: string) {
		if sep^ {
			strings.write_byte(b, '&')
		} else {
			strings.write_byte(b, '?')
		}
		strings.write_string(b, key)
		strings.write_byte(b, '=')
		strings.write_string(b, url_encode(value))
		sep^ = true
	}
	if len(filter) > 0 do add(&b, &sep, "filter", filter)
	if len(q) > 0 do add(&b, &sep, "q", q)
	if len(tag) > 0 do add(&b, &sep, "tag", tag)
	if len(sort) > 0 && sort != "updated" do add(&b, &sep, "sort", sort)
	if page > 1 do add(&b, &sep, "page", fmt.tprintf("%d", page))
	return strings.to_string(b)
}

me_bulk_redirect :: proc(return_href: string, count: int) -> string {
	base := strings.trim_space(return_href)
	if !strings.has_prefix(base, "/workspace/stories") do base = "/workspace/stories?scope=mine"
	return admin_append_query(base, fmt.tprintf("bulk=done&count=%d", count))
}

me_filter_href :: proc(filter: string) -> string {
	if len(filter) == 0 do return "/workspace/stories?scope=mine"
	return me_stories_href(filter, "", "", "", 1)
}

admin_bulk_done_redirect :: proc(return_href: string, count: int) -> string {
	return admin_append_query(return_href, fmt.tprintf("bulk=done&count=%d", count))
}

stories_append_query :: proc(return_href, query: string) -> string {
	base := strings.trim_space(return_href)
	if base != "/workspace/stories" && !strings.has_prefix(base, "/workspace/stories?") do base = "/workspace/stories"
	return admin_append_query(base, query)
}

stories_return_redirect :: proc(return_href, fallback, query: string) -> string {
	base := strings.trim_space(return_href)
	if base != "/workspace/stories" && !strings.has_prefix(base, "/workspace/stories?") do base = fallback
	return admin_append_query(base, query)
}

stories_bulk_redirect :: proc(return_href, fallback: string, count: int) -> string {
	return stories_return_redirect(return_href, fallback, fmt.tprintf("bulk=done&count=%d", count))
}

url_encode :: proc(s: string) -> string {
	b := strings.builder_make()
	hex := "0123456789ABCDEF"
	for i in 0..<len(s) {
		ch := s[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_' || ch == '.' || ch == '~'
		if ok {
			strings.write_byte(&b, ch)
		} else {
			strings.write_byte(&b, '%')
			strings.write_byte(&b, hex[ch >> 4])
			strings.write_byte(&b, hex[ch & 15])
		}
	}
	return strings.to_string(b)
}

// Build a feed URL preserving search, tag, page, author and sort parameters.
feed_href :: proc(query := "", tag := "", page := 1, author := "", sort := "") -> string {
	b := strings.builder_make()
	strings.write_byte(&b, '/')
	sep := false
	add_query :: proc(b: ^strings.Builder, sep: ^bool, key, value: string) {
		if sep^ do strings.write_byte(b, '&')
		else do strings.write_byte(b, '?')
		strings.write_string(b, key)
		strings.write_string(b, url_encode(value))
		sep^ = true
	}
	if len(query) > 0 do add_query(&b, &sep, "q=", query)
	if len(tag) > 0 do add_query(&b, &sep, "tag=", tag)
	if len(author) > 0 do add_query(&b, &sep, "author=", author)
	if len(sort) > 0 do add_query(&b, &sep, "sort=", sort)
	if page > 1 do add_query(&b, &sep, "page=", fmt.tprintf("%d", page))
	return strings.to_string(b)
}

feed_tags_href :: proc(query, tags_csv, tag_mode, author, sort: string, page := 1) -> string {
	b := strings.builder_make()
	strings.write_byte(&b, '/')
	sep := false
	add_query :: proc(b: ^strings.Builder, sep: ^bool, key, value: string) {
		if sep^ do strings.write_byte(b, '&')
		else do strings.write_byte(b, '?')
		strings.write_string(b, key)
		strings.write_string(b, url_encode(value))
		sep^ = true
	}
	if len(query) > 0 do add_query(&b, &sep, "q=", query)
	if len(tags_csv) > 0 {
		add_query(&b, &sep, "tags=", tags_csv)
		if tag_mode == "and" do add_query(&b, &sep, "tag_mode=", "and")
	}
	if len(author) > 0 do add_query(&b, &sep, "author=", author)
	if len(sort) > 0 do add_query(&b, &sep, "sort=", sort)
	if page > 1 do add_query(&b, &sep, "page=", fmt.tprintf("%d", page))
	return strings.to_string(b)
}

tag_href :: proc(slug: string, page := 1, sort := "") -> string {
	b := strings.builder_make()
	strings.write_string(&b, "/tag/")
	strings.write_string(&b, url_encode(slug))
	sep := false
	add := proc(b: ^strings.Builder, sep: ^bool, key, value: string) {
		strings.write_byte(b, sep^ ? '&' : '?')
		strings.write_string(b, key)
		strings.write_string(b, url_encode(value))
		sep^ = true
	}
	if len(sort) > 0 do add(&b, &sep, "sort=", sort)
	if page > 1 do add(&b, &sep, "page=", fmt.tprintf("%d", page))
	return strings.to_string(b)
}

xml_escape :: proc(s: string) -> string {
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

