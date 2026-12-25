#+build !js
package app

import "core:c"
import "core:fmt"
import "core:strings"
import telemetry "huginn:telemetry"

hide_comment :: proc(comment_id, actor_id: i64) -> string {
	if actor_id <= 0 do return "Not signed in."
	stmt := db_prepare("SELECT story_id, author_id FROM comments WHERE id = ?1")
	if stmt == nil do return "Database error."
	_ = sqlite3_bind_int64(stmt, 1, comment_id)
	if sqlite3_step(stmt) != SQLITE_ROW {
		_ = sqlite3_finalize(stmt)
		return "Comment not found."
	}
	story_id := sqlite3_column_int64(stmt, 0)
	author_id := sqlite3_column_int64(stmt, 1)
	_ = sqlite3_finalize(stmt)
	if actor_id != author_id {
		u, ok := find_user_by_id(actor_id)
		if !ok || !is_staff_role(u.role) do return "You can only hide your own comments."
	}
	_ = story_id
	up := db_prepare("UPDATE comments SET hidden = 1 WHERE id = ?1")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, comment_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not hide comment."
	record_audit(actor_id, "comment_hide", "comment", comment_id, fmt.tprintf("story #%d", story_id))
	return ""
}

unhide_comment :: proc(comment_id, actor_id: i64) -> string {
	if actor_id <= 0 do return "Not signed in."
	stmt := db_prepare("SELECT story_id, author_id FROM comments WHERE id = ?1")
	if stmt == nil do return "Database error."
	_ = sqlite3_bind_int64(stmt, 1, comment_id)
	if sqlite3_step(stmt) != SQLITE_ROW {
		_ = sqlite3_finalize(stmt)
		return "Comment not found."
	}
	story_id := sqlite3_column_int64(stmt, 0)
	author_id := sqlite3_column_int64(stmt, 1)
	_ = sqlite3_finalize(stmt)
	if actor_id != author_id {
		u, ok := find_user_by_id(actor_id)
		if !ok || !is_staff_role(u.role) do return "You can only unhide your own comments."
	}
	_ = story_id
	up := db_prepare("UPDATE comments SET hidden = 0 WHERE id = ?1")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, comment_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not unhide comment."
	record_audit(actor_id, "comment_unhide", "comment", comment_id, fmt.tprintf("story #%d", story_id))
	return ""
}

list_all_comments :: proc(limit := 200) -> []Comment {
	out := make([dynamic]Comment, 0, 32)
	lim := limit
	if lim <= 0 do lim = 200
	sql := fmt.aprintf(`SELECT c.id, c.story_id, c.author_id, c.body, c.created_at, u.username, u.display_name, c.parent_id, c.hidden, COALESCE(s.title, 'Untitled story')
		FROM comments c JOIN users u ON u.id = c.author_id LEFT JOIN stories s ON s.id = c.story_id
		ORDER BY c.created_at DESC, c.id DESC LIMIT %d`, lim)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Comment{
			id = sqlite3_column_int64(stmt, 0),
			story_id = sqlite3_column_int64(stmt, 1),
			author_id = sqlite3_column_int64(stmt, 2),
			body = stmt_col_text(stmt, 3),
			created_at = sqlite3_column_int64(stmt, 4),
			author_username = stmt_col_text(stmt, 5),
			author_name = stmt_col_text(stmt, 6),
			parent_id = sqlite3_column_int64(stmt, 7),
			hidden = sqlite3_column_int64(stmt, 8) != 0,
			story_title = stmt_col_text(stmt, 9),
		})
	}
	return out[:]
}

list_all_comments_query :: proc(filter: Comment_Admin_Filter) -> ([]Comment, int) {
	out := make([dynamic]Comment, 0, 32)
	clauses := make([dynamic]string, 0, 6)
	args := make([dynamic]string, 0, 6)
	if filter.status == "hidden" {
		append(&clauses, "c.hidden = 1")
	} else if filter.status == "visible" {
		append(&clauses, "c.hidden = 0")
	}
	author := strings.trim_space(filter.author)
	if len(author) > 0 {
		append(&clauses, "u.username = ? COLLATE NOCASE")
		append(&args, author)
	}
	q := strings.trim_space(filter.q)
	if len(q) > 0 {
		append(&clauses, "c.body LIKE ?")
		append(&args, fmt.tprintf("%%%s%%", q))
	}
	where_sql := "1 = 1"
	if len(clauses) > 0 do where_sql = strings.join(clauses[:], " AND ", context.allocator)
	base := "FROM comments c JOIN users u ON u.id = c.author_id LEFT JOIN stories s ON s.id = c.story_id"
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
	sql := fmt.tprintf(`SELECT c.id, c.story_id, c.author_id, c.body, c.created_at, u.username, u.display_name, c.parent_id, c.hidden, COALESCE(s.title, 'Untitled story') %s WHERE %s ORDER BY c.created_at DESC, c.id DESC LIMIT %d OFFSET %d`, base, where_sql, per_page, offset)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:], total
	defer _ = sqlite3_finalize(stmt)
	for a, i in args do stmt_bind_text(stmt, i32(i + 1), a)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Comment{
			id = sqlite3_column_int64(stmt, 0),
			story_id = sqlite3_column_int64(stmt, 1),
			author_id = sqlite3_column_int64(stmt, 2),
			body = stmt_col_text(stmt, 3),
			created_at = sqlite3_column_int64(stmt, 4),
			author_username = stmt_col_text(stmt, 5),
			author_name = stmt_col_text(stmt, 6),
			parent_id = sqlite3_column_int64(stmt, 7),
			hidden = sqlite3_column_int64(stmt, 8) != 0,
			story_title = stmt_col_text(stmt, 9),
		})
	}
	return out[:], total
}

comment_count :: proc(story_id: i64) -> int {
	stmt := db_prepare("SELECT COUNT(*) FROM comments WHERE story_id = ?1 AND hidden = 0")
	if stmt == nil do return 0
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	if sqlite3_step(stmt) == SQLITE_ROW do return int(sqlite3_column_int64(stmt, 0))
	return 0
}

list_comments :: proc(story_id: i64) -> []Comment {
	span := telemetry.begin_child_named("db.list_comments")
	defer telemetry.span_end(span)
	out := make([dynamic]Comment, 0, 4)
	stmt := db_prepare(`SELECT c.id, c.story_id, c.author_id, c.body, c.created_at, u.username, u.display_name, c.parent_id, c.hidden
		FROM comments c JOIN users u ON u.id = c.author_id WHERE c.story_id = ?1 AND c.hidden = 0 ORDER BY c.created_at ASC, c.id ASC LIMIT 200`)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Comment{
			id = sqlite3_column_int64(stmt, 0),
			story_id = sqlite3_column_int64(stmt, 1),
			author_id = sqlite3_column_int64(stmt, 2),
			body = stmt_col_text(stmt, 3),
			created_at = sqlite3_column_int64(stmt, 4),
			author_username = stmt_col_text(stmt, 5),
			author_name = stmt_col_text(stmt, 6),
			parent_id = sqlite3_column_int64(stmt, 7),
			hidden = sqlite3_column_int64(stmt, 8) != 0,
		})
	}
	return out[:]
}

comment_belongs_to :: proc(comment_id, story_id: i64) -> bool {
	if comment_id <= 0 do return false
	stmt := db_prepare("SELECT COUNT(*) FROM comments WHERE id = ?1 AND story_id = ?2")
	if stmt == nil do return false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, comment_id)
	_ = sqlite3_bind_int64(stmt, 2, story_id)
	if sqlite3_step(stmt) == SQLITE_ROW do return sqlite3_column_int64(stmt, 0) > 0
	return false
}

parse_comment_mentions :: proc(text: string) -> []string {
	out := make([dynamic]string, 0, 4)
	seen := make(map[string]bool)
	defer delete(seen)
	i := 0
	for i < len(text) {
		if text[i] != '@' {
			i += 1
			continue
		}
		if i > 0 {
			prev := text[i - 1]
			if (prev >= 'a' && prev <= 'z') || (prev >= 'A' && prev <= 'Z') || (prev >= '0' && prev <= '9') || prev == '_' || prev == '.' {
				i += 1
				continue
			}
		}
		j := i + 1
		for j < len(text) {
			ch := text[j]
			if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' {
				j += 1
			} else {
				break
			}
		}
		name_len := j - i - 1
		if name_len >= 3 && name_len <= 24 {
			uname := strings.to_lower(text[i + 1:j], context.allocator)
			if !seen[uname] && len(out) < 10 {
				seen[uname] = true
				append(&out, uname)
			}
		}
		if j > i + 1 {
			i = j
		} else {
			i += 1
		}
	}
	return out[:]
}

create_comment :: proc(story_id, author_id, parent_id: i64, body: string) -> (i64, string) {
	span := telemetry.begin_child_named("db.create_comment")
	defer telemetry.span_end(span)
	if author_id <= 0 do return 0, "Not signed in."
	telemetry_annotate_id("story", story_id)
	st, found := get_story(story_id)
	if !found || st.status != "published" do return 0, "Story not found."
	parent := parent_id
	if parent < 0 do parent = 0
	if parent > 0 && !comment_belongs_to(parent, story_id) do return 0, "Reply target no longer exists."
	text := strings.trim_space(body)
	if len(text) == 0 do return 0, "Write a response first."
	if len(text) > 2000 do return 0, "Response is too long (max 2000 characters)."
	stmt := db_prepare("INSERT INTO comments (story_id, author_id, parent_id, body, created_at) VALUES (?1, ?2, ?3, ?4, ?5)")
	if stmt == nil do return 0, "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	_ = sqlite3_bind_int64(stmt, 2, author_id)
	_ = sqlite3_bind_int64(stmt, 3, parent)
	stmt_bind_text(stmt, 4, text)
	_ = sqlite3_bind_int64(stmt, 5, now_unix())
	if sqlite3_step(stmt) != SQLITE_DONE do return 0, "Could not post response."
	comment_id := sqlite3_last_insert_rowid(g_db)
	telemetry_annotate_id("comment", comment_id)
	notified := make(map[i64]bool)
	defer delete(notified)
	st_author := st.author_id
	if st_author != author_id {
		create_notification(st_author, author_id, "comment", story_id, comment_id)
		notified[st_author] = true
	}
	if parent > 0 {
		pstmt := db_prepare("SELECT author_id FROM comments WHERE id = ?1")
		if pstmt != nil {
			_ = sqlite3_bind_int64(pstmt, 1, parent)
			if sqlite3_step(pstmt) == SQLITE_ROW {
				parent_author := sqlite3_column_int64(pstmt, 0)
				if parent_author > 0 && parent_author != author_id && !notified[parent_author] {
					create_notification(parent_author, author_id, "reply", story_id, comment_id)
					notified[parent_author] = true
				}
			}
			_ = sqlite3_finalize(pstmt)
		}
	}
	for uname in parse_comment_mentions(text) {
		mu, mok := find_user_by_username(uname)
		if !mok || mu.id == author_id || notified[mu.id] do continue
		notified[mu.id] = true
		create_notification(mu.id, author_id, "mention", story_id, comment_id)
	}
	return comment_id, ""
}

clap_total :: proc(story_id: i64) -> int {
	stmt := db_prepare("SELECT COALESCE(SUM(count), 0) FROM claps WHERE story_id = ?1")
	if stmt == nil do return 0
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	if sqlite3_step(stmt) == SQLITE_ROW do return int(sqlite3_column_int64(stmt, 0))
	return 0
}

clap_mine :: proc(story_id, user_id: i64) -> int {
	if user_id <= 0 do return 0
	stmt := db_prepare("SELECT count FROM claps WHERE story_id = ?1 AND user_id = ?2")
	if stmt == nil do return 0
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	_ = sqlite3_bind_int64(stmt, 2, user_id)
	if sqlite3_step(stmt) == SQLITE_ROW do return int(sqlite3_column_int64(stmt, 0))
	return 0
}

add_clap :: proc(story_id, user_id: i64, count: int) -> (total, mine: int, err: string) {
	if !claps_enabled() do return 0, 0, "Claps are disabled."
	if user_id <= 0 do return 0, 0, "Not signed in."
	st, found := get_story(story_id)
	if !found || st.status != "published" do return 0, 0, "Story not found."
	cnt := count
	if cnt < 1 do cnt = 1
	if cnt > CLAP_MAX do cnt = CLAP_MAX
	existing := clap_mine(story_id, user_id)
	allowed := cnt
	if existing + allowed > CLAP_MAX do allowed = CLAP_MAX - existing
	if allowed > 0 {
		new_count := existing + allowed
		stmt := db_prepare("INSERT OR REPLACE INTO claps (story_id, user_id, count) VALUES (?1, ?2, ?3)")
		if stmt == nil do return 0, 0, "Database error."
		defer _ = sqlite3_finalize(stmt)
		_ = sqlite3_bind_int64(stmt, 1, story_id)
		_ = sqlite3_bind_int64(stmt, 2, user_id)
		_ = sqlite3_bind_int64(stmt, 3, i64(new_count))
		if sqlite3_step(stmt) != SQLITE_DONE do return 0, 0, "Could not save clap."
	}
	return clap_total(story_id), clap_mine(story_id, user_id), ""
}
