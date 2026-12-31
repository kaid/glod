package app

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"
Theme_Option :: struct {
	slug:        string,
	label:       string,
	description: string,
	selected:    bool,
}

Extension_Script :: struct {
	id:  string,
	src: string,
}

Workspace_Nav_Item :: struct {
	id:    string,
	label: string,
	href:  string,
	class: string,
	ui_id: string,
	icon:  string,
}

Anti_Bot_Settings :: struct {
	enabled:        bool,
	block_patterns: string,
	allow_patterns: string,
	rate_enabled:   bool,
	rate_requests:  int,
	rate_window:    int,
	trust_proxy:    bool,
	noindex:        bool,
	robots_txt:     string,
	env_forced:     bool,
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


collaboration_href :: proc(q: string, page: int, role := "") -> string {
	b := strings.builder_make()
	strings.write_string(&b, "/workspace/settings/collaboration")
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
	if len(q) > 0 do add(&b, &sep, "q", q)
	if len(role) > 0 do add(&b, &sep, "role", role)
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
	status:   string,
	author:   string,
	tag:      string,
	q:        string,
	sort:     string,
	page:     int,
	per_page: int,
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

admin_stories_href :: proc(status, author, tag, q, sort: string, page := 1) -> string {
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
	if page > 1 do add(&b, &sep, "page", fmt.tprintf("%d", page))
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
	disabled:       bool,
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


admin_bulk_done_href :: proc(return_href: string, count: int) -> string {
	base := strings.trim_space(return_href)
	if len(base) == 0 do base = "/workspace/settings/collaboration"
	return admin_append_query(base, fmt.tprintf("bulk=done&count=%d", count))
}
