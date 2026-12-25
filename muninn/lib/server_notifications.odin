#+build !js
package app

import "core:c"
import "core:fmt"
import "core:strings"

create_notification :: proc(user_id, actor_id: i64, kind: string, story_id, comment_id: i64, detail := "") {
	if user_id <= 0 || actor_id <= 0 || user_id == actor_id do return
	stmt := db_prepare("INSERT INTO notifications (user_id, actor_id, kind, story_id, comment_id, detail, read_at, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, 0, ?7)")
	if stmt == nil do return
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	_ = sqlite3_bind_int64(stmt, 2, actor_id)
	stmt_bind_text(stmt, 3, kind)
	_ = sqlite3_bind_int64(stmt, 4, story_id)
	_ = sqlite3_bind_int64(stmt, 5, comment_id)
	stmt_bind_text(stmt, 6, detail)
	_ = sqlite3_bind_int64(stmt, 7, now_unix())
	if sqlite3_step(stmt) == SQLITE_DONE do _ = enqueue_notification_email(user_id, actor_id, kind, story_id, comment_id, detail)
}

list_notifications :: proc(user_id: i64, limit := 100) -> []Notification {
	out := make([dynamic]Notification, 0, 16)
	if user_id <= 0 do return out[:]
	lim := limit
	if lim <= 0 do lim = 100
	sql := fmt.aprintf(`SELECT n.id, n.user_id, n.actor_id, COALESCE(actor.username, 'Unknown'), COALESCE(actor.display_name, 'Someone'), n.kind, n.story_id, n.comment_id, COALESCE(s.title, 'Untitled'), COALESCE(NULLIF(n.detail, ''), COALESCE(c.body, '')), n.read_at, n.created_at
		FROM notifications n
		LEFT JOIN users actor ON actor.id = n.actor_id
		LEFT JOIN stories s ON s.id = n.story_id
		LEFT JOIN comments c ON c.id = n.comment_id
		WHERE n.user_id = ?1 ORDER BY n.created_at DESC, n.id DESC LIMIT %d`, lim)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Notification{
			id = sqlite3_column_int64(stmt, 0),
			user_id = sqlite3_column_int64(stmt, 1),
			actor_id = sqlite3_column_int64(stmt, 2),
			actor_username = stmt_col_text(stmt, 3),
			actor_name = stmt_col_text(stmt, 4),
			kind = stmt_col_text(stmt, 5),
			story_id = sqlite3_column_int64(stmt, 6),
			comment_id = sqlite3_column_int64(stmt, 7),
			story_title = stmt_col_text(stmt, 8),
			body = stmt_col_text(stmt, 9),
			read = sqlite3_column_int64(stmt, 10) > 0,
			created_at = sqlite3_column_int64(stmt, 11),
		})
	}
	return out[:]
}

list_notifications_query :: proc(user_id: i64, filter: Notification_Filter) -> ([]Notification, int) {
	out := make([dynamic]Notification, 0, 16)
	if user_id <= 0 do return out[:], 0
	clauses := make([dynamic]string, 0, 4)
	args := make([dynamic]string, 0, 6)
	append(&clauses, "n.user_id = ?1")
	status := strings.trim_space(filter.filter)
	if status == "unread" {
		append(&clauses, "n.read_at = 0")
	} else if status == "comment" || status == "reply" || status == "mention" || status == "editorial" {
		append(&clauses, fmt.tprintf("n.kind = ?%d", len(args) + 2))
		append(&args, status)
	}
	q := strings.trim_space(filter.q)
	if len(q) > 0 {
		pat := fmt.tprintf("%%%s%%", q)
		idx := len(args) + 2
		append(&clauses, fmt.tprintf("(COALESCE(c.body, '') LIKE ?%d OR COALESCE(n.detail, '') LIKE ?%d OR COALESCE(s.title, '') LIKE ?%d OR COALESCE(actor.username, '') LIKE ?%d OR COALESCE(actor.display_name, '') LIKE ?%d)", idx, idx, idx, idx, idx))
		append(&args, pat)
	}
	where_sql := strings.join(clauses[:], " AND ", context.allocator)
	base := "FROM notifications n LEFT JOIN users actor ON actor.id = n.actor_id LEFT JOIN stories s ON s.id = n.story_id LEFT JOIN comments c ON c.id = n.comment_id"
	total := 0
	count_sql := fmt.tprintf("SELECT COUNT(*) %s WHERE %s", base, where_sql)
	cstmt := db_prepare(count_sql)
	if cstmt != nil {
		_ = sqlite3_bind_int64(cstmt, 1, user_id)
		for a, i in args do stmt_bind_text(cstmt, i32(i + 2), a)
		if sqlite3_step(cstmt) == SQLITE_ROW do total = int(sqlite3_column_int64(cstmt, 0))
		_ = sqlite3_finalize(cstmt)
	}
	page := filter.page
	if page < 1 do page = 1
	per_page := filter.per_page
	if per_page <= 0 do per_page = 30
	if per_page > 100 do per_page = 100
	offset := (page - 1) * per_page
	sql := fmt.tprintf(`SELECT n.id, n.user_id, n.actor_id, COALESCE(actor.username, 'Unknown'), COALESCE(actor.display_name, 'Someone'), n.kind, n.story_id, n.comment_id, COALESCE(s.title, 'Untitled'), COALESCE(NULLIF(n.detail, ''), COALESCE(c.body, '')), n.read_at, n.created_at %s WHERE %s ORDER BY n.created_at DESC, n.id DESC LIMIT %d OFFSET %d`, base, where_sql, per_page, offset)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:], total
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	for a, i in args do stmt_bind_text(stmt, i32(i + 2), a)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Notification{
			id = sqlite3_column_int64(stmt, 0),
			user_id = sqlite3_column_int64(stmt, 1),
			actor_id = sqlite3_column_int64(stmt, 2),
			actor_username = stmt_col_text(stmt, 3),
			actor_name = stmt_col_text(stmt, 4),
			kind = stmt_col_text(stmt, 5),
			story_id = sqlite3_column_int64(stmt, 6),
			comment_id = sqlite3_column_int64(stmt, 7),
			story_title = stmt_col_text(stmt, 8),
			body = stmt_col_text(stmt, 9),
			read = sqlite3_column_int64(stmt, 10) > 0,
			created_at = sqlite3_column_int64(stmt, 11),
		})
	}
	return out[:], total
}

unread_notification_count :: proc(user_id: i64) -> int {
	if user_id <= 0 do return 0
	stmt := db_prepare("SELECT COUNT(*) FROM notifications WHERE user_id = ?1 AND read_at = 0")
	if stmt == nil do return 0
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	if sqlite3_step(stmt) == SQLITE_ROW do return int(sqlite3_column_int64(stmt, 0))
	return 0
}

mark_notification_read :: proc(user_id, notification_id: i64) -> string {
	if user_id <= 0 do return "Not signed in."
	if notification_id <= 0 do return "Notification not found."
	stmt := db_prepare("UPDATE notifications SET read_at = ?1 WHERE id = ?2 AND user_id = ?3")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, now_unix())
	_ = sqlite3_bind_int64(stmt, 2, notification_id)
	_ = sqlite3_bind_int64(stmt, 3, user_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not update notification."
	if sqlite3_changes(g_db) == 0 do return "Notification not found."
	return ""
}

mark_all_notifications_read :: proc(user_id: i64) -> string {
	if user_id <= 0 do return "Not signed in."
	stmt := db_prepare("UPDATE notifications SET read_at = ?1 WHERE user_id = ?2 AND read_at = 0")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, now_unix())
	_ = sqlite3_bind_int64(stmt, 2, user_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not update notifications."
	return ""
}

notification_prefs :: proc(user_id: i64) -> Notification_Prefs {
	if user_id <= 0 do return Notification_Prefs{comments = true, replies = true, mentions = true, editorial = true}
	stmt := db_prepare("SELECT notify_email_comments, notify_email_replies, notify_email_mentions, notify_email_editorial FROM users WHERE id = ?1")
	if stmt == nil do return Notification_Prefs{comments = true, replies = true, mentions = true, editorial = true}
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	if sqlite3_step(stmt) != SQLITE_ROW do return Notification_Prefs{comments = true, replies = true, mentions = true, editorial = true}
	return Notification_Prefs{
		comments = sqlite3_column_int64(stmt, 0) != 0,
		replies = sqlite3_column_int64(stmt, 1) != 0,
		mentions = sqlite3_column_int64(stmt, 2) != 0,
		editorial = sqlite3_column_int64(stmt, 3) != 0,
	}
}

update_notification_prefs :: proc(user_id: i64, comments, replies, mentions, editorial: bool) -> string {
	if user_id <= 0 do return "Not signed in."
	stmt := db_prepare("UPDATE users SET notify_email_comments = ?1, notify_email_replies = ?2, notify_email_mentions = ?3, notify_email_editorial = ?4 WHERE id = ?5")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, comments ? 1 : 0)
	_ = sqlite3_bind_int64(stmt, 2, replies ? 1 : 0)
	_ = sqlite3_bind_int64(stmt, 3, mentions ? 1 : 0)
	_ = sqlite3_bind_int64(stmt, 4, editorial ? 1 : 0)
	_ = sqlite3_bind_int64(stmt, 5, user_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not save notification preferences."
	record_audit(user_id, "notification_prefs", "user", user_id)
	return ""
}

is_bookmarked :: proc(user_id, story_id: i64) -> bool {
	if user_id <= 0 || story_id <= 0 do return false
	stmt := db_prepare("SELECT COUNT(*) FROM bookmarks WHERE user_id = ?1 AND story_id = ?2")
	if stmt == nil do return false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	_ = sqlite3_bind_int64(stmt, 2, story_id)
	if sqlite3_step(stmt) == SQLITE_ROW do return sqlite3_column_int64(stmt, 0) > 0
	return false
}

toggle_bookmark :: proc(user_id, story_id: i64) -> (saved: bool, err: string) {
	if user_id <= 0 do return false, "Not signed in."
	st, ok := get_story(story_id)
	if !ok || st.status != "published" do return false, "Story not found."
	if is_bookmarked(user_id, story_id) {
		stmt := db_prepare("DELETE FROM bookmarks WHERE user_id = ?1 AND story_id = ?2")
		if stmt == nil do return false, "Database error."
		defer _ = sqlite3_finalize(stmt)
		_ = sqlite3_bind_int64(stmt, 1, user_id)
		_ = sqlite3_bind_int64(stmt, 2, story_id)
		if sqlite3_step(stmt) != SQLITE_DONE do return false, "Could not update bookmark."
		return false, ""
	}
	stmt := db_prepare("INSERT OR REPLACE INTO bookmarks (user_id, story_id, created_at) VALUES (?1, ?2, ?3)")
	if stmt == nil do return false, "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	_ = sqlite3_bind_int64(stmt, 2, story_id)
	_ = sqlite3_bind_int64(stmt, 3, now_unix())
	if sqlite3_step(stmt) != SQLITE_DONE do return false, "Could not update bookmark."
	return true, ""
}

list_bookmarks :: proc(user_id: i64) -> []Story {
	out := make([dynamic]Story, 0, 8)
	if user_id <= 0 do return out[:]
	sql := strings.concatenate([]string{STORY_SELECT, "JOIN bookmarks b ON b.story_id = s.id WHERE b.user_id = ?1 AND s.status = 'published' AND s.deleted_at = 0 ORDER BY b.created_at DESC, b.story_id DESC LIMIT 100"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		st := story_from_row(stmt)
		attach_story_tags(&st)
		append(&out, st)
	}
	return out[:]
}
