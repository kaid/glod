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

Theme_Option :: struct {
	slug:        string,
	label:       string,
	description: string,
	selected:    bool,
}

Runtime_Summary :: struct {
	site_name:       string,
	base_url:        string,
	db:              string,
	uploads:         string,
	session_file:    string,
	storage_backend: string,
	max_upload:      string,
	email_delivery:  string,
}

Story_View :: struct {
	id:   i64,
	name: string,
	href: string,
}

Audit_Filter :: struct {
	actor:   string,
	action:  string,
	target:  string,
	q:       string,
	period:  string,
	from_ts: i64,
	to_ts:   i64,
	page:    int,
	per_page: int,
}

audit_href :: proc(actor, action, target, q, period, from_value, to_value: string, page: int) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "/workspace/audit")
	sep := false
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
	if len(actor) > 0 do add(&b, &sep, "actor", actor)
	if len(action) > 0 do add(&b, &sep, "action", action)
	if len(target) > 0 do add(&b, &sep, "target", target)
	if len(q) > 0 do add(&b, &sep, "q", q)
	if len(period) > 0 && period != "all" do add(&b, &sep, "period", period)
	if len(from_value) > 0 do add(&b, &sep, "from", from_value)
	if len(to_value) > 0 do add(&b, &sep, "to", to_value)
	if page > 1 do add(&b, &sep, "page", fmt.tprintf("%d", page))
	return strings.to_string(b)
}

Report_Admin_Filter :: struct {
	filter:   string,
	q:        string,
	reporter: string,
	author:   string,
	page:     int,
	per_page: int,
}

admin_reports_href :: proc(filter, q, reporter, author: string, page: int) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "/workspace/reports")
	sep := false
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
	if len(filter) > 0 && filter != "open" do add(&b, &sep, "filter", filter)
	if len(q) > 0 do add(&b, &sep, "q", q)
	if len(reporter) > 0 do add(&b, &sep, "reporter", reporter)
	if len(author) > 0 do add(&b, &sep, "author", author)
	if page > 1 do add(&b, &sep, "page", fmt.tprintf("%d", page))
	return strings.to_string(b)
}

Notification_Filter :: struct {
	filter:   string,
	q:        string,
	page:     int,
	per_page: int,
}

notifications_href :: proc(filter, q: string, page: int) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "/workspace/notifications")
	sep := false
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
	if len(filter) > 0 && filter != "all" do add(&b, &sep, "filter", filter)
	if len(q) > 0 do add(&b, &sep, "q", q)
	if page > 1 do add(&b, &sep, "page", fmt.tprintf("%d", page))
	return strings.to_string(b)
}

notifications_bulk_redirect :: proc(return_href: string, count: int) -> string {
	base := strings.trim_space(return_href)
	if base != "/workspace/notifications" && !strings.has_prefix(base, "/workspace/notifications?") do base = "/workspace/notifications"
	return admin_append_query(base, fmt.tprintf("bulk=done&count=%d", count))
}

notifications_updated_redirect :: proc(return_href: string) -> string {
	base := strings.trim_space(return_href)
	if base != "/workspace/notifications" && !strings.has_prefix(base, "/workspace/notifications?") do base = "/workspace/notifications"
	return admin_append_query(base, "updated=1")
}

Comment_Admin_Filter :: struct {
	status:   string,
	q:        string,
	author:   string,
	page:     int,
	per_page: int,
}

admin_reports_bulk_redirect :: proc(return_href: string, count: int) -> string {
	base := strings.trim_space(return_href)
	if base != "/workspace/reports" && !strings.has_prefix(base, "/workspace/reports?") do base = "/workspace/reports"
	return admin_append_query(base, fmt.tprintf("bulk=done&count=%d", count))
}

admin_reports_updated_redirect :: proc(return_href: string) -> string {
	base := strings.trim_space(return_href)
	if base != "/workspace/reports" && !strings.has_prefix(base, "/workspace/reports?") do base = "/workspace/reports"
	return admin_append_query(base, "updated=1")
}

admin_tags_href :: proc(q: string) -> string {
	if len(q) == 0 do return "/workspace/tags"
	return fmt.tprintf("/workspace/tags?q=%s", url_encode(q))
}

admin_tags_updated_redirect :: proc(return_href: string) -> string {
	base := strings.trim_space(return_href)
	if base != "/workspace/tags" && !strings.has_prefix(base, "/workspace/tags?") do base = "/workspace/tags"
	return admin_append_query(base, "updated=1")
}

admin_comments_bulk_redirect :: proc(return_href: string, count: int) -> string {
	base := strings.trim_space(return_href)
	if base != "/workspace/comments" && !strings.has_prefix(base, "/workspace/comments?") do base = "/workspace/comments"
	return admin_append_query(base, fmt.tprintf("bulk=done&count=%d", count))
}

admin_stories_bulk_redirect :: proc(return_href: string, count: int) -> string {
	base := strings.trim_space(return_href)
	if base != "/workspace/stories" && !strings.has_prefix(base, "/workspace/stories?") do base = "/workspace/stories"
	return admin_append_query(base, fmt.tprintf("bulk=done&count=%d", count))
}

admin_comments_href :: proc(status, q, author: string, page: int) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "/workspace/comments")
	sep := false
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
	if len(status) > 0 do add(&b, &sep, "status", status)
	if len(q) > 0 do add(&b, &sep, "q", q)
	if len(author) > 0 do add(&b, &sep, "author", author)
	if page > 1 do add(&b, &sep, "page", fmt.tprintf("%d", page))
	return strings.to_string(b)
}

Admin_Story_Filter :: struct {
	status: string,
	author: string,
	tag:    string,
	q:      string,
	sort:   string,
}

admin_append_query :: proc(href, query: string) -> string {
	h := strings.trim_space(href)
	is_workspace_href := h == "/workspace" || strings.has_prefix(h, "/workspace/") || strings.has_prefix(h, "/workspace?")
	is_notif_href := h == "/workspace/notifications" || strings.has_prefix(h, "/workspace/notifications?")
	if !is_workspace_href && !is_notif_href do h = "/workspace/stories"
	sep := byte('?')
	for i in 0..<len(h) {
		if h[i] == '?' {
			sep = '&'
			break
		}
	}
	return strings.concatenate([]string{h, string([]byte{sep}), query}, context.allocator)
}

admin_bulk_redirect :: proc(count: int) -> string {
	return fmt.tprintf("/workspace/stories?bulk=done&count=%d", count)
}

admin_stories_href :: proc(status, author, tag, q, sort: string) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "/workspace/stories")
	sep := false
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
	if len(status) > 0 do add(&b, &sep, "status", status)
	if len(author) > 0 do add(&b, &sep, "author", author)
	if len(tag) > 0 do add(&b, &sep, "tag", tag)
	if len(q) > 0 do add(&b, &sep, "q", q)
	if len(sort) > 0 && sort != "updated" do add(&b, &sep, "sort", sort)
	return strings.to_string(b)
}

User :: struct {
	id:             i64,
	username:       string,
	display_name:   string,
	bio:            string,
	avatar:         string,
	role:           string,
	created_at:     i64,
	email:          string,
	email_verified: bool,
}

Story :: struct {
	id:               i64,
	author_id:        i64,
	author_username:  string,
	author_name:      string,
	title:            string,
	subtitle:         string,
	body:             string,
	content_json:     string,
	status:           string,
	created_at:       i64,
	updated_at:       i64,
	published_at:     i64,
	pinned_at:        i64,
	cover_image:      string,
	tags:             []Tag_Ref,
	preview_token:    string,
	assigned_editor_id: i64,
	scheduled_at:     i64,
	pre_schedule_status: string,
	title_html:       string,
	excerpt_html:     string,
}

PAGE_TITLE_MAX   :: 200
PAGE_EXCERPT_MAX :: 400
PAGE_BODY_MAX    :: 256 * 1024
PAGE_SLUG_MAX    :: 80

Page :: struct {
	id:           i64,
	author_id:    i64,
	slug:         string,
	title:        string,
	excerpt:      string,
	body:         string,
	status:       string,
	created_at:   i64,
	updated_at:   i64,
	published_at: i64,
	author_name:  string,
}

normalize_page_slug :: proc(raw: string) -> string {
	src := strings.trim_space(strings.to_lower(raw, context.temp_allocator))
	b := strings.builder_make()
	prev_dash := false
	for i in 0 ..< len(src) {
		if strings.builder_len(b) >= PAGE_SLUG_MAX do break
		c := src[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
		if ok {
			strings.write_byte(&b, c)
			prev_dash = false
		} else if c == '-' || c == '_' || c == ' ' || c == '\t' || c == '/' {
			if strings.builder_len(b) > 0 && !prev_dash {
				strings.write_byte(&b, '-')
				prev_dash = true
			}
		}
	}
	for strings.builder_len(b) > 0 {
		s := strings.to_string(b)
		if s[len(s) - 1] != '-' do break
		strings.pop_rune(&b)
	}
	return strings.to_string(b)
}

page_public_href :: proc(slug: string) -> string {
	default_url := strings.concatenate([]string{"/p/", slug}, context.allocator)
	return permalink_url_for("page", 0, slug, default_url)
}

page_edit_href :: proc(id: i64, saved := false) -> string {
	if saved do return fmt.tprintf("/workspace/pages?id=%d&saved=1", id)
	return fmt.tprintf("/workspace/pages?id=%d", id)
}

page_head_title :: proc(title: string) -> string {
	if len(title) == 0 do return "New page — Pages — Muninn"
	return fmt.tprintf("%s — Pages — Muninn", title)
}

Story_Collaborator :: struct {
	user_id:      i64,
	username:     string,
	display_name: string,
}

Tag_Ref :: struct {
	name: string,
	slug: string,
}

is_staff_role :: proc(role: string) -> bool {
	return role == "admin" || role == "editor"
}

is_admin_role :: proc(role: string) -> bool {
	return role == "admin"
}

initial_of :: proc(name: string) -> string {
	t := strings.trim_space(name)
	if len(t) == 0 do return "?"
	// First UTF-8 rune (1-4 bytes).
	n := 1
	if t[0] >= 0xF0 do n = 4
	else if t[0] >= 0xE0 do n = 3
	else if t[0] >= 0xC0 do n = 2
	if n > len(t) do n = len(t)
	return t[:n]
}

Story_Revision :: struct {
	id:          i64,
	story_id:    i64,
	editor_id:   i64,
	editor_name: string,
	title:       string,
	subtitle:    string,
	body:        string,
	cover_image: string,
	tags:        string,
	note:        string,
	created_at:  i64,
}

Media_Use :: struct {
	kind:  string,
	label: string,
	href:  string,
}

Media_File :: struct {
	name:        string,
	url:         string,
	size:        i64,
	size_text:   string,
	date_text:   string,
	used:        bool,
	variants:    int,
	modified_at: i64,
	alt:         string,
	caption:     string,
	uses:        []Media_Use,
}

Upload_Variant :: struct {
	label: string,
	url:   string,
}

Upload_Result :: struct {
	url:      string,
	width:    int,
	height:   int,
	variants: []Upload_Variant,
}

format_bytes :: proc(n: i64) -> string {
	b := n
	if b < 1024 do return fmt.aprintf("%d B", b)
	kb := f64(b) / 1024.0
	if kb < 1024.0 do return fmt.aprintf("%.1f KB", kb)
	mb := kb / 1024.0
	return fmt.aprintf("%.1f MB", mb)
}

Comment_Report :: struct {
	id:                i64,
	comment_id:        i64,
	reporter_id:       i64,
	reporter_name:     string,
	reason:            string,
	status:            string,
	created_at:        i64,
	comment_body:      string,
	comment_author:    string,
	comment_username:  string,
	comment_hidden:    bool,
	story_id:          i64,
	story_title:       string,
	reporter_username: string,
}

Story_Note :: struct {
	id:              i64,
	story_id:        i64,
	author_id:       i64,
	author_name:     string,
	author_username: string,
	parent_id:       i64,
	body:            string,
	resolved:        bool,
	created_at:      i64,
}

Diff_Line :: struct {
	prefix:       string,
	prefix_class: string,
	row_class:    string,
	text:         string,
}

Notification_Prefs :: struct {
	comments:  bool,
	replies:   bool,
	mentions:  bool,
	editorial: bool,
}

Notification :: struct {
	id:             i64,
	user_id:        i64,
	actor_id:       i64,
	actor_username: string,
	actor_name:     string,
	kind:           string,
	story_id:       i64,
	comment_id:     i64,
	story_title:    string,
	body:           string,
	read:           bool,
	created_at:     i64,
}

Audit_Entry :: struct {
	id:            i64,
	actor_id:      i64,
	actor_name:    string,
	action:        string,
	target_type:   string,
	target_id:     i64,
	detail:        string,
	created_at:    i64,
}

audit_action_label :: proc(action: string) -> string {
	switch action {
	case "register": return "registered"
	case "login": return "signed in"
	case "password_change": return "changed password"
	case "password_upgrade": return "upgraded password"
	case "password_reset": return "reset password"
	case "role_change": return "changed role"
	case "comment_hide": return "hid comment"
	case "comment_unhide": return "unhid comment"
	case "story_edit": return "edited story"
	case "story_publish": return "published story"
	case "story_schedule": return "scheduled story"
	case "story_unschedule": return "unscheduled story"
	case "story_unpublish": return "unpublished story"
	case "story_trash": return "trashed story"
	case "story_restore": return "restored story"
	case "story_purge": return "deleted story"
	case "story_submit_review": return "submitted for review"
	case "story_approve": return "approved story"
	case "story_request_changes": return "requested changes"
	case "revision_restore": return "restored revision"
	case "media_delete": return "deleted media"
	case "media_replace": return "replaced media"
	case "media_meta": return "updated media details"
	case "note_add": return "added a note"
	case "note_reply": return "replied to a note"
	case "note_resolve": return "resolved a note"
	case "note_reopen": return "reopened a note"
	case "collaborator_add": return "added a co-author"
	case "collaborator_remove": return "removed a co-author"
	case "story_assign": return "assigned an editor"
	case "story_unassign": return "unassigned an editor"
	case "comment_report": return "reported a comment"
	case "report_dismiss": return "dismissed a report"
	case "report_hide": return "hid a reported comment"
	case "settings_update": return "updated site settings"
	case "tag_rename": return "renamed tag"
	case "tag_merge": return "merged tags"
	case "tag_delete": return "deleted tag"
	case "tag_describe": return "updated tag description"
	case "invite_create": return "created an invite"
	case "invite_resend": return "resent an invite"
	case "invite_revoke": return "revoked an invite"
	case "invite_use": return "used an invite"
	case "password_reset_request": return "requested a password reset"
	case "email_change": return "changed email"
	case "email_verify": return "verified email"
	case "email_verification_request": return "requested email verification"
	case "notification_prefs": return "updated notification preferences"
	}
	return action
}

Tag_Info :: struct {
	name:        string,
	slug:        string,
	description: string,
	count:       int,
}

Invite_Info :: struct {
	id:           i64,
	code:         string,
	email:        string,
	note:         string,
	status:       string,
	created_text: string,
	expires_text: string,
	send_status:  string,
	send_error:   string,
	link:         string,
	active:       bool,
}

Admin_Tag :: struct {
	id:          i64,
	name:        string,
	slug:        string,
	description: string,
	count:       int,
}

Comment :: struct {
	id:              i64,
	story_id:        i64,
	parent_id:       i64,
	hidden:          bool,
	author_id:       i64,
	author_username: string,
	author_name:     string,
	body:            string,
	created_at:      i64,
	story_title:     string,
}

tags_input_value :: proc(tags: []Tag_Ref) -> string {
	b := strings.builder_make()
	for t, i in tags {
		if i > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, t.name)
	}
	return strings.to_string(b)
}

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
	if len(text) > max_len do return strings.concatenate([]string{text[:max_len], "…"}, context.allocator)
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
