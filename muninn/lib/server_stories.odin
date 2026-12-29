#+build !js
package app

import "core:c"
import "core:fmt"
import "core:strings"
import telemetry "huginn:telemetry"

STORY_SELECT :: `SELECT s.id, s.author_id, s.title, s.body, s.status, s.created_at, s.updated_at, s.published_at, s.cover_image, s.subtitle, u.username, u.display_name, s.preview_token, s.assigned_editor_id, s.scheduled_at, s.pre_schedule_status, s.pinned_at, s.content_json FROM stories s JOIN users u ON u.id = s.author_id `
STORY_SELECT_NO_INDEX :: `SELECT s.id, s.author_id, s.title, s.body, s.status, s.created_at, s.updated_at, s.published_at, s.cover_image, s.subtitle, u.username, u.display_name, s.preview_token, s.assigned_editor_id, s.scheduled_at, s.pre_schedule_status, s.pinned_at, s.content_json FROM stories s INDEXED BY idx_stories_pinned JOIN users u ON u.id = s.author_id `

story_from_row :: proc(stmt: ^SQLite3_Stmt) -> Story {
	return Story{
		id = sqlite3_column_int64(stmt, 0),
		author_id = sqlite3_column_int64(stmt, 1),
		title = stmt_col_text(stmt, 2),
		body = stmt_col_text(stmt, 3),
		status = stmt_col_text(stmt, 4),
		created_at = sqlite3_column_int64(stmt, 5),
		updated_at = sqlite3_column_int64(stmt, 6),
		published_at = sqlite3_column_int64(stmt, 7),
		cover_image = stmt_col_text(stmt, 8),
		subtitle = stmt_col_text(stmt, 9),
		author_username = stmt_col_text(stmt, 10),
		author_name = stmt_col_text(stmt, 11),
		preview_token = stmt_col_text(stmt, 12),
		assigned_editor_id = sqlite3_column_int64(stmt, 13),
		scheduled_at = sqlite3_column_int64(stmt, 14),
		pre_schedule_status = stmt_col_text(stmt, 15),
		pinned_at = sqlite3_column_int64(stmt, 16),
		content_json = stmt_col_text(stmt, 17),
	}
}

load_story_tags :: proc(story_id: i64) -> []Tag_Ref {
	out := make([dynamic]Tag_Ref, 0, 4)
	stmt := db_prepare(`SELECT t.name, t.slug FROM story_tags st JOIN tags t ON t.id = st.tag_id WHERE st.story_id = ?1 ORDER BY st.rowid`)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Tag_Ref{name = stmt_col_text(stmt, 0), slug = stmt_col_text(stmt, 1)})
	}
	return out[:]
}

attach_story_tags :: proc(story: ^Story) {
	story.tags = load_story_tags(story.id)
}

can_manage_story :: proc(actor_id, owner_id: i64) -> bool {
	if actor_id <= 0 do return false
	if actor_id == owner_id do return true
	u, ok := find_user_by_id(actor_id)
	return ok && is_staff_role(u.role)
}

is_story_collaborator :: proc(actor_id, story_id: i64) -> bool {
	if actor_id <= 0 || story_id <= 0 do return false
	stmt := db_prepare("SELECT COUNT(*) FROM story_collaborators WHERE story_id = ?1 AND user_id = ?2")
	if stmt == nil do return false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	_ = sqlite3_bind_int64(stmt, 2, actor_id)
	if sqlite3_step(stmt) == SQLITE_ROW do return sqlite3_column_int64(stmt, 0) > 0
	return false
}

can_edit_loaded_story :: proc(actor_id: i64, st: Story) -> bool {
	if actor_id <= 0 do return false
	if actor_id == st.author_id do return true
	if is_story_collaborator(actor_id, st.id) do return true
	u, uok := find_user_by_id(actor_id)
	return uok && is_staff_role(u.role)
}

can_edit_story :: proc(actor_id, story_id: i64) -> bool {
	if actor_id <= 0 || story_id <= 0 do return false
	st, ok := get_story(story_id)
	if !ok do return false
	return can_edit_loaded_story(actor_id, st)
}

list_story_collaborators :: proc(story_id: i64) -> []Story_Collaborator {
	out := make([dynamic]Story_Collaborator, 0, 4)
	stmt := db_prepare("SELECT c.user_id, u.username, u.display_name FROM story_collaborators c JOIN users u ON u.id = c.user_id WHERE c.story_id = ?1 ORDER BY c.created_at ASC, c.user_id ASC")
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Story_Collaborator{
			user_id = sqlite3_column_int64(stmt, 0),
			username = stmt_col_text(stmt, 1),
			display_name = stmt_col_text(stmt, 2),
		})
	}
	return out[:]
}

add_story_collaborator :: proc(story_id, actor_id: i64, username: string) -> string {
	st, ok := get_story(story_id)
	if !ok do return "Story not found."
	if actor_id != st.author_id && !can_manage_story(actor_id, st.author_id) do return "Only the author or editors can manage co-authors."
	uname := strings.trim_space(username)
	if len(uname) == 0 do return "Enter a username."
	if strings.has_prefix(uname, "@") do uname = uname[1:]
	target, tok := find_user_by_username(uname)
	if !tok do return "User not found."
	if target.id == st.author_id do return "The author is already the owner."
	if is_story_collaborator(target.id, story_id) do return "Already a co-author."
	stmt := db_prepare("INSERT OR IGNORE INTO story_collaborators (story_id, user_id, role, created_at) VALUES (?1, ?2, 'coauthor', ?3)")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	_ = sqlite3_bind_int64(stmt, 2, target.id)
	_ = sqlite3_bind_int64(stmt, 3, now_unix())
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not add co-author."
	record_audit(actor_id, "collaborator_add", "story", story_id, target.username)
	return ""
}

remove_story_collaborator :: proc(story_id, actor_id, user_id: i64) -> string {
	st, ok := get_story(story_id)
	if !ok do return "Story not found."
	if actor_id != st.author_id && !can_manage_story(actor_id, st.author_id) do return "Only the author or editors can manage co-authors."
	stmt := db_prepare("DELETE FROM story_collaborators WHERE story_id = ?1 AND user_id = ?2")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	_ = sqlite3_bind_int64(stmt, 2, user_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not remove co-author."
	record_audit(actor_id, "collaborator_remove", "story", story_id, i64_string(user_id))
	return ""
}

assign_story_editor :: proc(story_id, actor_id, editor_id: i64) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Only editors can assign stories."
	st, ok := get_story(story_id)
	if !ok do return "Story not found."
	if editor_id > 0 {
		target, tok := find_user_by_id(editor_id)
		if !tok do return "Editor not found."
		if !is_staff_role(target.role) do return "Editors must be staff."
	}
	up := db_prepare("UPDATE stories SET assigned_editor_id = ?1, updated_at = ?2 WHERE id = ?3")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, editor_id)
	_ = sqlite3_bind_int64(up, 2, now_unix())
	_ = sqlite3_bind_int64(up, 3, story_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not assign editor."
	if editor_id > 0 {
		record_audit(actor_id, "story_assign", "story", story_id, i64_string(editor_id))
		if editor_id != actor_id do create_notification(editor_id, actor_id, "editorial", story_id, 0, "Assigned as editor")
	} else {
		record_audit(actor_id, "story_unassign", "story", story_id)
	}
	return ""
}

assigned_editor_name :: proc(story_id: i64) -> string {
	uid := i64(0)
	if st, ok := get_story(story_id); ok do uid = st.assigned_editor_id
	if uid <= 0 do return ""
	if u, ok := find_user_by_id(uid); ok do return u.display_name
	return ""
}

get_story :: proc(id: i64) -> (story: Story, ok: bool) {
	span := telemetry.begin_child_named("db.get_story")
	defer telemetry.span_end(span)
	if id <= 0 do return {}, false
	telemetry_annotate_id("story", id)
	stmt := db_prepare(strings.concatenate([]string{STORY_SELECT, "WHERE s.id = ?1"}, context.allocator))
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, id)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	s := story_from_row(stmt)
	attach_story_tags(&s)
	return s, true
}

list_pinned_stories :: proc(limit := 5) -> []Story {
	span := telemetry.begin_child_named("db.pinned_stories")
	defer telemetry.span_end(span)
	lim := limit
	if lim <= 0 do lim = 5
	out := make([dynamic]Story, 0, lim)
	sql := strings.concatenate([]string{STORY_SELECT_NO_INDEX, "WHERE s.status = 'published' AND s.deleted_at = 0 AND s.pinned_at > 0 ORDER BY s.pinned_at DESC, s.id DESC LIMIT ?1"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, i64(lim))
	for sqlite3_step(stmt) == SQLITE_ROW {
		st := story_from_row(stmt)
		attach_story_tags(&st)
		append(&out, st)
	}
	return out[:]
}

set_story_pinned :: proc(story_id, actor_id: i64, pinned: bool) -> string {
	if actor_id <= 0 do return "Not signed in."
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Forbidden."
	if story_id <= 0 do return "Story not found."
	stmt := db_prepare("SELECT status, deleted_at FROM stories WHERE id = ?1")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	if sqlite3_step(stmt) != SQLITE_ROW do return "Story not found."
	status := stmt_col_text(stmt, 0)
	deleted := sqlite3_column_int64(stmt, 1) != 0
	if deleted do return "Story not found."
	if status != "published" do return "Only published stories can be pinned."
	target := i64(0)
	if pinned do target = now_unix()
	up := db_prepare("UPDATE stories SET pinned_at = ?1 WHERE id = ?2 AND deleted_at = 0")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, target)
	_ = sqlite3_bind_int64(up, 2, story_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not update pin."
	record_audit(actor_id, pinned ? "story_pin" : "story_unpin", "story", story_id, pinned ? "pinned to home" : "unpinned from home")
	return ""
}

PAGE_SELECT :: `SELECT p.id, p.author_id, p.slug, p.title, p.excerpt, p.body, p.status, p.created_at, p.updated_at, p.published_at, COALESCE(u.display_name, '') FROM pages p LEFT JOIN users u ON u.id = p.author_id `

page_from_row :: proc(stmt: ^SQLite3_Stmt) -> Page {
	return Page{
		id = sqlite3_column_int64(stmt, 0),
		author_id = sqlite3_column_int64(stmt, 1),
		slug = stmt_col_text(stmt, 2),
		title = stmt_col_text(stmt, 3),
		excerpt = stmt_col_text(stmt, 4),
		body = stmt_col_text(stmt, 5),
		status = stmt_col_text(stmt, 6),
		created_at = sqlite3_column_int64(stmt, 7),
		updated_at = sqlite3_column_int64(stmt, 8),
		published_at = sqlite3_column_int64(stmt, 9),
		author_name = stmt_col_text(stmt, 10),
	}
}

list_pages :: proc() -> []Page {
	out := make([dynamic]Page, 0, 16)
	sql := strings.concatenate([]string{PAGE_SELECT, "ORDER BY p.updated_at DESC, p.id DESC"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW do append(&out, page_from_row(stmt))
	return out[:]
}

get_page_by_id :: proc(id: i64) -> (Page, bool) {
	if id <= 0 do return {}, false
	sql := strings.concatenate([]string{PAGE_SELECT, "WHERE p.id = ?1"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, id)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	return page_from_row(stmt), true
}

get_page_by_slug :: proc(slug: string, published_only := false) -> (Page, bool) {
	span := telemetry.begin_child_named("db.get_page")
	defer telemetry.span_end(span)
	clean := normalize_page_slug(slug)
	if len(clean) == 0 do return {}, false
	where_sql := published_only ? "WHERE p.slug = ?1 AND p.status = 'published'" : "WHERE p.slug = ?1"
	sql := strings.concatenate([]string{PAGE_SELECT, where_sql}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, clean)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	return page_from_row(stmt), true
}

page_slug_taken :: proc(slug: string, exclude_id: i64) -> bool {
	stmt := db_prepare("SELECT COUNT(*) FROM pages WHERE slug = ?1 AND id != ?2")
	if stmt == nil do return true
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, slug)
	_ = sqlite3_bind_int64(stmt, 2, exclude_id)
	if sqlite3_step(stmt) == SQLITE_ROW do return sqlite3_column_int64(stmt, 0) > 0
	return true
}

save_page :: proc(actor_id, page_id: i64, slug_raw, title_raw, excerpt_raw, body_raw: string, publish: bool) -> (i64, string) {
	if actor_id <= 0 do return 0, "Not signed in."
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return 0, "Forbidden."
	slug := normalize_page_slug(slug_raw)
	if len(slug) == 0 do return 0, "Slug is required (lowercase letters, numbers, hyphens)."
	title := strings.trim_space(title_raw)
	if len(title) > PAGE_TITLE_MAX do return 0, fmt.tprintf("Title is too long (max %d characters).", PAGE_TITLE_MAX)
	excerpt := strings.trim_space(excerpt_raw)
	if len(excerpt) > PAGE_EXCERPT_MAX do return 0, fmt.tprintf("Excerpt is too long (max %d characters).", PAGE_EXCERPT_MAX)
	if len(body_raw) > PAGE_BODY_MAX do return 0, "Page body is too long (max 256 KB)."
	body := story_html(body_raw)
	if len(body) > PAGE_BODY_MAX do return 0, "Page body is too long (max 256 KB)."
	if publish {
		if len(title) == 0 do return 0, "Add a title before publishing."
		if !body_has_content(body) do return 0, "Write something before publishing."
	}
	if page_slug_taken(slug, page_id) do return 0, fmt.tprintf("Slug /p/%s is already used by another page.", slug)
	now := now_unix()
	status := publish ? "published" : "draft"
	if page_id > 0 {
		existing, ok := get_page_by_id(page_id)
		if !ok do return 0, "Page not found."
		published_at := i64(0)
		if publish do published_at = existing.published_at > 0 ? existing.published_at : now
		up := db_prepare("UPDATE pages SET slug = ?1, title = ?2, excerpt = ?3, body = ?4, status = ?5, updated_at = ?6, published_at = ?7 WHERE id = ?8")
		if up == nil do return 0, "Database error."
		defer _ = sqlite3_finalize(up)
		stmt_bind_text(up, 1, slug)
		stmt_bind_text(up, 2, title)
		stmt_bind_text(up, 3, excerpt)
		stmt_bind_text(up, 4, body)
		stmt_bind_text(up, 5, status)
		_ = sqlite3_bind_int64(up, 6, now)
		_ = sqlite3_bind_int64(up, 7, published_at)
		_ = sqlite3_bind_int64(up, 8, page_id)
		if sqlite3_step(up) != SQLITE_DONE do return 0, "Could not save page."
		record_audit(actor_id, publish ? "page_publish" : "page_save", "page", page_id, slug)
		return page_id, ""
	}
	ins := db_prepare("INSERT INTO pages (author_id, slug, title, excerpt, body, status, created_at, updated_at, published_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?7, ?8)")
	if ins == nil do return 0, "Database error."
	defer _ = sqlite3_finalize(ins)
	_ = sqlite3_bind_int64(ins, 1, actor_id)
	stmt_bind_text(ins, 2, slug)
	stmt_bind_text(ins, 3, title)
	stmt_bind_text(ins, 4, excerpt)
	stmt_bind_text(ins, 5, body)
	stmt_bind_text(ins, 6, status)
	_ = sqlite3_bind_int64(ins, 7, now)
	_ = sqlite3_bind_int64(ins, 8, publish ? now : 0)
	if sqlite3_step(ins) != SQLITE_DONE do return 0, "Could not save page."
	new_id := sqlite3_last_insert_rowid(g_db)
	record_audit(actor_id, publish ? "page_publish" : "page_save", "page", new_id, slug)
	return new_id, ""
}

delete_page :: proc(actor_id, page_id: i64) -> string {
	if actor_id <= 0 do return "Not signed in."
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Forbidden."
	page, ok := get_page_by_id(page_id)
	if !ok do return "Page not found."
	stmt := db_prepare("DELETE FROM pages WHERE id = ?1")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, page_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not delete page."
	record_audit(actor_id, "page_delete", "page", page_id, page.slug)
	return ""
}

/* ---- SQLite FTS5 full-text search ---- */
