#+build !js
package app

import "core:c"
import "core:strings"
import telemetry "huginn:telemetry"

create_draft :: proc(author_id: i64, title, body: string, content_json_raw := "") -> (i64, string) {
	if author_id <= 0 do return 0, "Not signed in."
	content_json, body_text, cerr := story_content_canonical(body, content_json_raw)
	if len(cerr) > 0 do return 0, cerr
	if ferr := story_fields_error(title, "", body_text, ""); len(ferr) > 0 do return 0, ferr
	now := now_unix()
	stmt := db_prepare("INSERT INTO stories (author_id, title, body, content_json, status, created_at, updated_at, published_at) VALUES (?1, ?2, ?3, ?4, 'draft', ?5, ?5, 0)")
	if stmt == nil do return 0, "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, author_id)
	stmt_bind_text(stmt, 2, strings.trim_space(title))
	stmt_bind_text(stmt, 3, body_text)
	stmt_bind_text(stmt, 4, content_json)
	_ = sqlite3_bind_int64(stmt, 5, now)
	if sqlite3_step(stmt) != SQLITE_DONE do return 0, "Could not save draft."
	new_id := sqlite3_last_insert_rowid(g_db)
	sync_story_fts(new_id)
	return new_id, ""
}

update_story_content :: proc(id, author_id: i64, title, body: string, content_json_raw := "") -> string {
	if author_id <= 0 do return "Not signed in."
	existing, ok := get_story(id)
	if !ok do return "Story not found."
	if !can_edit_loaded_story(author_id, existing) do return "You can only edit your own stories."
	content_json, body_text, cerr := story_content_canonical(body, content_json_raw, existing.content_json)
	if len(cerr) > 0 do return cerr
	if ferr := story_fields_error(title, "", body_text, ""); len(ferr) > 0 do return ferr
	trimmed_title := strings.trim_space(title)
	content_changed := existing.title != trimmed_title || existing.body != body_text || existing.content_json != content_json
	if content_changed do record_revision_story(existing, author_id, "autosave")
	stmt := db_prepare("UPDATE stories SET title = ?1, body = ?2, content_json = ?3, updated_at = ?4 WHERE id = ?5")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, trimmed_title)
	stmt_bind_text(stmt, 2, body_text)
	stmt_bind_text(stmt, 3, content_json)
	_ = sqlite3_bind_int64(stmt, 4, now_unix())
	_ = sqlite3_bind_int64(stmt, 5, id)
	_ = sqlite3_bind_int64(stmt, 6, author_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not save story."
	sync_story_fts(id)
	if content_changed do record_audit(author_id, "story_edit", "story", id, trimmed_title)
	return ""
}

autosave_story :: proc(user_id, story_id: i64, title_raw, subtitle_raw, tags_raw, body_raw, cover_raw: string, content_json_raw := "") -> (id: i64, err: string) {
	if user_id <= 0 do return 0, "Not signed in."
	title := strings.trim_space(title_raw)
	subtitle := strings.trim_space(subtitle_raw)
	existing: Story
	has_existing := false
	existing_content := ""
	if story_id > 0 {
		ex, ok := get_story(story_id)
		if !ok do return 0, "Story not found."
		if !can_edit_loaded_story(user_id, ex) do return 0, "You can only edit your own stories."
		existing = ex
		has_existing = true
		existing_content = ex.content_json
	}
	content_json, body, cerr := story_content_canonical(editor_html(body_raw), content_json_raw, existing_content)
	if len(cerr) > 0 do return 0, cerr
	cover := strings.trim_space(cover_raw)
	if ferr := story_fields_error(title, subtitle, body, cover); len(ferr) > 0 do return 0, ferr
	cover_valid := len(cover) == 0 || strings.has_prefix(cover, "/uploads/") || strings.has_prefix(cover, "http://") || strings.has_prefix(cover, "https://")
	refs := normalize_tag_refs(tags_raw)
	if has_existing {
		effective_cover := cover_valid ? cover : existing.cover_image
		content_changed := existing.title != title || existing.body != body || existing.content_json != content_json
		subtitle_changed := existing.subtitle != subtitle
		cover_changed := effective_cover != existing.cover_image
		tags_changed := !tag_refs_equal(existing.tags, refs)
		if !content_changed && !subtitle_changed && !cover_changed && !tags_changed do return story_id, ""
		if content_changed do record_revision_story(existing, user_id, "autosave")
		if content_changed || subtitle_changed || cover_changed {
			stmt := db_prepare("UPDATE stories SET title = ?1, body = ?2, content_json = ?3, subtitle = ?4, cover_image = ?5, updated_at = ?6 WHERE id = ?7")
			if stmt == nil do return 0, "Database error."
			stmt_bind_text(stmt, 1, title)
			stmt_bind_text(stmt, 2, body)
			stmt_bind_text(stmt, 3, content_json)
			stmt_bind_text(stmt, 4, subtitle)
			stmt_bind_text(stmt, 5, effective_cover)
			_ = sqlite3_bind_int64(stmt, 6, now_unix())
			_ = sqlite3_bind_int64(stmt, 7, story_id)
			step := sqlite3_step(stmt)
			_ = sqlite3_finalize(stmt)
			if step != SQLITE_DONE do return 0, "Could not save story."
		}
		if tags_changed {
			if terr := write_story_tags(story_id, refs); len(terr) > 0 do return 0, terr
		}
		if content_changed || subtitle_changed do sync_story_fts(story_id)
		record_audit(user_id, "story_edit", "story", story_id, title)
		return story_id, ""
	}
	now := now_unix()
	new_cover := cover_valid ? cover : ""
	stmt := db_prepare("INSERT INTO stories (author_id, title, body, content_json, subtitle, cover_image, status, created_at, updated_at, published_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, 'draft', ?7, ?7, 0)")
	if stmt == nil do return 0, "Database error."
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	stmt_bind_text(stmt, 2, title)
	stmt_bind_text(stmt, 3, body)
	stmt_bind_text(stmt, 4, content_json)
	stmt_bind_text(stmt, 5, subtitle)
	stmt_bind_text(stmt, 6, new_cover)
	_ = sqlite3_bind_int64(stmt, 7, now)
	step := sqlite3_step(stmt)
	_ = sqlite3_finalize(stmt)
	if step != SQLITE_DONE do return 0, "Could not save draft."
	new_id := sqlite3_last_insert_rowid(g_db)
	if len(refs) > 0 {
		if terr := write_story_tags(new_id, refs); len(terr) > 0 do return 0, terr
	}
	sync_story_fts(new_id)
	return new_id, ""
}

publish_story :: proc(id, author_id: i64, title, body: string, content_json_raw := "") -> (i64, string) {
	span := telemetry.begin_child_named("story.publish")
	defer telemetry.span_end(span)
	if author_id <= 0 do return 0, "Not signed in."
	telemetry_annotate_id("story", id)
	existing_pub: Story
	existing_content := ""
	if id > 0 {
		ex, ok := get_story(id)
		if !ok do return 0, "Story not found."
		existing_pub = ex
		existing_content = ex.content_json
	}
	content_json, body_text, cerr := story_content_canonical(body, content_json_raw, existing_content)
	if len(cerr) > 0 do return 0, cerr
	if ferr := story_fields_error(title, "", body_text, ""); len(ferr) > 0 do return 0, ferr
	now := now_unix()
	if id <= 0 {
		if len(strings.trim_space(title)) == 0 do return 0, "Add a title before publishing."
		if !body_has_content(body_text) do return 0, "Write something before publishing."
		stmt := db_prepare("INSERT INTO stories (author_id, title, body, content_json, status, created_at, updated_at, published_at) VALUES (?1, ?2, ?3, ?4, 'published', ?5, ?5, ?5)")
		if stmt == nil do return 0, "Database error."
		defer _ = sqlite3_finalize(stmt)
		_ = sqlite3_bind_int64(stmt, 1, author_id)
		stmt_bind_text(stmt, 2, strings.trim_space(title))
		stmt_bind_text(stmt, 3, body_text)
		stmt_bind_text(stmt, 4, content_json)
		_ = sqlite3_bind_int64(stmt, 5, now)
		if sqlite3_step(stmt) != SQLITE_DONE do return 0, "Could not publish story."
		new_id := sqlite3_last_insert_rowid(g_db)
		telemetry_annotate_id("story", new_id)
		sync_story_fts(new_id)
		return new_id, ""
	}
	if !can_edit_story(author_id, id) do return 0, "You can only publish your own stories."
	if len(strings.trim_space(title)) == 0 do return 0, "Add a title before publishing."
	if !body_has_content(body_text) do return 0, "Write something before publishing."
	published_at := existing_pub.published_at
	if published_at == 0 do published_at = now
	record_revision(id, author_id, "before publish")
	stmt := db_prepare("UPDATE stories SET title = ?1, body = ?2, content_json = ?3, status = 'published', updated_at = ?4, published_at = ?5, scheduled_at = 0, pre_schedule_status = 'draft' WHERE id = ?6")
	if stmt == nil do return 0, "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, strings.trim_space(title))
	stmt_bind_text(stmt, 2, body_text)
	stmt_bind_text(stmt, 3, content_json)
	_ = sqlite3_bind_int64(stmt, 4, now)
	_ = sqlite3_bind_int64(stmt, 5, published_at)
	_ = sqlite3_bind_int64(stmt, 6, id)
	_ = sqlite3_bind_int64(stmt, 7, author_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return 0, "Could not publish story."
	sync_story_fts(id)
	record_audit(author_id, "story_publish", "story", id, strings.trim_space(title))
	return id, ""
}

unpublish_story :: proc(id, author_id: i64) -> string {
	existing, ok := get_story(id)
	if !ok do return "Story not found."
	if !can_edit_story(author_id, id) do return "You can only edit your own stories."
	stmt := db_prepare("UPDATE stories SET status = 'draft', scheduled_at = 0, pre_schedule_status = 'draft', updated_at = ?1 WHERE id = ?2")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, now_unix())
	_ = sqlite3_bind_int64(stmt, 2, id)
	_ = sqlite3_bind_int64(stmt, 3, author_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not update story."
	sync_story_fts(id)
	record_audit(author_id, "story_unpublish", "story", id)
	return ""
}



update_story_cover :: proc(id, author_id: i64, cover: string) -> string {
	if author_id <= 0 do return "Not signed in."
	existing, ok := get_story(id)
	if !ok do return "Story not found."
	if !can_edit_loaded_story(author_id, existing) do return "You can only edit your own stories."
	c := strings.trim_space(cover)
	if len(c) > STORY_COVER_MAX do return "Cover image URL is too long (max 600 characters)."
	if len(c) > 0 {
		if !(strings.has_prefix(c, "/uploads/") || strings.has_prefix(c, "http://") || strings.has_prefix(c, "https://")) {
			return "Invalid cover image URL."
		}
	}
	if existing.cover_image == c do return ""
	stmt := db_prepare("UPDATE stories SET cover_image = ?1, updated_at = ?2 WHERE id = ?3")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, c)
	_ = sqlite3_bind_int64(stmt, 2, now_unix())
	_ = sqlite3_bind_int64(stmt, 3, id)
	_ = sqlite3_bind_int64(stmt, 4, author_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not update cover image."
	return ""
}

// ---------------------------------------------------------------------------
// Image uploads (raw binary POST /api/uploads, served from /uploads/<name>)
// ---------------------------------------------------------------------------
