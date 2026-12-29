#+build !js
package app

import "core:fmt"
import "base:runtime"
import "core:strings"
import telemetry "huginn:telemetry"

telemetry_annotate_id :: proc(key: string, id: i64) {
	if id <= 0 || !telemetry.trace_active() do return
	telemetry.append_trace_context(fmt.tprintf("%s=%d", key, id))
}

find_user_by_id :: proc(id: i64) -> (u: User, ok: bool) {
	span := telemetry.begin_child_named("db.user")
	defer telemetry.span_end(span)
	if id <= 0 do return {}, false
	telemetry_annotate_id("user", id)
	stmt := db_prepare("SELECT id, username, display_name, bio, created_at, avatar, role, email, email_verified, disabled FROM users WHERE id = ?1")
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, id)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	return User{
		id = sqlite3_column_int64(stmt, 0),
		username = stmt_col_text(stmt, 1),
		display_name = stmt_col_text(stmt, 2),
		bio = stmt_col_text(stmt, 3),
		created_at = sqlite3_column_int64(stmt, 4),
		avatar = stmt_col_text(stmt, 5),
		role = stmt_col_text(stmt, 6),
		email = stmt_col_text(stmt, 7),
		email_verified = sqlite3_column_int64(stmt, 8) != 0,
		disabled = sqlite3_column_int64(stmt, 9) != 0,
	}, true
}

find_user_by_username :: proc(username: string) -> (u: User, ok: bool) {
	if len(username) == 0 do return {}, false
	stmt := db_prepare("SELECT id, username, display_name, bio, created_at, avatar, role, email, email_verified, disabled FROM users WHERE username = ?1 COLLATE NOCASE")
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, username)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	return User{
		id = sqlite3_column_int64(stmt, 0),
		username = stmt_col_text(stmt, 1),
		display_name = stmt_col_text(stmt, 2),
		bio = stmt_col_text(stmt, 3),
		created_at = sqlite3_column_int64(stmt, 4),
		avatar = stmt_col_text(stmt, 5),
		role = stmt_col_text(stmt, 6),
		email = stmt_col_text(stmt, 7),
		email_verified = sqlite3_column_int64(stmt, 8) != 0,
		disabled = sqlite3_column_int64(stmt, 9) != 0,
	}, true
}

find_user_by_email :: proc(email: string) -> (u: User, ok: bool) {
	addr := strings.to_lower(strings.trim_space(email), context.allocator)
	if len(addr) == 0 do return {}, false
	stmt := db_prepare("SELECT id, username, display_name, bio, created_at, avatar, role, email, email_verified, disabled FROM users WHERE email = ?1 COLLATE NOCASE")
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, addr)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	return User{
		id = sqlite3_column_int64(stmt, 0),
		username = stmt_col_text(stmt, 1),
		display_name = stmt_col_text(stmt, 2),
		bio = stmt_col_text(stmt, 3),
		created_at = sqlite3_column_int64(stmt, 4),
		avatar = stmt_col_text(stmt, 5),
		role = stmt_col_text(stmt, 6),
		email = stmt_col_text(stmt, 7),
		email_verified = sqlite3_column_int64(stmt, 8) != 0,
		disabled = sqlite3_column_int64(stmt, 9) != 0,
	}, true
}

email_in_use :: proc(email: string, exclude_user_id: i64 = 0) -> bool {
	addr := strings.to_lower(strings.trim_space(email), context.allocator)
	if len(addr) == 0 do return false
	stmt := db_prepare("SELECT id FROM users WHERE email = ?1 COLLATE NOCASE AND id != ?2 LIMIT 1")
	if stmt == nil do return false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, addr)
	_ = sqlite3_bind_int64(stmt, 2, exclude_user_id)
	return sqlite3_step(stmt) == SQLITE_ROW
}

valid_username :: proc(name: string) -> bool {
	if len(name) < 3 || len(name) > 24 do return false
	for i in 0..<len(name) {
		ch := name[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_'
		if !ok do return false
	}
	return true
}

create_user :: proc(username, display_name, password: string) -> (id: i64, err: string) {
	uname := strings.to_lower(strings.trim_space(username), context.allocator)
	if !valid_username(uname) do return 0, "Username must be 3-24 letters, numbers, or underscores."
	if len(password) < PASSWORD_MIN_LENGTH do return 0, "Password must be at least 8 characters."
	if _, exists := find_user_by_username(uname); exists do return 0, "That username is already taken."
	display := strings.trim_space(display_name)
	if len(display) == 0 do display = uname
	if len(display) > 60 do display = display[:60]
	record := make_password_record(password)
	role := "author"
	if cstmt := db_prepare("SELECT COUNT(*) FROM users"); cstmt != nil {
		if sqlite3_step(cstmt) == SQLITE_ROW && sqlite3_column_int64(cstmt, 0) == 0 do role = "admin"
		_ = sqlite3_finalize(cstmt)
	}
	stmt := db_prepare("INSERT INTO users (username, display_name, bio, role, password_hash, created_at) VALUES (?1, ?2, '', ?3, ?4, ?5)")
	if stmt == nil do return 0, "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, uname)
	stmt_bind_text(stmt, 2, display)
	stmt_bind_text(stmt, 3, role)
	stmt_bind_text(stmt, 4, record)
	_ = sqlite3_bind_int64(stmt, 5, now_unix())
	if sqlite3_step(stmt) != SQLITE_DONE do return 0, "Could not create account."
	new_id := sqlite3_last_insert_rowid(g_db)
	record_audit(new_id, "register", "user", new_id, uname)
	return new_id, ""
}

authenticate :: proc(username, password: string) -> (u: User, ok: bool) {
	span := telemetry.begin_child_named("auth.authenticate")
	defer telemetry.span_end(span)
	uname := strings.trim_space(username)
	if len(uname) == 0 || len(password) == 0 do return {}, false
	stmt := db_prepare("SELECT id, username, display_name, bio, created_at, avatar, role, password_hash, email, email_verified FROM users WHERE username = ?1 COLLATE NOCASE")
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, uname)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	if sqlite3_column_int64(stmt, 10) != 0 do return {}, false
	record := stmt_col_text(stmt, 7)
	if !verify_password(password, record) do return {}, false
	if password_needs_rehash(record) {
		if up := db_prepare("UPDATE users SET password_hash = ?1 WHERE id = ?2"); up != nil {
			stmt_bind_text(up, 1, make_password_record(password))
			_ = sqlite3_bind_int64(up, 2, sqlite3_column_int64(stmt, 0))
			_ = sqlite3_step(up)
			_ = sqlite3_finalize(up)
		}
	}
	return User{
		id = sqlite3_column_int64(stmt, 0),
		username = stmt_col_text(stmt, 1),
		display_name = stmt_col_text(stmt, 2),
		bio = stmt_col_text(stmt, 3),
		created_at = sqlite3_column_int64(stmt, 4),
		avatar = stmt_col_text(stmt, 5),
		role = stmt_col_text(stmt, 6),
		email = stmt_col_text(stmt, 8),
		email_verified = sqlite3_column_int64(stmt, 9) != 0,
		disabled = sqlite3_column_int64(stmt, 10) != 0,
	}, true
}

list_users :: proc() -> []User {
	out := make([dynamic]User, 0, 16)
	stmt := db_prepare("SELECT id, username, display_name, bio, created_at, avatar, role, email, email_verified, disabled FROM users ORDER BY created_at ASC, id ASC")
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, User{
			id = sqlite3_column_int64(stmt, 0),
			username = stmt_col_text(stmt, 1),
			display_name = stmt_col_text(stmt, 2),
			bio = stmt_col_text(stmt, 3),
			created_at = sqlite3_column_int64(stmt, 4),
			avatar = stmt_col_text(stmt, 5),
			role = stmt_col_text(stmt, 6),
			email = stmt_col_text(stmt, 7),
			email_verified = sqlite3_column_int64(stmt, 8) != 0,
		})
	}
	return out[:]
}

list_users_page :: proc(page := 1, per_page := 50, query := "", role_filter := "") -> (out: []User, total: int, effective_page: int) {
	q := strings.trim_space(query)
	rf := strings.to_lower(strings.trim_space(role_filter))
	lim := per_page
	if lim <= 0 do lim = 50
	if lim > 200 do lim = 200
	clauses := make([dynamic]string, 0, 4)
	args := make([dynamic]string, 0, 4)
	if len(q) > 0 {
		append(&clauses, "(username LIKE ? OR display_name LIKE ?)")
		pat := fmt.tprintf("%%%s%%", q)
		append(&args, pat)
		append(&args, pat)
	}
	if rf == "disabled" {
		append(&clauses, "disabled != 0")
	} else if rf == "admin" || rf == "editor" || rf == "author" {
		append(&clauses, "role = ?")
		append(&args, rf)
	}
	where_sql := "1 = 1"
	if len(clauses) > 0 do where_sql = strings.join(clauses[:], " AND ", context.allocator)
	cstmt := db_prepare(fmt.tprintf("SELECT COUNT(*) FROM users WHERE %s", where_sql))
	if cstmt != nil {
		for a, i in args do stmt_bind_text(cstmt, i32(i + 1), a)
		if sqlite3_step(cstmt) == SQLITE_ROW do total = int(sqlite3_column_int64(cstmt, 0))
		_ = sqlite3_finalize(cstmt)
	}
	pages := (total + lim - 1) / lim
	if pages < 1 do pages = 1
	effective_page = page
	if effective_page < 1 do effective_page = 1
	if effective_page > pages do effective_page = pages
	offset := (effective_page - 1) * lim
	rows := make([dynamic]User, 0, lim)
	query_sql := fmt.tprintf("SELECT id, username, display_name, bio, created_at, avatar, role, email, email_verified, disabled FROM users WHERE %s ORDER BY created_at ASC, id ASC LIMIT ? OFFSET ?", where_sql)
	stmt := db_prepare(query_sql)
	if stmt == nil do return rows[:], total, effective_page
	defer _ = sqlite3_finalize(stmt)
	for a, i in args do stmt_bind_text(stmt, i32(i + 1), a)
	next_idx := len(args) + 1
	_ = sqlite3_bind_int64(stmt, i32(next_idx), i64(lim))
	_ = sqlite3_bind_int64(stmt, i32(next_idx + 1), i64(offset))
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&rows, User{
			id = sqlite3_column_int64(stmt, 0),
			username = stmt_col_text(stmt, 1),
			display_name = stmt_col_text(stmt, 2),
			bio = stmt_col_text(stmt, 3),
			created_at = sqlite3_column_int64(stmt, 4),
			avatar = stmt_col_text(stmt, 5),
			role = stmt_col_text(stmt, 6),
			email = stmt_col_text(stmt, 7),
			email_verified = sqlite3_column_int64(stmt, 8) != 0,
			disabled = sqlite3_column_int64(stmt, 9) != 0,
		})
	}
	delete(clauses)
	delete(args)
	return rows[:], total, effective_page
}

set_user_disabled :: proc(actor_id, target_id: i64, disabled: bool) -> string {
	actor, ok := find_user_by_id(actor_id)
	if !ok || !is_admin_role(actor.role) do return "Only admins can disable users."
	target, tok := find_user_by_id(target_id)
	if !tok do return "User not found."
	if disabled && target.id == actor_id do return "You cannot disable your own account."
	if disabled && target.role == "admin" {
		stmt := db_prepare("SELECT COUNT(*) FROM users WHERE role = 'admin' AND disabled = 0 AND id != ?1")
		if stmt != nil {
			defer _ = sqlite3_finalize(stmt)
			_ = sqlite3_bind_int64(stmt, 1, target_id)
			if sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int64(stmt, 0) <= 0 do return "Cannot disable the last admin."
		}
	}
	up := db_prepare("UPDATE users SET disabled = ?1 WHERE id = ?2")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, disabled ? 1 : 0)
	_ = sqlite3_bind_int64(up, 2, target_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not update account status."
	record_audit(actor_id, disabled ? "user_disable" : "user_enable", "user", target_id)
	return ""
}

set_user_role :: proc(actor_id, target_id: i64, role: string) -> string {
	actor, ok := find_user_by_id(actor_id)
	if !ok || !is_admin_role(actor.role) do return "Only admins can change roles."
	if role != "admin" && role != "editor" && role != "author" do return "Invalid role."
	target, tok := find_user_by_id(target_id)
	if !tok do return "User not found."
	if target.role == "admin" && role != "admin" {
		stmt := db_prepare("SELECT COUNT(*) FROM users WHERE role = 'admin' AND disabled = 0")
		if stmt != nil {
			defer _ = sqlite3_finalize(stmt)
			if sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int64(stmt, 0) <= 1 do return "Cannot remove the last admin."
		}
	}
	up := db_prepare("UPDATE users SET role = ?1 WHERE id = ?2")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, role)
	_ = sqlite3_bind_int64(up, 2, target_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not update role."
	record_audit(actor_id, "role_change", "user", target_id, fmt.tprintf("%s -> %s", target.role, role))
	return ""
}

admin_stats :: proc() -> (users, stories, published, comments: int) {
	if s := db_prepare("SELECT COUNT(*) FROM users"); s != nil {
		if sqlite3_step(s) == SQLITE_ROW do users = int(sqlite3_column_int64(s, 0))
		_ = sqlite3_finalize(s)
	}
	if s := db_prepare("SELECT COUNT(*) FROM stories WHERE deleted_at = 0"); s != nil {
		if sqlite3_step(s) == SQLITE_ROW do stories = int(sqlite3_column_int64(s, 0))
		_ = sqlite3_finalize(s)
	}
	if s := db_prepare("SELECT COUNT(*) FROM stories WHERE deleted_at = 0 AND status = 'published'"); s != nil {
		if sqlite3_step(s) == SQLITE_ROW do published = int(sqlite3_column_int64(s, 0))
		_ = sqlite3_finalize(s)
	}
	if s := db_prepare("SELECT COUNT(*) FROM comments WHERE hidden = 0"); s != nil {
		if sqlite3_step(s) == SQLITE_ROW do comments = int(sqlite3_column_int64(s, 0))
		_ = sqlite3_finalize(s)
	}
	return
}

list_all_stories_page :: proc(filter: Admin_Story_Filter) -> (out: []Story, total: int) {
	span := telemetry.begin_child_named("db.admin_stories_page")
	defer telemetry.span_end(span)
	rows := make([dynamic]Story, 0, 20)
	clauses := make([dynamic]string, 0, 8)
	args := make([dynamic]string, 0, 8)
	want_trash := strings.trim_space(filter.status) == "trash" || strings.trim_space(filter.status) == "deleted"
	if want_trash {
		append(&clauses, "s.deleted_at > 0")
	} else {
		append(&clauses, "s.deleted_at = 0")
		for part in strings.split(strings.trim_space(filter.status), ",", context.temp_allocator) {
			st := strings.trim_space(part)
			if st == "draft" || st == "review" || st == "published" || st == "scheduled" {
				dup := false
				for x in args do if x == st do dup = true
				if dup do continue
				append(&args, st)
			}
		}
	}
	status_count := 0
	for a in args do if a == "draft" || a == "review" || a == "published" || a == "scheduled" do status_count += 1
	if status_count == 1 {
		append(&clauses, "s.status = ?")
	} else if status_count > 1 {
		placeholders := strings.builder_make()
		for i in 0..<status_count {
			if i > 0 do strings.write_string(&placeholders, ", ")
			strings.write_byte(&placeholders, '?')
		}
		append(&clauses, fmt.tprintf("s.status IN (%s)", strings.to_string(placeholders)))
	}
	author := strings.trim_space(filter.author)
	if len(author) > 0 {
		append(&clauses, "u.username = ? COLLATE NOCASE")
		append(&args, author)
	}
	tag_raw := strings.trim_space(filter.tag)
	if len(tag_raw) > 0 {
		_, slug := normalize_tag(tag_raw)
		if len(slug) > 0 {
			append(&clauses, "EXISTS (SELECT 1 FROM story_tags st JOIN tags t ON t.id = st.tag_id WHERE st.story_id = s.id AND t.slug = ?)")
			append(&args, slug)
		}
	}
	q := strings.trim_space(filter.q)
	if len(q) > 0 {
		pat := fmt.tprintf("%%%s%%", q)
		append(&clauses, "(s.title LIKE ? OR s.subtitle LIKE ? OR s.body LIKE ?)")
		append(&args, pat)
		append(&args, pat)
		append(&args, pat)
	}
	where_sql := strings.join(clauses[:], " AND ", context.allocator)
	count_span := telemetry.begin_child_named("db.admin_stories_count")
	count_from := len(author) > 0 ? "JOIN users u ON u.id = s.author_id" : ""
	cstmt := db_prepare(fmt.tprintf("SELECT COUNT(*) FROM stories s %s WHERE %s", count_from, where_sql))
	if cstmt != nil {
		for a, i in args do stmt_bind_text(cstmt, i32(i + 1), a)
		if sqlite3_step(cstmt) == SQLITE_ROW do total = int(sqlite3_column_int64(cstmt, 0))
		_ = sqlite3_finalize(cstmt)
	}
	telemetry.span_end(count_span)
	page := filter.page
	if page < 1 do page = 1
	per_page := filter.per_page
	if per_page <= 0 do per_page = 20
	if per_page > 100 do per_page = 100
	pages := (total + per_page - 1) / per_page
	if pages < 1 do pages = 1
	if page > pages do page = pages
	offset := (page - 1) * per_page
	order := "ORDER BY s.updated_at DESC, s.id DESC"
	switch strings.trim_space(filter.sort) {
	case "newest": order = "ORDER BY s.created_at DESC, s.id DESC"
	case "oldest": order = "ORDER BY s.created_at ASC, s.id ASC"
	case "title": order = "ORDER BY s.title COLLATE NOCASE ASC, s.id DESC"
	}
	rows_span := telemetry.begin_child_named("db.admin_stories_rows")
	sql := fmt.tprintf("%sWHERE %s %s LIMIT ? OFFSET ?", STORY_SELECT, where_sql, order)
	stmt := db_prepare(sql)
	if stmt == nil {
		telemetry.span_end(rows_span)
		return rows[:], total
	}
	defer _ = sqlite3_finalize(stmt)
	for a, i in args do stmt_bind_text(stmt, i32(i + 1), a)
	next_idx := len(args) + 1
	_ = sqlite3_bind_int64(stmt, i32(next_idx), i64(per_page))
	_ = sqlite3_bind_int64(stmt, i32(next_idx + 1), i64(offset))
	for sqlite3_step(stmt) == SQLITE_ROW {
		st := story_from_row(stmt)
		attach_story_tags(&st)
		append(&rows, st)
	}
	telemetry.span_end(rows_span)
	delete(clauses)
	delete(args)
	return rows[:], total
}

list_all_stories_query :: proc(filter: Admin_Story_Filter) -> []Story {
	stories, _ := list_all_stories_page(filter)
	return stories
}

list_all_stories_filtered :: proc(status: string) -> []Story {
	return list_all_stories_query(Admin_Story_Filter{status = status})
}

list_all_stories :: proc() -> []Story {
	return list_all_stories_filtered("")
}

list_story_views :: proc(user_id: i64) -> []Story_View {
	span := telemetry.begin_child_named("db.story_views")
	defer telemetry.span_end(span)
	out := make([dynamic]Story_View, 0, 8)
	if user_id <= 0 do return out[:]
	stmt := db_prepare("SELECT id, name, href FROM story_views WHERE user_id = ?1 ORDER BY name COLLATE NOCASE ASC, id ASC")
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Story_View{
			id = sqlite3_column_int64(stmt, 0),
			name = stmt_col_text(stmt, 1),
			href = stmt_col_text(stmt, 2),
		})
	}
	return out[:]
}

save_story_view :: proc(user_id: i64, name, href: string) -> string {
	if user_id <= 0 do return "Not signed in."
	nm := strings.trim_space(name)
	if len(nm) == 0 do return "Name the view first."
	if len(nm) > 40 do return "View name is too long (max 40 characters)."
	h := strings.trim_space(href)
	is_stories := h == "/workspace/stories" || strings.has_prefix(h, "/workspace/stories?")
	if !is_stories do return "Invalid view link."
	if len(h) > 600 do return "View link is too long."
	stmt := db_prepare("INSERT INTO story_views (user_id, name, href, created_at) VALUES (?1, ?2, ?3, ?4) ON CONFLICT(user_id, name) DO UPDATE SET href = excluded.href, created_at = excluded.created_at")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	stmt_bind_text(stmt, 2, nm)
	stmt_bind_text(stmt, 3, h)
	_ = sqlite3_bind_int64(stmt, 4, now_unix())
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not save view."
	return ""
}

delete_story_view :: proc(user_id, view_id: i64) -> string {
	if user_id <= 0 do return "Not signed in."
	if view_id <= 0 do return "Saved view not found."
	stmt := db_prepare("DELETE FROM story_views WHERE id = ?1 AND user_id = ?2")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, view_id)
	_ = sqlite3_bind_int64(stmt, 2, user_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not delete view."
	if sqlite3_changes(g_db) == 0 do return "Saved view not found."
	return ""
}

revoke_user_sessions :: proc(user_id: i64) {
	if user_id <= 0 || !db_ensure() do return
	stmt := db_prepare("DELETE FROM sessions WHERE value = ?1")
	if stmt == nil do return
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, i64_string(user_id))
	_ = sqlite3_step(stmt)
}

change_password :: proc(user_id: i64, current, new_password: string) -> string {
	if user_id <= 0 do return "Not signed in."
	if len(new_password) < PASSWORD_MIN_LENGTH do return "New password must be at least 8 characters."
	stmt := db_prepare("SELECT password_hash FROM users WHERE id = ?1")
	if stmt == nil do return "Database error."
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	if sqlite3_step(stmt) != SQLITE_ROW {
		_ = sqlite3_finalize(stmt)
		return "Account not found."
	}
	record := stmt_col_text(stmt, 0)
	_ = sqlite3_finalize(stmt)
	if !verify_password(current, record) do return "Current password is incorrect."
	up := db_prepare("UPDATE users SET password_hash = ?1 WHERE id = ?2")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, make_password_record(new_password))
	_ = sqlite3_bind_int64(up, 2, user_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not update password."
	revoke_user_sessions(user_id)
	record_audit(user_id, "password_change", "user", user_id)
	return ""
}

admin_reset_password :: proc(actor_id, target_id: i64, new_password: string) -> string {
	actor, ok := find_user_by_id(actor_id)
	if !ok || !is_admin_role(actor.role) do return "Only admins can reset passwords."
	if len(new_password) < PASSWORD_MIN_LENGTH do return "New password must be at least 8 characters."
	if _, tok := find_user_by_id(target_id); !tok do return "User not found."
	up := db_prepare("UPDATE users SET password_hash = ?1 WHERE id = ?2")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, make_password_record(new_password))
	_ = sqlite3_bind_int64(up, 2, target_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not reset password."
	revoke_user_sessions(target_id)
	record_audit(actor_id, "password_reset", "user", target_id)
	return ""
}

Rate_Entry :: struct {
	count:    int,
	reset_at: i64,
}

rate_limited :: proc(key: string, limit: int, window: i64) -> bool {
	if !db_ensure() do return false
	now := now_unix()
	count := 0
	reset_at := now + window
	stmt := db_prepare("SELECT count, reset_at FROM rate_limits WHERE key = ?1")
	if stmt != nil {
		stmt_bind_text(stmt, 1, key)
		if sqlite3_step(stmt) == SQLITE_ROW {
			count = int(sqlite3_column_int64(stmt, 0))
			reset_at = sqlite3_column_int64(stmt, 1)
		}
		_ = sqlite3_finalize(stmt)
	}
	if count == 0 || now >= reset_at {
		count = 1
		reset_at = now + window
		up := db_prepare("INSERT INTO rate_limits (key, count, reset_at) VALUES (?1, ?2, ?3) ON CONFLICT(key) DO UPDATE SET count = excluded.count, reset_at = excluded.reset_at")
		if up != nil {
			stmt_bind_text(up, 1, key)
			_ = sqlite3_bind_int64(up, 2, i64(count))
			_ = sqlite3_bind_int64(up, 3, reset_at)
			_ = sqlite3_step(up)
			_ = sqlite3_finalize(up)
		}
	} else {
		count += 1
		up := db_prepare("UPDATE rate_limits SET count = ?1 WHERE key = ?2")
		if up != nil {
			_ = sqlite3_bind_int64(up, 1, i64(count))
			stmt_bind_text(up, 2, key)
			_ = sqlite3_step(up)
			_ = sqlite3_finalize(up)
		}
	}
	return count > limit
}

rate_clear :: proc(key: string) {
	if !db_ensure() do return
	stmt := db_prepare("DELETE FROM rate_limits WHERE key = ?1")
	if stmt == nil do return
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, key)
	_ = sqlite3_step(stmt)
}

login_rate_limited :: proc(username: string) -> bool {
	u := strings.to_lower(strings.trim_space(username), runtime.heap_allocator())
	key := strings.concatenate([]string{"login:", u}, runtime.heap_allocator())
	return rate_limited(key, 10, 60)
}

clear_login_rate :: proc(username: string) {
	u := strings.to_lower(strings.trim_space(username), runtime.heap_allocator())
	key := strings.concatenate([]string{"login:", u}, runtime.heap_allocator())
	rate_clear(key)
}

register_rate_limited :: proc(username: string) -> bool {
	u := strings.to_lower(strings.trim_space(username), runtime.heap_allocator())
	key := strings.concatenate([]string{"register:", u}, runtime.heap_allocator())
	return rate_limited(key, 5, 60)
}

clear_register_rate :: proc(username: string) {
	u := strings.to_lower(strings.trim_space(username), runtime.heap_allocator())
	key := strings.concatenate([]string{"register:", u}, runtime.heap_allocator())
	rate_clear(key)
}

invite_rate_limited :: proc() -> bool {
	return rate_limited("invite:attempt", 8, 60)
}

clear_invite_rate :: proc() {
	rate_clear("invite:attempt")
}

forgot_rate_limited :: proc(email: string) -> bool {
	u := strings.to_lower(strings.trim_space(email), runtime.heap_allocator())
	key := strings.concatenate([]string{"forgot:", u}, runtime.heap_allocator())
	return rate_limited(key, 5, 900)
}

verification_rate_limited :: proc(user_id: i64) -> bool {
	key := strings.concatenate([]string{"verify:", i64_string(user_id)}, runtime.heap_allocator())
	return rate_limited(key, 5, 600)
}

update_user_profile :: proc(id: i64, display_name, bio, avatar: string) -> string {
	if id <= 0 do return "Not signed in."
	display := strings.trim_space(display_name)
	if len(display) == 0 do return "Display name cannot be empty."
	if len(display) > 60 {
		cut := 60
		for cut > 0 && (display[cut] & 0xC0) == 0x80 do cut -= 1
		display = strings.trim_space(display[:cut])
	}
	b := strings.trim_space(bio)
	if len(b) > 300 {
		cut := 300
		for cut > 0 && (b[cut] & 0xC0) == 0x80 do cut -= 1
		b = strings.trim_space(b[:cut])
	}
	a := strings.trim_space(avatar)
	if len(a) > 0 {
		if !(strings.has_prefix(a, "/uploads/") || strings.has_prefix(a, "http://") || strings.has_prefix(a, "https://")) {
			return "Invalid avatar image URL."
		}
	}
	stmt := db_prepare("UPDATE users SET display_name = ?1, bio = ?2, avatar = ?3 WHERE id = ?4")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, display)
	stmt_bind_text(stmt, 2, b)
	stmt_bind_text(stmt, 3, a)
	_ = sqlite3_bind_int64(stmt, 4, id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not update profile."
	sync_author_fts(id)
	return ""
}
