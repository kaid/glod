#+build !js
package app

import "core:fmt"
import "base:runtime"
import "core:strings"
import "core:time"

schedule_story :: proc(story_id, actor_id, scheduled_at: i64) -> string {
	if actor_id <= 0 do return "Not signed in."
	st, ok := get_story(story_id)
	if !ok do return "Story not found."
	if !can_edit_story(actor_id, story_id) do return "You can only edit your own stories."
	if st.status == "published" do return "Unpublish the story before scheduling."
	if len(strings.trim_space(st.title)) == 0 do return "Add a title before scheduling."
	if !body_has_content(st.body) do return "Write something before scheduling."
	if scheduled_at <= now_unix() do return "Publish time must be in the future."
	prev := st.pre_schedule_status
	if st.status != "scheduled" {
		prev = st.status
	}
	if len(prev) == 0 || prev == "scheduled" do prev = "draft"
	up := db_prepare("UPDATE stories SET status = 'scheduled', scheduled_at = ?1, pre_schedule_status = ?2, updated_at = ?3 WHERE id = ?4")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, scheduled_at)
	stmt_bind_text(up, 2, prev)
	_ = sqlite3_bind_int64(up, 3, now_unix())
	_ = sqlite3_bind_int64(up, 4, story_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not schedule story."
	sync_story_fts(story_id)
	record_audit(actor_id, "story_schedule", "story", story_id, fmt.tprintf("at %d", scheduled_at))
	return ""
}

cancel_scheduled_story :: proc(story_id, actor_id: i64) -> string {
	st, ok := get_story(story_id)
	if !ok do return "Story not found."
	if !can_edit_story(actor_id, story_id) do return "You can only edit your own stories."
	if st.status != "scheduled" do return "Story is not scheduled."
	target := st.pre_schedule_status
	if target != "review" && target != "draft" do target = "draft"
	up := db_prepare("UPDATE stories SET status = ?1, scheduled_at = 0, pre_schedule_status = 'draft', updated_at = ?2 WHERE id = ?3")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, target)
	_ = sqlite3_bind_int64(up, 2, now_unix())
	_ = sqlite3_bind_int64(up, 3, story_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not cancel schedule."
	sync_story_fts(story_id)
	record_audit(actor_id, "story_unschedule", "story", story_id)
	return ""
}

publish_due_stories :: proc() {
	if !db_ensure() do return
	now := now_unix()
	ids := make([dynamic]i64, 0, 4)
	defer delete(ids)
	owners := make([dynamic]i64, 0, 4)
	defer delete(owners)
	stmt := db_prepare("SELECT id, author_id FROM stories WHERE status = 'scheduled' AND scheduled_at > 0 AND scheduled_at <= ?1 AND deleted_at = 0")
	if stmt != nil {
		_ = sqlite3_bind_int64(stmt, 1, now)
		for sqlite3_step(stmt) == SQLITE_ROW {
			append(&ids, sqlite3_column_int64(stmt, 0))
			append(&owners, sqlite3_column_int64(stmt, 1))
		}
		_ = sqlite3_finalize(stmt)
	}
	for id, i in ids {
		scheduled_at := i64(0)
		if st, ok := get_story(id); ok do scheduled_at = st.scheduled_at
		record_revision(id, owners[i], "before scheduled publish")
		pub_at := scheduled_at > 0 ? scheduled_at : now
		up := db_prepare("UPDATE stories SET status = 'published', published_at = ?1, scheduled_at = 0, pre_schedule_status = 'draft', updated_at = ?2 WHERE id = ?3 AND status = 'scheduled'")
		if up == nil do continue
		_ = sqlite3_bind_int64(up, 1, pub_at)
		_ = sqlite3_bind_int64(up, 2, now)
		_ = sqlite3_bind_int64(up, 3, id)
		if sqlite3_step(up) == SQLITE_DONE {
			sync_story_fts(id)
			record_audit(owners[i], "story_publish", "story", id, "scheduled")
		}
		_ = sqlite3_finalize(up)
	}
}

user_count :: proc() -> int {
	if !db_ensure() do return 0
	stmt := db_prepare("SELECT COUNT(*) FROM users")
	if stmt == nil do return 0
	defer _ = sqlite3_finalize(stmt)
	if sqlite3_step(stmt) == SQLITE_ROW do return int(sqlite3_column_int64(stmt, 0))
	return 0
}

reset_db_connection :: proc() {
	if g_db != nil do _ = sqlite3_close(g_db)
	g_db = nil
	g_db_ready = false
	g_fts_ready = false
	settings_cache_clear()
}

setup_initialize :: proc(cfg: Runtime_Config, admin_username, admin_display, admin_password: string) -> (user_id: i64, err: string) {
	if setup_complete() do return 0, "Setup is already complete."
	name := strings.trim_space(cfg.site_name)
	if len(name) == 0 do return 0, "Site name is required."
	if len(name) > 80 do return 0, "Site name is too long (max 80 characters)."
	backend := strings.to_lower(strings.trim_space(cfg.storage_backend), context.allocator)
	if backend != "filesystem" && backend != "s3" && backend != "qingstor" do return 0, "Choose a storage backend (filesystem, s3 or qingstor)."
	init_cfg := cfg
	init_cfg.site_name = name
	init_cfg.storage_backend = backend
	init_cfg.setup_complete = false
	if len(init_cfg.db) == 0 do init_cfg.db = "muninn.db"
	if len(init_cfg.uploads) == 0 do init_cfg.uploads = "uploads"
	if !save_bootstrap_config(init_cfg) do return 0, "Could not write runtime configuration."
	reset_db_connection()
	if !db_ensure() do return 0, strings.concatenate([]string{"Cannot open database: ", db_last_error()}, context.allocator)
	if !settings_write_from_config(init_cfg, false) do return 0, "Could not write site settings."
	serr := storage_test_current()
	if len(serr) > 0 do return 0, serr
	existing := user_count()
	if existing == 0 {
		uname := strings.trim_space(admin_username)
		display := strings.trim_space(admin_display)
		if len(uname) == 0 do return 0, "Admin username is required."
		if len(admin_password) < PASSWORD_MIN_LENGTH do return 0, "Admin password must be at least 8 characters."
		id, cerr := create_user(uname, display, admin_password)
		if len(cerr) > 0 do return 0, cerr
		user_id = id
	} else {
		user_id = 0
	}
	if !setting_put("setup_complete", "true") do return 0, "Could not finalize runtime configuration."
	return user_id, ""
}

// Initialize schema + site settings without creating a bootstrap admin user.
// Used by migration tooling when the legacy database already contains admin
// accounts that will be imported right afterwards.
setup_initialize_schema :: proc(cfg: Runtime_Config) -> string {
	if setup_complete() do return "Setup is already complete."
	name := strings.trim_space(cfg.site_name)
	if len(name) == 0 do return "Site name is required."
	if len(name) > 80 do return "Site name is too long (max 80 characters)."
	backend := strings.to_lower(strings.trim_space(cfg.storage_backend), context.allocator)
	if backend != "filesystem" && backend != "s3" && backend != "qingstor" do return "Choose a storage backend (filesystem, s3 or qingstor)."
	init_cfg := cfg
	init_cfg.site_name = name
	init_cfg.storage_backend = backend
	init_cfg.setup_complete = false
	if len(init_cfg.db) == 0 do init_cfg.db = "muninn.db"
	if len(init_cfg.uploads) == 0 do init_cfg.uploads = "uploads"
	if !save_bootstrap_config(init_cfg) do return "Could not write runtime configuration."
	reset_db_connection()
	if !db_ensure() do return strings.concatenate([]string{"Cannot open database: ", db_last_error()}, context.allocator)
	if !settings_write_from_config(init_cfg, false) do return "Could not write site settings."
	serr := storage_test_current()
	if len(serr) > 0 do return serr
	if !setting_put("setup_complete", "true") do return "Could not finalize runtime configuration."
	return ""
}

update_site_settings :: proc(actor_id: i64, site_name, base_url, site_tagline, site_description: string, comments_enabled, claps_enabled, analytics_enabled: bool, prefetch_enabled: bool, registration_mode, public_theme: string, locale := "") -> string {
	actor, ok := find_user_by_id(actor_id)
	if !ok || !is_admin_role(actor.role) do return "Only admins can change site settings."
	name := strings.trim_space(site_name)
	if len(name) == 0 do return "Site name is required."
	if len(name) > 80 do return "Site name is too long (max 80 characters)."
	bu := strings.trim_space(base_url)
	if len(bu) > 0 {
		if !strings.has_prefix(bu, "http://") && !strings.has_prefix(bu, "https://") {
			return "Base URL must start with http:// or https://."
		}
		for len(bu) > 0 && bu[len(bu) - 1] == '/' do bu = bu[:len(bu) - 1]
		if len(bu) > 200 do return "Base URL is too long (max 200 characters)."
	}
	tagline := strings.trim_space(site_tagline)
	if len(tagline) > 120 do return "Site tagline is too long (max 120 characters)."
	desc := strings.trim_space(site_description)
	if len(desc) > 400 do return "Site description is too long (max 400 characters)."
	mode := strings.to_lower(strings.trim_space(registration_mode), context.allocator)
	if mode != "open" && mode != "invite" && mode != "closed" do return "Choose a valid registration mode."
	theme_raw := strings.to_lower(strings.trim_space(public_theme), context.allocator)
	if len(theme_raw) == 0 do theme_raw = setting_app("public_theme", runtime_config().public_theme)
	theme_raw = normalize_public_theme(theme_raw)
	if !theme_exists(theme_raw) do return "Choose a valid public theme."
	locale_clean := strings.trim_space(locale)
	if len(locale_clean) > 0 do locale_clean = normalize_locale(locale_clean)
	else do locale_clean = site_locale()
	all_ok := true
	all_ok = setting_put("site_name", name) && all_ok
	all_ok = setting_put("base_url", bu) && all_ok
	all_ok = setting_put("site_tagline", tagline) && all_ok
	all_ok = setting_put("site_description", desc) && all_ok
	all_ok = setting_put("comments_enabled", comments_enabled ? "true" : "false") && all_ok
	all_ok = setting_put("claps_enabled", claps_enabled ? "true" : "false") && all_ok
	all_ok = setting_put("analytics_enabled", analytics_enabled ? "true" : "false") && all_ok
	all_ok = setting_put("prefetch_enabled", prefetch_enabled ? "true" : "false") && all_ok
	all_ok = setting_put("registration_mode", mode) && all_ok
	all_ok = setting_put("public_theme", theme_raw) && all_ok
	all_ok = setting_put("locale", locale_clean) && all_ok
	if !all_ok do return "Could not write site settings."
	record_audit(actor_id, "settings_update", "settings", 0, "site")
	return ""
}

runtime_summary :: proc() -> Runtime_Summary {
	cfg := runtime_config()
	backend := storage_backend()
	if len(backend) == 0 do backend = "filesystem"
	bu := base_url()
	return Runtime_Summary{
		site_name = site_name(),
		base_url = len(bu) > 0 ? bu : "Not set",
		db = db_path(),
		uploads = uploads_dir(),
		session_file = "SQLite sessions table",
		storage_backend = backend,
		max_upload = format_bytes(i64(max_upload_bytes())),
		email_delivery = smtp_summary(),
	}
}

record_audit :: proc(actor_id: i64, action, target_type: string, target_id: i64, detail := "") {
	stmt := db_prepare("INSERT INTO audit_log (actor_id, action, target_type, target_id, detail, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)")
	if stmt == nil do return
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, actor_id)
	stmt_bind_text(stmt, 2, action)
	stmt_bind_text(stmt, 3, target_type)
	_ = sqlite3_bind_int64(stmt, 4, target_id)
	stmt_bind_text(stmt, 5, detail)
	_ = sqlite3_bind_int64(stmt, 6, now_unix())
	_ = sqlite3_step(stmt)
}

list_audit :: proc(limit := 120) -> []Audit_Entry {
	out := make([dynamic]Audit_Entry, 0, 32)
	lim := limit
	if lim <= 0 do lim = 120
	sql := fmt.aprintf("SELECT a.id, a.actor_id, COALESCE(u.display_name, 'System'), a.action, a.target_type, a.target_id, a.detail, a.created_at FROM audit_log a LEFT JOIN users u ON u.id = a.actor_id ORDER BY a.created_at DESC, a.id DESC LIMIT %d", lim)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Audit_Entry{
			id = sqlite3_column_int64(stmt, 0),
			actor_id = sqlite3_column_int64(stmt, 1),
			actor_name = stmt_col_text(stmt, 2),
			action = stmt_col_text(stmt, 3),
			target_type = stmt_col_text(stmt, 4),
			target_id = sqlite3_column_int64(stmt, 5),
			detail = stmt_col_text(stmt, 6),
			created_at = sqlite3_column_int64(stmt, 7),
		})
	}
	return out[:]
}

list_audit_query :: proc(filter: Audit_Filter) -> ([]Audit_Entry, int) {
	out := make([dynamic]Audit_Entry, 0, 32)
	clauses := make([dynamic]string, 0, 8)
	args := make([dynamic]string, 0, 10)
	actor := strings.trim_space(filter.actor)
	if len(actor) > 0 {
		append(&clauses, "u.username = ? COLLATE NOCASE")
		append(&args, actor)
	}
	action := strings.trim_space(filter.action)
	if len(action) > 0 {
		append(&clauses, "a.action = ?")
		append(&args, action)
	}
	target := strings.trim_space(filter.target)
	if len(target) > 0 {
		append(&clauses, "a.target_type = ?")
		append(&args, target)
	}
	q := strings.trim_space(filter.q)
	if len(q) > 0 {
		pat := fmt.tprintf("%%%s%%", q)
		append(&clauses, "(COALESCE(a.detail, '') LIKE ? OR COALESCE(u.display_name, '') LIKE ? OR COALESCE(u.username, '') LIKE ? OR a.target_type LIKE ?)")
		append(&args, pat)
		append(&args, pat)
		append(&args, pat)
		append(&args, pat)
	}
	period := strings.trim_space(filter.period)
	seconds: i64 = 0
	if period == "today" {
		seconds = 24 * 3600
	} else if period == "7d" {
		seconds = 7 * 24 * 3600
	} else if period == "30d" {
		seconds = 30 * 24 * 3600
	}
	if seconds > 0 {
		append(&clauses, "a.created_at >= ?")
		append(&args, fmt.tprintf("%d", now_unix() - seconds))
	}
	if filter.from_ts > 0 {
		append(&clauses, "a.created_at >= ?")
		append(&args, fmt.tprintf("%d", filter.from_ts))
	}
	if filter.to_ts > 0 {
		append(&clauses, "a.created_at <= ?")
		append(&args, fmt.tprintf("%d", filter.to_ts))
	}
	where_sql := "1 = 1"
	if len(clauses) > 0 do where_sql = strings.join(clauses[:], " AND ", context.allocator)
	base := "FROM audit_log a LEFT JOIN users u ON u.id = a.actor_id"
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
	sql := fmt.tprintf("SELECT a.id, a.actor_id, COALESCE(u.display_name, 'System'), a.action, a.target_type, a.target_id, a.detail, a.created_at %s WHERE %s ORDER BY a.created_at DESC, a.id DESC LIMIT %d OFFSET %d", base, where_sql, per_page, offset)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:], total
	defer _ = sqlite3_finalize(stmt)
	for a, i in args do stmt_bind_text(stmt, i32(i + 1), a)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Audit_Entry{
			id = sqlite3_column_int64(stmt, 0),
			actor_id = sqlite3_column_int64(stmt, 1),
			actor_name = stmt_col_text(stmt, 2),
			action = stmt_col_text(stmt, 3),
			target_type = stmt_col_text(stmt, 4),
			target_id = sqlite3_column_int64(stmt, 5),
			detail = stmt_col_text(stmt, 6),
			created_at = sqlite3_column_int64(stmt, 7),
		})
	}
	return out[:], total
}

list_audit_action_values :: proc() -> []string {
	out := make([dynamic]string, 0, 16)
	stmt := db_prepare("SELECT DISTINCT action FROM audit_log ORDER BY action ASC")
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW do append(&out, stmt_col_text(stmt, 0))
	return out[:]
}

list_audit_target_values :: proc() -> []string {
	out := make([dynamic]string, 0, 8)
	stmt := db_prepare("SELECT DISTINCT target_type FROM audit_log ORDER BY target_type ASC")
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW do append(&out, stmt_col_text(stmt, 0))
	return out[:]
}

record_revision :: proc(story_id, editor_id: i64, note := "") {
	st, ok := get_story(story_id)
	if !ok do return
	record_revision_story(st, editor_id, note)
}

record_revision_story :: proc(st: Story, editor_id: i64, note := "") {
	tag_text := tags_input_value(st.tags)
	sig := story_modules_signature(st.id)
	dup := db_prepare("SELECT id, title, subtitle, body, content_json, cover_image, tags FROM story_revisions WHERE story_id = ?1 ORDER BY id DESC LIMIT 1")
	if dup != nil {
		_ = sqlite3_bind_int64(dup, 1, st.id)
		if sqlite3_step(dup) == SQLITE_ROW {
			last_id := sqlite3_column_int64(dup, 0)
			same := stmt_col_text(dup, 1) == st.title && stmt_col_text(dup, 2) == st.subtitle && stmt_col_text(dup, 3) == st.body && stmt_col_text(dup, 4) == st.content_json && stmt_col_text(dup, 5) == st.cover_image && stmt_col_text(dup, 6) == tag_text
			_ = sqlite3_finalize(dup)
			if same && revision_modules_signature(last_id) == sig do return
		} else {
			_ = sqlite3_finalize(dup)
		}
	}
	stmt := db_prepare("INSERT INTO story_revisions (story_id, editor_id, title, subtitle, body, content_json, cover_image, tags, note, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)")
	if stmt == nil do return
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, st.id)
	_ = sqlite3_bind_int64(stmt, 2, editor_id)
	stmt_bind_text(stmt, 3, st.title)
	stmt_bind_text(stmt, 4, st.subtitle)
	stmt_bind_text(stmt, 5, st.body)
	stmt_bind_text(stmt, 6, st.content_json)
	stmt_bind_text(stmt, 7, st.cover_image)
	stmt_bind_text(stmt, 8, tag_text)
	stmt_bind_text(stmt, 9, note)
	_ = sqlite3_bind_int64(stmt, 10, now_unix())
	if sqlite3_step(stmt) == SQLITE_DONE {
		rev_id := sqlite3_last_insert_rowid(g_db)
		snapshot_story_modules_to_revision(st.id, rev_id)
	}
}

list_story_revisions :: proc(story_id: i64) -> []Story_Revision {
	out := make([dynamic]Story_Revision, 0, 8)
	stmt := db_prepare("SELECT r.id, r.story_id, r.editor_id, COALESCE(u.display_name, 'Unknown'), r.title, r.subtitle, r.body, r.cover_image, r.tags, r.note, r.created_at FROM story_revisions r LEFT JOIN users u ON u.id = r.editor_id WHERE r.story_id = ?1 ORDER BY r.created_at DESC, r.id DESC LIMIT 100")
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Story_Revision{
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
		})
	}
	return out[:]
}

restore_revision :: proc(story_id, revision_id, actor_id: i64) -> string {
	st, ok := get_story(story_id)
	if !ok do return "Story not found."
	if !can_edit_story(actor_id, story_id) do return "You can only edit your own stories."
	stmt := db_prepare("SELECT title, subtitle, body, content_json, cover_image, tags FROM story_revisions WHERE id = ?1 AND story_id = ?2")
	if stmt == nil do return "Database error."
	_ = sqlite3_bind_int64(stmt, 1, revision_id)
	_ = sqlite3_bind_int64(stmt, 2, story_id)
	if sqlite3_step(stmt) != SQLITE_ROW {
		_ = sqlite3_finalize(stmt)
		return "Revision not found."
	}
	rtitle := stmt_col_text(stmt, 0)
	rsubtitle := stmt_col_text(stmt, 1)
	rbody := stmt_col_text(stmt, 2)
	rcontent := stmt_col_text(stmt, 3)
	rcover := stmt_col_text(stmt, 4)
	rtags := stmt_col_text(stmt, 5)
	_ = sqlite3_finalize(stmt)
	if len(rcontent) == 0 do rcontent = content_document_from_html(rbody)
	record_revision(story_id, actor_id, "before restore")
	up := db_prepare("UPDATE stories SET title = ?1, subtitle = ?2, body = ?3, content_json = ?4, cover_image = ?5, updated_at = ?6 WHERE id = ?7")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, rtitle)
	stmt_bind_text(up, 2, rsubtitle)
	stmt_bind_text(up, 3, rbody)
	stmt_bind_text(up, 4, rcontent)
	stmt_bind_text(up, 5, rcover)
	_ = sqlite3_bind_int64(up, 6, now_unix())
	_ = sqlite3_bind_int64(up, 7, story_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not restore revision."
	restore_story_modules_from_revision(story_id, revision_id)
	_ = set_story_tags(story_id, actor_id, rtags)
	sync_story_fts(story_id)
	record_audit(actor_id, "revision_restore", "story", story_id, fmt.tprintf("revision #%d", revision_id))
	return ""
}

notify_staff_of_review :: proc(story_id, actor_id: i64, detail: string) {
	stmt := db_prepare("SELECT id FROM users WHERE role IN ('admin', 'editor') AND id != ?1 ORDER BY id ASC")
	if stmt == nil do return
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, actor_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		uid := sqlite3_column_int64(stmt, 0)
		create_notification(uid, actor_id, "editorial", story_id, 0, detail)
	}
}

submit_for_review :: proc(story_id, actor_id: i64) -> string {
	st, ok := get_story(story_id)
	if !ok do return "Story not found."
	if !can_edit_story(actor_id, story_id) do return "You can only edit your own stories."
	if st.status != "draft" do return "Only drafts can be submitted for review."
	if len(strings.trim_space(st.title)) == 0 do return "Add a title before submitting for review."
	if !body_has_content(st.body) do return "Write something before submitting for review."
	up := db_prepare("UPDATE stories SET status = 'review', updated_at = ?1 WHERE id = ?2")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, now_unix())
	_ = sqlite3_bind_int64(up, 2, story_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not submit for review."
	if st.assigned_editor_id > 0 {
		if st.assigned_editor_id != actor_id do create_notification(st.assigned_editor_id, actor_id, "editorial", story_id, 0, "Submitted for review")
	} else {
		notify_staff_of_review(story_id, actor_id, "Submitted for review")
	}
	record_audit(actor_id, "story_submit_review", "story", story_id, st.title)
	return ""
}

approve_story :: proc(story_id, actor_id: i64) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Only editors can approve stories."
	st, ok := get_story(story_id)
	if !ok do return "Story not found."
	if st.status != "review" do return "Story is not awaiting review."
	if len(strings.trim_space(st.title)) == 0 do return "Add a title before publishing."
	if !body_has_content(st.body) do return "Write something before publishing."
	pub := st.published_at
	if pub == 0 do pub = now_unix()
	up := db_prepare("UPDATE stories SET status = 'published', published_at = ?1, updated_at = ?2, scheduled_at = 0, pre_schedule_status = 'draft' WHERE id = ?3")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, pub)
	_ = sqlite3_bind_int64(up, 2, now_unix())
	_ = sqlite3_bind_int64(up, 3, story_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not approve story."
	sync_story_fts(story_id)
	if st.author_id != actor_id do create_notification(st.author_id, actor_id, "editorial", story_id, 0, "Approved and published")
	record_audit(actor_id, "story_approve", "story", story_id, st.title)
	return ""
}

request_changes :: proc(story_id, actor_id: i64) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Only editors can request changes."
	st, ok := get_story(story_id)
	if !ok do return "Story not found."
	if st.status != "review" do return "Story is not awaiting review."
	up := db_prepare("UPDATE stories SET status = 'draft', updated_at = ?1 WHERE id = ?2")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	_ = sqlite3_bind_int64(up, 1, now_unix())
	_ = sqlite3_bind_int64(up, 2, story_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not request changes."
	if st.author_id != actor_id do create_notification(st.author_id, actor_id, "editorial", story_id, 0, "Changes requested")
	record_audit(actor_id, "story_request_changes", "story", story_id, st.title)
	return ""
}
