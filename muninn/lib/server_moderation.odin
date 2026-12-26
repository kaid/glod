#+build !js
package app

import "core:c"
import "core:fmt"
import "core:strings"

report_comment :: proc(comment_id, reporter_id: i64, reason: string) -> string {
	if reporter_id <= 0 do return "Not signed in."
	if comment_id <= 0 do return "Comment not found."
	stmt := db_prepare("SELECT story_id, author_id, body, hidden FROM comments WHERE id = ?1")
	if stmt == nil do return "Database error."
	_ = sqlite3_bind_int64(stmt, 1, comment_id)
	if sqlite3_step(stmt) != SQLITE_ROW {
		_ = sqlite3_finalize(stmt)
		return "Comment not found."
	}
	author_id := sqlite3_column_int64(stmt, 1)
	hidden := sqlite3_column_int64(stmt, 3) != 0
	_ = sqlite3_finalize(stmt)
	if hidden do return "This response has already been hidden."
	if author_id == reporter_id do return "You cannot report your own response."
	dup := db_prepare("SELECT COUNT(*) FROM comment_reports WHERE comment_id = ?1 AND reporter_id = ?2 AND status = 'open'")
	if dup != nil {
		_ = sqlite3_bind_int64(dup, 1, comment_id)
		_ = sqlite3_bind_int64(dup, 2, reporter_id)
		if sqlite3_step(dup) == SQLITE_ROW && sqlite3_column_int64(dup, 0) > 0 {
			_ = sqlite3_finalize(dup)
			return "You already reported this response."
		}
		_ = sqlite3_finalize(dup)
	}
	r := strings.trim_space(reason)
	if len(r) > 500 do r = truncate_utf8(r, 500)
	ins := db_prepare("INSERT INTO comment_reports (comment_id, reporter_id, reason, status, created_at) VALUES (?1, ?2, ?3, 'open', ?4)")
	if ins == nil do return "Database error."
	defer _ = sqlite3_finalize(ins)
	_ = sqlite3_bind_int64(ins, 1, comment_id)
	_ = sqlite3_bind_int64(ins, 2, reporter_id)
	stmt_bind_text(ins, 3, r)
	_ = sqlite3_bind_int64(ins, 4, now_unix())
	if sqlite3_step(ins) != SQLITE_DONE do return "Could not submit report."
	record_audit(reporter_id, "comment_report", "comment", comment_id, r)
	return ""
}

list_comment_reports_query :: proc(filter: Report_Admin_Filter) -> ([]Comment_Report, int) {
	out := make([dynamic]Comment_Report, 0, 16)
	clauses := make([dynamic]string, 0, 6)
	args := make([dynamic]string, 0, 8)
	status := strings.trim_space(filter.filter)
	if status == "resolved" {
		append(&clauses, "r.status != 'open'")
	} else if status != "all" {
		append(&clauses, "r.status = 'open'")
	}
	q := strings.trim_space(filter.q)
	if len(q) > 0 {
		pat := fmt.tprintf("%%%s%%", q)
		append(&clauses, "(COALESCE(c.body, '') LIKE ? OR COALESCE(r.reason, '') LIKE ?)")
		append(&args, pat)
		append(&args, pat)
	}
	reporter := strings.trim_space(filter.reporter)
	if len(reporter) > 0 {
		append(&clauses, "u.username = ? COLLATE NOCASE")
		append(&args, reporter)
	}
	author := strings.trim_space(filter.author)
	if len(author) > 0 {
		append(&clauses, "ca.username = ? COLLATE NOCASE")
		append(&args, author)
	}
	where_sql := "1 = 1"
	if len(clauses) > 0 do where_sql = strings.join(clauses[:], " AND ", context.allocator)
	base := "FROM comment_reports r LEFT JOIN users u ON u.id = r.reporter_id LEFT JOIN comments c ON c.id = r.comment_id LEFT JOIN users ca ON ca.id = c.author_id LEFT JOIN stories s ON s.id = c.story_id"
	total := 0
	count_sql := fmt.tprintf("SELECT COUNT(*) %s WHERE %s", base, where_sql)
	cstmt := db_prepare(count_sql)
	if cstmt != nil {
		for a, i in args do stmt_bind_text(cstmt, i32(i + 1), a)
		if sqlite3_step(cstmt) == SQLITE_ROW do total = int(sqlite3_column_int64(cstmt, 0))
		_ = sqlite3_finalize(cstmt)
	}
	page := filter.page
	if page < 1 do page = 1
	per_page := filter.per_page
	if per_page <= 0 do per_page = 30
	if per_page > 100 do per_page = 100
	offset := (page - 1) * per_page
	sql := fmt.tprintf(`SELECT r.id, r.comment_id, r.reporter_id, COALESCE(u.display_name, 'Unknown'), r.reason, r.status, r.created_at, COALESCE(c.body, ''), COALESCE(c.hidden, 0), c.author_id, COALESCE(ca.display_name, 'Unknown'), COALESCE(ca.username, ''), c.story_id, COALESCE(s.title, 'Untitled'), COALESCE(u.username, '') %s WHERE %s ORDER BY r.created_at DESC, r.id DESC LIMIT %d OFFSET %d`, base, where_sql, per_page, offset)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:], total
	defer _ = sqlite3_finalize(stmt)
	for a, i in args do stmt_bind_text(stmt, i32(i + 1), a)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Comment_Report{
			id = sqlite3_column_int64(stmt, 0),
			comment_id = sqlite3_column_int64(stmt, 1),
			reporter_id = sqlite3_column_int64(stmt, 2),
			reporter_name = stmt_col_text(stmt, 3),
			reason = stmt_col_text(stmt, 4),
			status = stmt_col_text(stmt, 5),
			created_at = sqlite3_column_int64(stmt, 6),
			comment_body = stmt_col_text(stmt, 7),
			comment_hidden = sqlite3_column_int64(stmt, 8) != 0,
			comment_author = stmt_col_text(stmt, 10),
			comment_username = stmt_col_text(stmt, 11),
			story_id = sqlite3_column_int64(stmt, 12),
			story_title = stmt_col_text(stmt, 13),
			reporter_username = stmt_col_text(stmt, 14),
		})
	}
	return out[:], total
}

list_comment_reports :: proc(filter := "open") -> []Comment_Report {
	out := make([dynamic]Comment_Report, 0, 16)
	where_sql := "WHERE r.status = 'open'"
	if filter == "resolved" {
		where_sql = "WHERE r.status != 'open'"
	} else if filter == "all" {
		where_sql = ""
	}
	sql := fmt.aprintf(`SELECT r.id, r.comment_id, r.reporter_id, COALESCE(u.display_name, 'Unknown'), r.reason, r.status, r.created_at, COALESCE(c.body, ''), COALESCE(c.hidden, 0), c.author_id, COALESCE(ca.display_name, 'Unknown'), COALESCE(ca.username, ''), c.story_id, COALESCE(s.title, 'Untitled')
		FROM comment_reports r
		LEFT JOIN users u ON u.id = r.reporter_id
		LEFT JOIN comments c ON c.id = r.comment_id
		LEFT JOIN users ca ON ca.id = c.author_id
		LEFT JOIN stories s ON s.id = c.story_id
		%s ORDER BY r.created_at DESC, r.id DESC LIMIT 200`, where_sql)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Comment_Report{
			id = sqlite3_column_int64(stmt, 0),
			comment_id = sqlite3_column_int64(stmt, 1),
			reporter_id = sqlite3_column_int64(stmt, 2),
			reporter_name = stmt_col_text(stmt, 3),
			reason = stmt_col_text(stmt, 4),
			status = stmt_col_text(stmt, 5),
			created_at = sqlite3_column_int64(stmt, 6),
			comment_body = stmt_col_text(stmt, 7),
			comment_hidden = sqlite3_column_int64(stmt, 8) != 0,
			comment_author = stmt_col_text(stmt, 10),
			comment_username = stmt_col_text(stmt, 11),
			story_id = sqlite3_column_int64(stmt, 12),
			story_title = stmt_col_text(stmt, 13),
		})
	}
	return out[:]
}

dismiss_comment_report :: proc(report_id, actor_id: i64) -> string {
	actor, ok := find_user_by_id(actor_id)
	if !ok || !is_staff_role(actor.role) do return "Only staff can moderate reports."
	up := db_prepare("UPDATE comment_reports SET status = 'dismissed', resolved_at = ?1 WHERE id = ?2 AND status = 'open'")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, now_unix())
	_ = sqlite3_bind_int64(up, 2, report_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not update report."
	if sqlite3_changes(g_db) == 0 do return "Report not found or already resolved."
	record_audit(actor_id, "report_dismiss", "report", report_id)
	return ""
}

act_on_comment_report :: proc(report_id, actor_id: i64) -> string {
	actor, ok := find_user_by_id(actor_id)
	if !ok || !is_staff_role(actor.role) do return "Only staff can moderate reports."
	sel := db_prepare("SELECT comment_id FROM comment_reports WHERE id = ?1 AND status = 'open'")
	if sel == nil do return "Database error."
	_ = sqlite3_bind_int64(sel, 1, report_id)
	if sqlite3_step(sel) != SQLITE_ROW {
		_ = sqlite3_finalize(sel)
		return "Report not found or already resolved."
	}
	comment_id := sqlite3_column_int64(sel, 0)
	_ = sqlite3_finalize(sel)
	hide_err := hide_comment(comment_id, actor_id)
	if len(hide_err) > 0 do return hide_err
	up := db_prepare("UPDATE comment_reports SET status = 'actioned', resolved_at = ?1 WHERE comment_id = ?2 AND status = 'open'")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, now_unix())
	_ = sqlite3_bind_int64(up, 2, comment_id)
	_ = sqlite3_step(up)
	record_audit(actor_id, "report_hide", "comment", comment_id)
	return ""
}

get_story_revision :: proc(story_id, revision_id: i64) -> (rev: Story_Revision, ok: bool) {
	if story_id <= 0 || revision_id <= 0 do return {}, false
	stmt := db_prepare("SELECT r.id, r.story_id, r.editor_id, COALESCE(u.display_name, 'Unknown'), r.title, r.subtitle, r.body, r.cover_image, r.tags, r.note, r.created_at FROM story_revisions r LEFT JOIN users u ON u.id = r.editor_id WHERE r.id = ?1 AND r.story_id = ?2")
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, revision_id)
	_ = sqlite3_bind_int64(stmt, 2, story_id)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	return Story_Revision{
		id = sqlite3_column_int64(stmt, 0),
		story_id = sqlite3_column_int64(stmt, 1),
		editor_id = sqlite3_column_int64(stmt, 2),
		editor_name = stmt_col_text(stmt, 3),
		title = stmt_col_text(stmt, 4),
		subtitle = stmt_col_text(stmt, 5),
		body = stmt_col_text(stmt, 6),
		cover_image = stmt_col_text(stmt, 7),
		tags = stmt_col_text(stmt, 8),
		note = stmt_col_text(stmt, 9),
		created_at = sqlite3_column_int64(stmt, 10),
	}, true
}

list_story_notes :: proc(story_id: i64) -> []Story_Note {
	out := make([dynamic]Story_Note, 0, 8)
	stmt := db_prepare("SELECT n.id, n.story_id, n.author_id, COALESCE(u.display_name, 'Unknown'), COALESCE(u.username, ''), n.parent_id, n.body, n.resolved, n.created_at FROM story_notes n LEFT JOIN users u ON u.id = n.author_id WHERE n.story_id = ?1 ORDER BY n.created_at ASC, n.id ASC LIMIT 200")
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Story_Note{
			id = sqlite3_column_int64(stmt, 0),
			story_id = sqlite3_column_int64(stmt, 1),
			author_id = sqlite3_column_int64(stmt, 2),
			author_name = stmt_col_text(stmt, 3),
			author_username = stmt_col_text(stmt, 4),
			parent_id = sqlite3_column_int64(stmt, 5),
			body = stmt_col_text(stmt, 6),
			resolved = sqlite3_column_int64(stmt, 7) != 0,
			created_at = sqlite3_column_int64(stmt, 8),
		})
	}
	return out[:]
}

note_belongs_to :: proc(note_id, story_id: i64) -> bool {
	if note_id <= 0 do return false
	stmt := db_prepare("SELECT COUNT(*) FROM story_notes WHERE id = ?1 AND story_id = ?2")
	if stmt == nil do return false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, note_id)
	_ = sqlite3_bind_int64(stmt, 2, story_id)
	if sqlite3_step(stmt) == SQLITE_ROW do return sqlite3_column_int64(stmt, 0) > 0
	return false
}

add_story_note :: proc(story_id, author_id, parent_id: i64, body: string) -> (id: i64, err: string) {
	if author_id <= 0 do return 0, "Not signed in."
	st, ok := get_story(story_id)
	if !ok do return 0, "Story not found."
	if !can_edit_story(author_id, story_id) do return 0, "Only the author or editors can add notes."
	parent := parent_id
	if parent < 0 do parent = 0
	if parent > 0 && !note_belongs_to(parent, story_id) do return 0, "Note no longer exists."
	text := strings.trim_space(body)
	if len(text) == 0 do return 0, "Write a note first."
	if len(text) > 2000 do return 0, "Note is too long (max 2000 characters)."
	stmt := db_prepare("INSERT INTO story_notes (story_id, author_id, parent_id, body, resolved, created_at) VALUES (?1, ?2, ?3, ?4, 0, ?5)")
	if stmt == nil do return 0, "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	_ = sqlite3_bind_int64(stmt, 2, author_id)
	_ = sqlite3_bind_int64(stmt, 3, parent)
	stmt_bind_text(stmt, 4, text)
	_ = sqlite3_bind_int64(stmt, 5, now_unix())
	if sqlite3_step(stmt) != SQLITE_DONE do return 0, "Could not add note."
	new_id := sqlite3_last_insert_rowid(g_db)
	record_audit(author_id, parent > 0 ? "note_reply" : "note_add", "story", story_id, text)
	return new_id, ""
}

set_story_note_resolved :: proc(note_id, actor_id: i64, resolved: bool) -> string {
	note_stmt := db_prepare("SELECT story_id FROM story_notes WHERE id = ?1")
	if note_stmt == nil do return "Database error."
	_ = sqlite3_bind_int64(note_stmt, 1, note_id)
	if sqlite3_step(note_stmt) != SQLITE_ROW {
		_ = sqlite3_finalize(note_stmt)
		return "Note not found."
	}
	story_id := sqlite3_column_int64(note_stmt, 0)
	_ = sqlite3_finalize(note_stmt)
	st, ok := get_story(story_id)
	if !ok do return "Story not found."
	if !can_edit_story(actor_id, story_id) do return "Only the author or editors can update notes."
	up := db_prepare("UPDATE story_notes SET resolved = ?1, resolved_at = ?2 WHERE id = ?3")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, resolved ? 1 : 0)
	_ = sqlite3_bind_int64(up, 2, resolved ? now_unix() : 0)
	_ = sqlite3_bind_int64(up, 3, note_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not update note."
	record_audit(actor_id, resolved ? "note_resolve" : "note_reopen", "story", story_id)
	return ""
}
