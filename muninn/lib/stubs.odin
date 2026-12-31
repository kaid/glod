#+build js
package app

// Client-side stubs: Wasm component script packages compile load() and other
// server-only procs even though hydration never calls them. Server-only DB and
// password code lives in server.odin behind #+build !js.

find_user_by_id :: proc(id: i64) -> (u: User, ok: bool) { _ = id; return {}, false }
find_user_by_username :: proc(username: string) -> (u: User, ok: bool) { _ = username; return {}, false }
find_user_by_email :: proc(email: string) -> (u: User, ok: bool) { _ = email; return {}, false }
email_in_use :: proc(email: string, exclude_user_id: i64 = 0) -> bool { _ = email; _ = exclude_user_id; return false }
valid_username :: proc(name: string) -> bool { _ = name; return false }
valid_email :: proc(email: string) -> bool { _ = email; return false }
create_user :: proc(username, display_name, password: string) -> (id: i64, err: string) { _ = username; _ = display_name; _ = password; return 0, "unavailable in wasm" }
authenticate :: proc(username, password: string) -> (u: User, ok: bool) { _ = username; _ = password; return {}, false }
story_from_row :: proc(stmt: ^rawptr) -> Story { _ = stmt; return {} }
get_story :: proc(id: i64) -> (story: Story, ok: bool) { _ = id; return {}, false }
list_published :: proc(limit := 30) -> []Story { _ = limit; return nil }
list_published_by_author :: proc(author_id: i64) -> []Story { _ = author_id; return nil }
list_stories_by_author :: proc(author_id: i64) -> []Story { _ = author_id; return nil }
list_stories_filtered :: proc(author_id: i64, filter := "all") -> []Story { _ = author_id; _ = filter; return nil }
list_my_stories_query :: proc(author_id: i64, filter: My_Story_Filter) -> ([]Story, int) { _ = author_id; _ = filter; return nil, 0 }
admin_story_counts :: proc() -> (all, drafts, review, scheduled, published, trash: int) { return 0, 0, 0, 0, 0, 0 }
story_counts :: proc(author_id: i64) -> (all, drafts, review, scheduled, published, trash: int) { _ = author_id; return 0, 0, 0, 0, 0, 0 }
list_pinned_stories :: proc(limit := 5) -> []Story { _ = limit; return nil }
set_story_pinned :: proc(story_id, actor_id: i64, pinned: bool) -> string { _ = story_id; _ = actor_id; _ = pinned; return "unavailable in wasm" }
page_from_row :: proc(stmt: ^rawptr) -> Page { _ = stmt; return {} }
list_pages :: proc() -> []Page { return nil }
get_page_by_id :: proc(id: i64) -> (Page, bool) { _ = id; return {}, false }
get_page_by_slug :: proc(slug: string, published_only := false) -> (Page, bool) { _ = slug; _ = published_only; return {}, false }
page_slug_taken :: proc(slug: string, exclude_id: i64) -> bool { _ = slug; _ = exclude_id; return false }
save_page :: proc(actor_id, page_id: i64, slug_raw, title_raw, excerpt_raw, body_raw: string, publish: bool) -> (i64, string) { _ = actor_id; _ = page_id; _ = slug_raw; _ = title_raw; _ = excerpt_raw; _ = body_raw; _ = publish; return 0, "unavailable in wasm" }
delete_page :: proc(actor_id, page_id: i64) -> string { _ = actor_id; _ = page_id; return "unavailable in wasm" }
trash_story :: proc(id, author_id: i64) -> string { _ = id; _ = author_id; return "unavailable in wasm" }
restore_story :: proc(id, author_id: i64) -> string { _ = id; _ = author_id; return "unavailable in wasm" }
purge_story :: proc(id, author_id: i64) -> string { _ = id; _ = author_id; return "unavailable in wasm" }
update_user_profile :: proc(id: i64, display_name, bio, avatar: string) -> string { _ = id; _ = display_name; _ = bio; _ = avatar; return "unavailable in wasm" }
create_draft :: proc(author_id: i64, title, body: string) -> (i64, string) { _ = author_id; _ = title; _ = body; return 0, "unavailable in wasm" }
update_story_content :: proc(id, author_id: i64, title, body: string) -> string { _ = id; _ = author_id; _ = title; _ = body; return "unavailable in wasm" }
publish_story :: proc(id, author_id: i64, title, body: string) -> (i64, string) { _ = id; _ = author_id; _ = title; _ = body; return 0, "unavailable in wasm" }
unpublish_story :: proc(id, author_id: i64) -> string { _ = id; _ = author_id; return "unavailable in wasm" }
feed_query :: proc(page := 1, page_size := 8, tag_slug := "", query := "", author := "", sort := "", tags: []string = nil, tag_mode := "", required_tags: []string = nil) -> (stories: []Story, total: int, effective_page: int) { _ = page; _ = page_size; _ = tag_slug; _ = query; _ = author; _ = sort; _ = tags; _ = tag_mode; _ = required_tags; return nil, 0, 1 }
list_tags_with_counts :: proc() -> []Tag_Info { return nil }
set_story_tags :: proc(id, author_id: i64, raw: string) -> string { _ = id; _ = author_id; _ = raw; return "unavailable in wasm" }
update_story_subtitle :: proc(id, author_id: i64, subtitle: string) -> string { _ = id; _ = author_id; _ = subtitle; return "unavailable in wasm" }
comment_count :: proc(story_id: i64) -> int { _ = story_id; return 0 }
list_comments :: proc(story_id: i64) -> []Comment { _ = story_id; return nil }
comment_belongs_to :: proc(comment_id, story_id: i64) -> bool { _ = comment_id; _ = story_id; return false }
create_comment :: proc(story_id, author_id, parent_id: i64, body: string) -> (i64, string) { _ = story_id; _ = author_id; _ = parent_id; _ = body; return 0, "unavailable in wasm" }
clap_total :: proc(story_id: i64) -> int { _ = story_id; return 0 }
clap_mine :: proc(story_id, user_id: i64) -> int { _ = story_id; _ = user_id; return 0 }
add_clap :: proc(story_id, user_id: i64, count: int) -> (total, mine: int, err: string) { _ = story_id; _ = user_id; _ = count; return 0, 0, "unavailable in wasm" }
story_meta :: proc(id: i64) -> (author_id: i64, status: string, deleted: bool, ok: bool) { _ = id; return 0, "", false, false }
can_manage_story :: proc(actor_id, owner_id: i64) -> bool { return actor_id > 0 && actor_id == owner_id }
can_edit_story :: proc(actor_id, story_id: i64) -> bool { _ = story_id; return actor_id > 0 }
is_story_collaborator :: proc(actor_id, story_id: i64) -> bool { _ = actor_id; _ = story_id; return false }
list_story_collaborators :: proc(story_id: i64) -> []Story_Collaborator { _ = story_id; return nil }
add_story_collaborator :: proc(story_id, actor_id: i64, username: string) -> string { _ = story_id; _ = actor_id; _ = username; return "unavailable in wasm" }
remove_story_collaborator :: proc(story_id, actor_id, user_id: i64) -> string { _ = story_id; _ = actor_id; _ = user_id; return "unavailable in wasm" }
assign_story_editor :: proc(story_id, actor_id, editor_id: i64) -> string { _ = story_id; _ = actor_id; _ = editor_id; return "unavailable in wasm" }
assigned_editor_name :: proc(story_id: i64) -> string { _ = story_id; return "" }
hide_comment :: proc(comment_id, actor_id: i64) -> string { _ = comment_id; _ = actor_id; return "unavailable in wasm" }
list_users :: proc() -> []User { return nil }
list_users_page :: proc(page := 1, per_page := 50, query := "", role_filter := "") -> (out: []User, total: int, effective_page: int) { _ = page; _ = per_page; _ = query; _ = role_filter; return nil, 0, 1 }
set_user_disabled :: proc(actor_id, target_id: i64, disabled: bool) -> string { _ = actor_id; _ = target_id; _ = disabled; return "unavailable in wasm" }
set_user_role :: proc(actor_id, target_id: i64, role: string) -> string { _ = actor_id; _ = target_id; _ = role; return "unavailable in wasm" }
admin_stats :: proc() -> (users, stories, published, comments: int) { return 0, 0, 0, 0 }
list_all_stories :: proc() -> []Story { return nil }
list_all_stories_filtered :: proc(status: string) -> []Story { _ = status; return nil }
list_all_stories_query :: proc(filter: Admin_Story_Filter) -> []Story { _ = filter; return nil }
list_story_views :: proc(user_id: i64) -> []Story_View { _ = user_id; return nil }
save_story_view :: proc(user_id: i64, name, href: string) -> string { _ = user_id; _ = name; _ = href; return "unavailable in wasm" }
delete_story_view :: proc(user_id, view_id: i64) -> string { _ = user_id; _ = view_id; return "unavailable in wasm" }
update_site_settings :: proc(actor_id: i64, site_name, base_url, site_tagline, site_description: string, comments_enabled, claps_enabled, analytics_enabled: bool, prefetch_enabled: bool, registration_mode, public_theme: string, locale := "") -> string { _ = actor_id; _ = site_name; _ = base_url; _ = site_tagline; _ = site_description; _ = comments_enabled; _ = claps_enabled; _ = analytics_enabled; _ = prefetch_enabled; _ = registration_mode; _ = public_theme; _ = locale; return "unavailable in wasm" }
public_theme :: proc() -> string { return "neobrutalism" }
site_locale :: proc() -> string { return "en" }
normalize_locale :: proc(raw: string) -> string { _ = raw; return "en" }
tr :: proc(locale, key: string) -> string { _ = locale; return key }
anti_bot_settings :: proc() -> Anti_Bot_Settings { return Anti_Bot_Settings{block_patterns = "", rate_requests = 120, rate_window = 60, trust_proxy = true} }
update_anti_bot_settings :: proc(actor_id: i64, enabled: bool, block_patterns, allow_patterns: string, rate_enabled: bool, rate_requests_raw, rate_window_raw: string, trust_proxy, noindex: bool, robots_txt: string) -> string { _ = actor_id; _ = enabled; _ = block_patterns; _ = allow_patterns; _ = rate_enabled; _ = rate_requests_raw; _ = rate_window_raw; _ = trust_proxy; _ = noindex; _ = robots_txt; return "unavailable in wasm" }
runtime_summary :: proc() -> Runtime_Summary { return Runtime_Summary{site_name = "Muninn", storage_backend = "filesystem", max_upload = "5 MB", email_delivery = "Local outbox (SMTP not configured)"} }
list_themes :: proc() -> []Theme_Option {
	@(static) builtins := [?]Theme_Option{
		{slug = "neobrutalism", label = "Neobrutalism — bold grid, hard edges"},
		{slug = "swiss", label = "Swiss Grid · Bauhaus — grid with primary blocks"},
		{slug = "marathon", label = "Marathon Acid Brutalism — acid neo-brutalist"},
	}
	return builtins[:]
}
is_builtin_theme :: proc(slug: string) -> bool { return slug == "neobrutalism" || slug == "swiss" || slug == "marathon" }
theme_exists :: proc(slug: string) -> bool { return is_builtin_theme(slug) }
Theme_Admin_Row :: struct {
	slug:        string,
	name:        string,
	version:     string,
	description: string,
	active:      bool,
	builtin:     bool,
}
theme_admin_rows :: proc() -> []Theme_Admin_Row { return nil }
theme_admin_activate :: proc(slug: string) -> string { _ = slug; return "unavailable in wasm" }
change_password :: proc(user_id: i64, current, new_password: string) -> string { _ = user_id; _ = current; _ = new_password; return "unavailable in wasm" }
admin_reset_password :: proc(actor_id, target_id: i64, new_password: string) -> string { _ = actor_id; _ = target_id; _ = new_password; return "unavailable in wasm" }
login_rate_limited :: proc(username: string) -> bool { _ = username; return false }
clear_login_rate :: proc(username: string) { _ = username }
register_rate_limited :: proc(username: string) -> bool { _ = username; return false }
invite_rate_limited :: proc() -> bool { return false }
clear_invite_rate :: proc() {}
clear_register_rate :: proc(username: string) { _ = username }
forgot_rate_limited :: proc(email: string) -> bool { _ = email; return false }
verification_rate_limited :: proc(user_id: i64) -> bool { _ = user_id; return false }
request_password_reset :: proc(email: string, request_origin := "") -> (sent: bool, err: string) { _ = email; _ = request_origin; return false, "unavailable in wasm" }
peek_password_reset_token :: proc(token: string) -> (valid: bool, err: string) { _ = token; return false, "unavailable in wasm" }
reset_password_with_token :: proc(token, new_password: string) -> string { _ = token; _ = new_password; return "unavailable in wasm" }
send_email_verification :: proc(user_id: i64, email: string, request_origin := "") -> (link: string, err: string) { _ = user_id; _ = email; _ = request_origin; return "", "unavailable in wasm" }
update_user_email :: proc(user_id: i64, email: string, request_origin := "") -> string { _ = user_id; _ = email; _ = request_origin; return "unavailable in wasm" }
resend_verification_email :: proc(user_id: i64, request_origin := "") -> string { _ = user_id; _ = request_origin; return "unavailable in wasm" }
verify_email_token :: proc(token: string) -> (ok: bool, message, username: string) { _ = token; return false, "unavailable in wasm", "" }
attach_invited_email :: proc(user_id: i64, email: string) -> string { _ = user_id; _ = email; return "unavailable in wasm" }
list_story_revisions :: proc(story_id: i64) -> []Story_Revision { _ = story_id; return nil }
restore_revision :: proc(story_id, revision_id, actor_id: i64) -> string { _ = story_id; _ = revision_id; _ = actor_id; return "unavailable in wasm" }
submit_for_review :: proc(story_id, actor_id: i64) -> string { _ = story_id; _ = actor_id; return "unavailable in wasm" }
approve_story :: proc(story_id, actor_id: i64) -> string { _ = story_id; _ = actor_id; return "unavailable in wasm" }
request_changes :: proc(story_id, actor_id: i64) -> string { _ = story_id; _ = actor_id; return "unavailable in wasm" }
list_audit :: proc(limit := 120) -> []Audit_Entry { _ = limit; return nil }
list_audit_query :: proc(filter: Audit_Filter) -> ([]Audit_Entry, int) { _ = filter; return nil, 0 }
list_audit_action_values :: proc() -> []string { return nil }
list_audit_target_values :: proc() -> []string { return nil }
list_admin_tags :: proc(query := "") -> []Admin_Tag { _ = query; return nil }
rename_tag :: proc(tag_id, actor_id: i64, new_name: string) -> string { _ = tag_id; _ = actor_id; _ = new_name; return "unavailable in wasm" }
merge_tags :: proc(source_id, target_id, actor_id: i64) -> string { _ = source_id; _ = target_id; _ = actor_id; return "unavailable in wasm" }
delete_tag :: proc(tag_id, actor_id: i64) -> string { _ = tag_id; _ = actor_id; return "unavailable in wasm" }
record_audit :: proc(actor_id: i64, action, target_type: string, target_id: i64, detail := "") { _ = actor_id; _ = action; _ = target_type; _ = target_id; _ = detail }
site_name :: proc() -> string { return "Muninn" }
site_year :: proc() -> int { return 0 }
site_tagline :: proc() -> string { return "" }
site_description :: proc() -> string { return "" }
site_custom_logo_url :: proc() -> string { return "" }
site_custom_icon_url :: proc() -> string { return "" }
site_custom_icon_setting :: proc() -> string { return "" }
site_logo_url :: proc() -> string { return "/site-icon.svg" }
site_brand_mark_url :: proc() -> string { return "" }
site_favicon_href :: proc() -> string { return "/site-icon.svg" }
site_favicon_dark_href :: proc() -> string { return "" }
site_default_logo_href :: proc() -> string { return "/site-icon.svg" }
site_icon_fallback_href :: proc() -> string { return "/site-icon.svg" }
site_default_icon_svg :: proc() -> string { return "" }
update_site_branding :: proc(actor_id: i64, site_logo, site_icon: string) -> string { _ = actor_id; _ = site_logo; _ = site_icon; return "unavailable in wasm" }
comments_enabled :: proc() -> bool { return true }
claps_enabled :: proc() -> bool { return true }
analytics_enabled :: proc() -> bool { return true }
prefetch_enabled :: proc() -> bool { return true }
registration_mode :: proc() -> string { return "open" }
list_invites :: proc() -> []Invite_Info { return nil }
create_invite :: proc(actor_id: i64, email, note: string, request_origin := "") -> (Invite_Info, string) { _ = actor_id; _ = email; _ = note; _ = request_origin; return {}, "unavailable in wasm" }
resend_invite :: proc(actor_id, invite_id: i64, request_origin := "") -> (Invite_Info, string) { _ = actor_id; _ = invite_id; _ = request_origin; return {}, "unavailable in wasm" }
revoke_invite :: proc(actor_id, invite_id: i64) -> string { _ = actor_id; _ = invite_id; return "unavailable in wasm" }
find_invite :: proc(token: string) -> (i64, string) { _ = token; return 0, "unavailable in wasm" }
invite_email :: proc(token: string) -> (string, string) { _ = token; return "", "unavailable in wasm" }
mark_invite_used :: proc(invite_id, user_id: i64) -> string { _ = invite_id; _ = user_id; return "unavailable in wasm" }
email_settings :: proc() -> Email_Settings { return {} }
update_email_settings :: proc(actor_id: i64, host, port, user, password, from_addr, tls_mode: string) -> string { _ = actor_id; _ = host; _ = port; _ = user; _ = password; _ = from_addr; _ = tls_mode; return "unavailable in wasm" }
start_email_worker :: proc() {}
drain_email_outbox :: proc() {}
process_email_outbox :: proc(limit := 10) { _ = limit }
base_url :: proc() -> string { return "" }
delete_media :: proc(actor_id: i64, name: string) -> string { _ = actor_id; _ = name; return "unavailable in wasm" }
list_notifications :: proc(user_id: i64, limit := 100) -> []Notification { _ = user_id; _ = limit; return nil }
list_notifications_query :: proc(user_id: i64, filter: Notification_Filter) -> ([]Notification, int) { _ = user_id; _ = filter; return nil, 0 }
unread_notification_count :: proc(user_id: i64) -> int { _ = user_id; return 0 }
mark_notification_read :: proc(user_id, notification_id: i64) -> string { _ = user_id; _ = notification_id; return "unavailable in wasm" }
mark_all_notifications_read :: proc(user_id: i64) -> string { _ = user_id; return "unavailable in wasm" }
notification_prefs :: proc(user_id: i64) -> Notification_Prefs { _ = user_id; return Notification_Prefs{comments = true, replies = true, mentions = true, editorial = true} }
update_notification_prefs :: proc(user_id: i64, comments, replies, mentions, editorial: bool) -> string { _ = user_id; _ = comments; _ = replies; _ = mentions; _ = editorial; return "unavailable in wasm" }
unhide_comment :: proc(comment_id, actor_id: i64) -> string { _ = comment_id; _ = actor_id; return "unavailable in wasm" }
list_all_comments :: proc(limit := 200) -> []Comment { _ = limit; return nil }
list_all_comments_query :: proc(filter: Comment_Admin_Filter) -> ([]Comment, int) { _ = filter; return nil, 0 }
is_bookmarked :: proc(user_id, story_id: i64) -> bool { _ = user_id; _ = story_id; return false }
toggle_bookmark :: proc(user_id, story_id: i64) -> (saved: bool, err: string) { _ = user_id; _ = story_id; return false, "unavailable in wasm" }
list_bookmarks :: proc(user_id: i64) -> []Story { _ = user_id; return nil }
ensure_preview_token :: proc(story_id, actor_id: i64) -> (token: string, err: string) { _ = story_id; _ = actor_id; return "", "unavailable in wasm" }
find_story_by_preview_token :: proc(token: string) -> (story: Story, ok: bool) { _ = token; return {}, false }
report_comment :: proc(comment_id, reporter_id: i64, reason: string) -> string { _ = comment_id; _ = reporter_id; _ = reason; return "unavailable in wasm" }
list_comment_reports :: proc(filter := "open") -> []Comment_Report { _ = filter; return nil }
list_comment_reports_query :: proc(filter: Report_Admin_Filter) -> ([]Comment_Report, int) { _ = filter; return nil, 0 }
dismiss_comment_report :: proc(report_id, actor_id: i64) -> string { _ = report_id; _ = actor_id; return "unavailable in wasm" }
act_on_comment_report :: proc(report_id, actor_id: i64) -> string { _ = report_id; _ = actor_id; return "unavailable in wasm" }
get_story_revision :: proc(story_id, revision_id: i64) -> (rev: Story_Revision, ok: bool) { _ = story_id; _ = revision_id; return {}, false }
list_story_notes :: proc(story_id: i64) -> []Story_Note { _ = story_id; return nil }
add_story_note :: proc(story_id, author_id, parent_id: i64, body: string) -> (id: i64, err: string) { _ = story_id; _ = author_id; _ = parent_id; _ = body; return 0, "unavailable in wasm" }
set_story_note_resolved :: proc(note_id, actor_id: i64, resolved: bool) -> string { _ = note_id; _ = actor_id; _ = resolved; return "unavailable in wasm" }
schedule_story :: proc(story_id, actor_id, scheduled_at: i64) -> string { _ = story_id; _ = actor_id; _ = scheduled_at; return "unavailable in wasm" }
cancel_scheduled_story :: proc(story_id, actor_id: i64) -> string { _ = story_id; _ = actor_id; return "unavailable in wasm" }
publish_due_stories :: proc() {}
list_media :: proc() -> []Media_File { return nil }
list_media_query :: proc(query := "", sort := "newest", page := 1, page_size := 12) -> (out: []Media_File, total: int, cur_page: int, pages: int) { _ = query; _ = sort; _ = page; _ = page_size; return nil, 0, 1, 1 }
media_storage_stats :: proc() -> (images, variants: int, total_bytes, variant_bytes: i64) { return 0, 0, 0, 0 }
set_media_meta :: proc(actor_id: i64, name, alt, caption: string) -> string { _ = actor_id; _ = name; _ = alt; _ = caption; return "unavailable in wasm" }
replace_media :: proc(name: string, actor_id: i64, data: []u8) -> (result: Upload_Result, err: string) { _ = name; _ = actor_id; _ = data; return {}, "unavailable in wasm" }
get_media_meta :: proc(name: string) -> (alt, caption: string) { _ = name; return "", "" }
media_references :: proc(name: string) -> []Media_Use { _ = name; return nil }

asset_url :: proc(path: string) -> string { return path }

upload_rate_limited :: proc(user_id: i64) -> bool { _ = user_id; return false }

telemetry_enabled :: proc() -> bool { return false }

content_document_from_html :: proc(html: string) -> string { _ = html; return "" }
content_document_from_editor_html :: proc(body: string) -> string { _ = body; return "" }

permalink_url_for :: proc(target_type: string, target_id: i64, slug, default_url: string) -> string {
	_ = target_type
	_ = target_id
	_ = slug
	return default_url
}

content_document_is_locked :: proc(raw: string) -> bool { _ = raw; return false }
content_document_to_html :: proc(raw: string, story_id: i64) -> (string, bool) { _ = raw; _ = story_id; return "", false }
workspace_extension_nav :: proc(role, path: string) -> []Workspace_Nav_Item { _ = role; _ = path; return nil }
theme_asset_url :: proc(path: string) -> string { return path }

unlock_story_content :: proc(story_id, actor_id: i64) -> string { _ = story_id; _ = actor_id; return "unavailable in wasm" }
