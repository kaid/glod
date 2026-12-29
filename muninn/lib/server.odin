#+build !js
package app

import "core:c"
import "core:crypto"
import argon2id "core:crypto/argon2id"
import "core:fmt"
import "base:runtime"
import "core:strings"
import "core:time"
import server "huginn:server"
import telemetry "huginn:telemetry"

SQLite3 :: struct {}
SQLite3_Stmt :: struct {}
SQLITE_OK :: c.int(0)
SQLITE_ROW :: c.int(100)
SQLITE_DONE :: c.int(101)
SQLITE_TEXT :: c.int(3)
SQLITE_OPEN_READWRITE :: c.int(0x00000002)
SQLITE_OPEN_CREATE :: c.int(0x00000004)
SQLITE_OPEN_FULLMUTEX :: c.int(0x00010000)

foreign import sqlite "system:sqlite3"

@(default_calling_convention = "c")
foreign sqlite {
	sqlite3_open_v2 :: proc(filename: cstring, ppDb: ^^SQLite3, flags: c.int, zVfs: cstring) -> c.int ---
	sqlite3_close :: proc(db: ^SQLite3) -> c.int ---
	sqlite3_exec :: proc(db: ^SQLite3, sql: cstring, callback: rawptr, arg: rawptr, errmsg: ^cstring) -> c.int ---
	sqlite3_free :: proc(ptr: rawptr) ---
	sqlite3_prepare_v2 :: proc(db: ^SQLite3, sql: cstring, nByte: c.int, ppStmt: ^^SQLite3_Stmt, pzTail: ^cstring) -> c.int ---
	sqlite3_finalize :: proc(stmt: ^SQLite3_Stmt) -> c.int ---
	sqlite3_step :: proc(stmt: ^SQLite3_Stmt) -> c.int ---
	sqlite3_bind_text :: proc(stmt: ^SQLite3_Stmt, idx: c.int, val: cstring, n: c.int, destructor: rawptr) -> c.int ---
	sqlite3_bind_blob :: proc(stmt: ^SQLite3_Stmt, idx: c.int, val: rawptr, n: c.int, destructor: rawptr) -> c.int ---
	sqlite3_column_blob :: proc(stmt: ^SQLite3_Stmt, col: c.int) -> rawptr ---
	sqlite3_bind_int64 :: proc(stmt: ^SQLite3_Stmt, idx: c.int, val: i64) -> c.int ---
	sqlite3_column_text :: proc(stmt: ^SQLite3_Stmt, col: c.int) -> cstring ---
	sqlite3_column_bytes :: proc(stmt: ^SQLite3_Stmt, col: c.int) -> c.int ---
	sqlite3_column_int64 :: proc(stmt: ^SQLite3_Stmt, col: c.int) -> i64 ---
	sqlite3_column_type :: proc(stmt: ^SQLite3_Stmt, col: c.int) -> c.int ---
	sqlite3_changes :: proc(db: ^SQLite3) -> c.int ---
	sqlite3_last_insert_rowid :: proc(db: ^SQLite3) -> i64 ---
	sqlite3_errmsg :: proc(db: ^SQLite3) -> cstring ---
	sqlite3_busy_timeout :: proc(db: ^SQLite3, ms: c.int) -> c.int ---
}

g_db: ^SQLite3
g_db_ready: bool

g_runtime_ready: bool

// Lazy runtime init called from middleware before any session access. Sessions
// are stored in SQLite (sessions table) via Huginn's pluggable session backend.
ensure_runtime :: proc() {
	if g_runtime_ready do return
	runtime_span := telemetry.begin_child_named("app.runtime")
	defer telemetry.span_end(runtime_span)
	g_runtime_ready = true
	server.session_store_set_backend(server.Session_Backend{
		ctx = nil,
		put = session_db_put,
		get = session_db_get,
		revoke = session_db_revoke,
		prune = session_db_prune,
	})
	prune_orphan_uploads(86400)
	ensure_background_worker()
}

parse_positive_int :: proc(s: string) -> i64 {
	v := i64(0)
	if len(s) == 0 do return 0
	for i in 0..<len(s) {
		c := s[i]
		if c < '0' || c > '9' do return 0
		v = v * 10 + i64(c - '0')
	}
	return v
}

// Remove uploaded files older than max_age_seconds that are not referenced by
// any story body or cover_image. Called lazily once per server process.
prune_orphan_uploads :: proc(max_age_seconds := 86400) {
	if !db_ensure() do return
	objs := storage_list()
	if len(objs) == 0 do return

	used := strings.builder_make()
	stmt := db_prepare("SELECT body, cover_image FROM stories")
	if stmt != nil {
		defer _ = sqlite3_finalize(stmt)
		for sqlite3_step(stmt) == SQLITE_ROW {
			strings.write_string(&used, stmt_col_text(stmt, 0))
			strings.write_byte(&used, '\n')
			strings.write_string(&used, stmt_col_text(stmt, 1))
			strings.write_byte(&used, '\n')
		}
	}
	used_text := strings.to_string(used)
	now := time.time_to_unix(time.now())
	for o in objs {
		if o.modified_at <= 0 do continue
		age := now - o.modified_at
		if age < i64(max_age_seconds) do continue
		ref_name := o.name
		if base, _, is_var := is_variant_file(o.name); is_var do ref_name = base
		if strings.contains(used_text, ref_name) do continue
		_ = storage_delete(o.name)
	}
}

db_last_error :: proc() -> string {
	if g_db == nil do return "database unavailable"
	return string(sqlite3_errmsg(g_db))
}

asset_url :: proc(path: string) -> string {
	return server.asset_url(path)
}

db_ensure :: proc() -> bool {
	if g_db_ready do return g_db != nil
	g_db_ready = true
	path := db_path()
	cpath, _ := strings.clone_to_cstring(path, context.allocator)
	rc := sqlite3_open_v2(cpath, &g_db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
	if rc != SQLITE_OK || g_db == nil {
		g_db = nil
		return false
	}
	_ = sqlite3_busy_timeout(g_db, 10000)
	_ = db_exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")
	schema := `
CREATE TABLE IF NOT EXISTS users (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  username TEXT NOT NULL UNIQUE COLLATE NOCASE,
  display_name TEXT NOT NULL,
  bio TEXT NOT NULL DEFAULT '',
  avatar TEXT NOT NULL DEFAULT '',
  role TEXT NOT NULL DEFAULT 'author',
  password_hash TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  email TEXT NOT NULL DEFAULT '',
  email_verified INTEGER NOT NULL DEFAULT 0,
  disabled INTEGER NOT NULL DEFAULT 0,
  notify_email_comments INTEGER NOT NULL DEFAULT 1,
  notify_email_replies INTEGER NOT NULL DEFAULT 1,
  notify_email_mentions INTEGER NOT NULL DEFAULT 1,
  notify_email_editorial INTEGER NOT NULL DEFAULT 1
);
CREATE TABLE IF NOT EXISTS stories (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  author_id INTEGER NOT NULL,
  title TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL DEFAULT '',
  content_json TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'draft',
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  published_at INTEGER NOT NULL DEFAULT 0,
  cover_image TEXT NOT NULL DEFAULT '',
  subtitle TEXT NOT NULL DEFAULT '',
  deleted_at INTEGER NOT NULL DEFAULT 0,
  preview_token TEXT NOT NULL DEFAULT '',
  assigned_editor_id INTEGER NOT NULL DEFAULT 0,
  scheduled_at INTEGER NOT NULL DEFAULT 0,
  pre_schedule_status TEXT NOT NULL DEFAULT 'draft',
  pinned_at INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS tags (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL COLLATE NOCASE,
  slug TEXT NOT NULL UNIQUE,
  description TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS story_tags (
  story_id INTEGER NOT NULL,
  tag_id INTEGER NOT NULL,
  PRIMARY KEY (story_id, tag_id)
);
CREATE TABLE IF NOT EXISTS claps (
  story_id INTEGER NOT NULL,
  user_id INTEGER NOT NULL,
  count INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (story_id, user_id)
);
CREATE TABLE IF NOT EXISTS comments (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  story_id INTEGER NOT NULL,
  author_id INTEGER NOT NULL,
  parent_id INTEGER NOT NULL DEFAULT 0,
  body TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  hidden INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS story_revisions (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  story_id INTEGER NOT NULL,
  editor_id INTEGER NOT NULL DEFAULT 0,
  title TEXT NOT NULL DEFAULT '',
  subtitle TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL DEFAULT '',
  content_json TEXT NOT NULL DEFAULT '',
  cover_image TEXT NOT NULL DEFAULT '',
  tags TEXT NOT NULL DEFAULT '',
  note TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS story_modules (
  id TEXT PRIMARY KEY,
  story_id INTEGER NOT NULL,
  host TEXT NOT NULL DEFAULT 'attachment',
  module_type TEXT NOT NULL,
  schema_version INTEGER NOT NULL DEFAULT 1,
  placement TEXT NOT NULL DEFAULT 'sidebar',
  position INTEGER NOT NULL DEFAULT 0,
  data_json TEXT NOT NULL DEFAULT '{}',
  disabled INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_story_modules_story ON story_modules(story_id, host, placement, position);
CREATE TABLE IF NOT EXISTS story_revision_modules (
  revision_id INTEGER NOT NULL,
  module_id TEXT NOT NULL,
  host TEXT NOT NULL DEFAULT 'attachment',
  module_type TEXT NOT NULL,
  schema_version INTEGER NOT NULL DEFAULT 1,
  placement TEXT NOT NULL DEFAULT 'sidebar',
  position INTEGER NOT NULL DEFAULT 0,
  data_json TEXT NOT NULL DEFAULT '{}',
  disabled INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (revision_id, module_id)
);
CREATE TABLE IF NOT EXISTS audit_log (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  actor_id INTEGER NOT NULL DEFAULT 0,
  action TEXT NOT NULL,
  target_type TEXT NOT NULL DEFAULT '',
  target_id INTEGER NOT NULL DEFAULT 0,
  detail TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_story_revisions_story ON story_revisions(story_id, created_at DESC, id DESC);
CREATE TABLE IF NOT EXISTS schema_migrations (
  version INTEGER PRIMARY KEY,
  applied_at INTEGER NOT NULL
);
CREATE VIRTUAL TABLE IF NOT EXISTS stories_fts USING fts5(
  title, subtitle, body, author, story_id UNINDEXED,
  tokenize='unicode61 remove_diacritics 2'
);
CREATE INDEX IF NOT EXISTS idx_audit_created ON audit_log(created_at DESC, id DESC);
CREATE TABLE IF NOT EXISTS notifications (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id INTEGER NOT NULL,
  actor_id INTEGER NOT NULL,
  kind TEXT NOT NULL DEFAULT 'comment',
  story_id INTEGER NOT NULL DEFAULT 0,
  comment_id INTEGER NOT NULL DEFAULT 0,
  detail TEXT NOT NULL DEFAULT '',
  read_at INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_notifications_user ON notifications(user_id, read_at, created_at DESC, id DESC);
CREATE TABLE IF NOT EXISTS rate_limits (
  key TEXT PRIMARY KEY,
  count INTEGER NOT NULL,
  reset_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS media_meta (
  name TEXT PRIMARY KEY,
  alt TEXT NOT NULL DEFAULT '',
  caption TEXT NOT NULL DEFAULT '',
  uploader_id INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS story_collaborators (
  story_id INTEGER NOT NULL,
  user_id INTEGER NOT NULL,
  role TEXT NOT NULL DEFAULT 'coauthor',
  created_at INTEGER NOT NULL,
  PRIMARY KEY (story_id, user_id)
);
CREATE INDEX IF NOT EXISTS idx_story_collaborators_user ON story_collaborators(user_id, created_at DESC);
CREATE TABLE IF NOT EXISTS story_notes (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  story_id INTEGER NOT NULL,
  author_id INTEGER NOT NULL,
  parent_id INTEGER NOT NULL DEFAULT 0,
  body TEXT NOT NULL,
  resolved INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  resolved_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_story_notes_story ON story_notes(story_id, created_at ASC, id ASC);
CREATE TABLE IF NOT EXISTS comment_reports (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  comment_id INTEGER NOT NULL,
  reporter_id INTEGER NOT NULL,
  reason TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'open',
  created_at INTEGER NOT NULL,
  resolved_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_comment_reports_status ON comment_reports(status, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_comment_reports_comment ON comment_reports(comment_id, status);
CREATE TABLE IF NOT EXISTS bookmarks (
  user_id INTEGER NOT NULL,
  story_id INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, story_id)
);
CREATE INDEX IF NOT EXISTS idx_bookmarks_user ON bookmarks(user_id, created_at DESC, story_id DESC);
CREATE INDEX IF NOT EXISTS idx_comments_story ON comments(story_id, created_at ASC, id ASC);
CREATE INDEX IF NOT EXISTS idx_comments_created ON comments(created_at DESC, id DESC) WHERE hidden = 0;
CREATE INDEX IF NOT EXISTS idx_stories_published ON stories(status, published_at DESC);
CREATE INDEX IF NOT EXISTS idx_stories_author ON stories(author_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_stories_feed ON stories(status, deleted_at, (pinned_at > 0) DESC, pinned_at DESC, published_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_stories_admin_updated ON stories(deleted_at, updated_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_stories_admin_status_updated ON stories(deleted_at, status, updated_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_stories_pinned ON stories(pinned_at DESC, id DESC) WHERE pinned_at > 0;
CREATE INDEX IF NOT EXISTS idx_story_tags_tag ON story_tags(tag_id, story_id);
CREATE TABLE IF NOT EXISTS story_views (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	user_id INTEGER NOT NULL,
	name TEXT NOT NULL,
	href TEXT NOT NULL,
	created_at INTEGER NOT NULL,
	UNIQUE(user_id, name)
);
CREATE INDEX IF NOT EXISTS idx_story_views_user ON story_views(user_id, name);
CREATE TABLE IF NOT EXISTS invites (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	code TEXT NOT NULL UNIQUE,
	email TEXT NOT NULL DEFAULT '',
	note TEXT NOT NULL DEFAULT '',
	created_by INTEGER NOT NULL DEFAULT 0,
	created_at INTEGER NOT NULL,
	used_by INTEGER NOT NULL DEFAULT 0,
	used_at INTEGER NOT NULL DEFAULT 0,
	revoked INTEGER NOT NULL DEFAULT 0,
	token_hash TEXT NOT NULL DEFAULT '',
	expires_at INTEGER NOT NULL DEFAULT 0,
	send_status TEXT NOT NULL DEFAULT 'pending',
	send_error TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS email_outbox (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	kind TEXT NOT NULL DEFAULT 'invite',
	invite_id INTEGER NOT NULL DEFAULT 0,
	to_email TEXT NOT NULL DEFAULT '',
	subject TEXT NOT NULL DEFAULT '',
	body TEXT NOT NULL DEFAULT '',
	invite_url TEXT NOT NULL DEFAULT '',
	status TEXT NOT NULL DEFAULT 'queued',
	attempts INTEGER NOT NULL DEFAULT 0,
	next_attempt_at INTEGER NOT NULL DEFAULT 0,
	last_error TEXT NOT NULL DEFAULT '',
	created_at INTEGER NOT NULL,
	sent_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_email_outbox_due ON email_outbox(status, next_attempt_at, id);
CREATE INDEX IF NOT EXISTS idx_email_outbox_invite ON email_outbox(invite_id, id DESC);
CREATE TABLE IF NOT EXISTS account_tokens (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id INTEGER NOT NULL,
  kind TEXT NOT NULL,
  token_hash TEXT NOT NULL,
  email TEXT NOT NULL DEFAULT '',
  expires_at INTEGER NOT NULL,
  used_at INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_account_tokens_hash ON account_tokens(token_hash);
CREATE INDEX IF NOT EXISTS idx_account_tokens_user ON account_tokens(user_id, kind, id DESC);
CREATE TABLE IF NOT EXISTS settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS sessions (
  id TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_sessions_expires ON sessions(expires_at);
CREATE TABLE IF NOT EXISTS pages (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  author_id INTEGER NOT NULL DEFAULT 0,
  slug TEXT NOT NULL UNIQUE,
  title TEXT NOT NULL DEFAULT '',
  excerpt TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'draft',
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  published_at INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_pages_slug ON pages(slug);
`
	csql, _ := strings.clone_to_cstring(schema, context.allocator)
	errmsg: cstring
	if sqlite3_exec(g_db, csql, nil, nil, &errmsg) != SQLITE_OK {
		if errmsg != nil do sqlite3_free(rawptr(errmsg))
		_ = sqlite3_close(g_db)
		g_db = nil
		return false
	}
	// Lightweight migrations for databases created before newer columns existed.
	alter := "ALTER TABLE stories ADD COLUMN cover_image TEXT NOT NULL DEFAULT ''"
	csql_alter, _ := strings.clone_to_cstring(alter, context.allocator)
	_ = sqlite3_exec(g_db, csql_alter, nil, nil, nil)
	alter_sub := "ALTER TABLE stories ADD COLUMN subtitle TEXT NOT NULL DEFAULT ''"
	csql_alter_sub, _ := strings.clone_to_cstring(alter_sub, context.allocator)
	_ = sqlite3_exec(g_db, csql_alter_sub, nil, nil, nil)
	alter_del := "ALTER TABLE stories ADD COLUMN deleted_at INTEGER NOT NULL DEFAULT 0"
	csql_alter_del, _ := strings.clone_to_cstring(alter_del, context.allocator)
	_ = sqlite3_exec(g_db, csql_alter_del, nil, nil, nil)
	alter_avatar := "ALTER TABLE users ADD COLUMN avatar TEXT NOT NULL DEFAULT ''"
	csql_alter_avatar, _ := strings.clone_to_cstring(alter_avatar, context.allocator)
	_ = sqlite3_exec(g_db, csql_alter_avatar, nil, nil, nil)
	alter_role := "ALTER TABLE users ADD COLUMN role TEXT NOT NULL DEFAULT 'author'"
	csql_alter_role, _ := strings.clone_to_cstring(alter_role, context.allocator)
	_ = sqlite3_exec(g_db, csql_alter_role, nil, nil, nil)
	alter_hidden := "ALTER TABLE comments ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0"
	csql_alter_hidden, _ := strings.clone_to_cstring(alter_hidden, context.allocator)
	_ = sqlite3_exec(g_db, csql_alter_hidden, nil, nil, nil)
	alter_preview := "ALTER TABLE stories ADD COLUMN preview_token TEXT NOT NULL DEFAULT ''"
	csql_alter_preview, _ := strings.clone_to_cstring(alter_preview, context.allocator)
	_ = sqlite3_exec(g_db, csql_alter_preview, nil, nil, nil)
	alter_assigned := "ALTER TABLE stories ADD COLUMN assigned_editor_id INTEGER NOT NULL DEFAULT 0"
	csql_alter_assigned, _ := strings.clone_to_cstring(alter_assigned, context.allocator)
	_ = sqlite3_exec(g_db, csql_alter_assigned, nil, nil, nil)
	alter_scheduled := "ALTER TABLE stories ADD COLUMN scheduled_at INTEGER NOT NULL DEFAULT 0"
	csql_alter_scheduled, _ := strings.clone_to_cstring(alter_scheduled, context.allocator)
	_ = sqlite3_exec(g_db, csql_alter_scheduled, nil, nil, nil)
	alter_pre_status := "ALTER TABLE stories ADD COLUMN pre_schedule_status TEXT NOT NULL DEFAULT 'draft'"
	csql_alter_pre_status, _ := strings.clone_to_cstring(alter_pre_status, context.allocator)
	_ = sqlite3_exec(g_db, csql_alter_pre_status, nil, nil, nil)
	alter_tag_desc := "ALTER TABLE tags ADD COLUMN description TEXT NOT NULL DEFAULT ''"
	csql_alter_tag_desc, _ := strings.clone_to_cstring(alter_tag_desc, context.allocator)
	_ = sqlite3_exec(g_db, csql_alter_tag_desc, nil, nil, nil)
	for alter_sql in ([21]string{
		"ALTER TABLE stories ADD COLUMN content_json TEXT NOT NULL DEFAULT ''",
		"ALTER TABLE story_revisions ADD COLUMN content_json TEXT NOT NULL DEFAULT ''",
		"ALTER TABLE invites ADD COLUMN email TEXT NOT NULL DEFAULT ''",
		"ALTER TABLE invites ADD COLUMN token_hash TEXT NOT NULL DEFAULT ''",
		"ALTER TABLE invites ADD COLUMN expires_at INTEGER NOT NULL DEFAULT 0",
		"ALTER TABLE invites ADD COLUMN send_status TEXT NOT NULL DEFAULT 'pending'",
		"ALTER TABLE invites ADD COLUMN send_error TEXT NOT NULL DEFAULT ''",
		"ALTER TABLE users ADD COLUMN email TEXT NOT NULL DEFAULT ''",
		"ALTER TABLE users ADD COLUMN email_verified INTEGER NOT NULL DEFAULT 0",
		"ALTER TABLE users ADD COLUMN notify_email_comments INTEGER NOT NULL DEFAULT 1",
		"ALTER TABLE users ADD COLUMN notify_email_replies INTEGER NOT NULL DEFAULT 1",
		"ALTER TABLE users ADD COLUMN notify_email_mentions INTEGER NOT NULL DEFAULT 1",
		"ALTER TABLE users ADD COLUMN notify_email_editorial INTEGER NOT NULL DEFAULT 1",
		"ALTER TABLE users ADD COLUMN disabled INTEGER NOT NULL DEFAULT 0",
		"ALTER TABLE notifications ADD COLUMN detail TEXT NOT NULL DEFAULT ''",
		"ALTER TABLE media_meta ADD COLUMN uploader_id INTEGER NOT NULL DEFAULT 0",
		"ALTER TABLE stories ADD COLUMN pinned_at INTEGER NOT NULL DEFAULT 0",
		"ALTER TABLE story_modules ADD COLUMN disabled INTEGER NOT NULL DEFAULT 0",
		"ALTER TABLE story_revision_modules ADD COLUMN disabled INTEGER NOT NULL DEFAULT 0",
		"DROP TABLE IF EXISTS theme_assets",
		"DROP TABLE IF EXISTS themes",
	}) {
		csql_alter_invite, _ := strings.clone_to_cstring(alter_sql, context.allocator)
		_ = sqlite3_exec(g_db, csql_alter_invite, nil, nil, nil)
	}
	csql_email_idx, _ := strings.clone_to_cstring("CREATE UNIQUE INDEX IF NOT EXISTS idx_users_email_unique ON users(email) WHERE email != ''", context.allocator)
	_ = sqlite3_exec(g_db, csql_email_idx, nil, nil, nil)
	csql_theme_rename, _ := strings.clone_to_cstring("UPDATE settings SET value = 'neobrutalism' WHERE key = 'public_theme' AND value IN ('blogware', 'blogware-admin', 'blogware-front', 'neo', 'neo-brutalism', 'neobrutal', '')", context.allocator)
	_ = sqlite3_exec(g_db, csql_theme_rename, nil, nil, nil)
	_ = record_schema_migration(CURRENT_SCHEMA_VERSION)
	settings_seed_defaults_raw()
	if !g_fts_ready {
		g_fts_ready = true
		fc := 0
		if fstmt := db_prepare("SELECT COUNT(*) FROM stories_fts"); fstmt != nil {
			if sqlite3_step(fstmt) == SQLITE_ROW do fc = int(sqlite3_column_int64(fstmt, 0))
			_ = sqlite3_finalize(fstmt)
		}
		sc := 0
		if sstmt := db_prepare("SELECT COUNT(*) FROM stories WHERE deleted_at = 0"); sstmt != nil {
			if sqlite3_step(sstmt) == SQLITE_ROW do sc = int(sqlite3_column_int64(sstmt, 0))
			_ = sqlite3_finalize(sstmt)
		}
		if fc == 0 && sc > 0 do rebuild_fts()
	}
	return true
}

CURRENT_SCHEMA_VERSION :: 25
g_fts_ready: bool

record_schema_migration :: proc(version: int) -> bool {
	stmt := db_prepare("INSERT OR IGNORE INTO schema_migrations (version, applied_at) VALUES (?1, ?2)")
	if stmt == nil do return false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, i64(version))
	_ = sqlite3_bind_int64(stmt, 2, now_unix())
	return sqlite3_step(stmt) == SQLITE_DONE
}

schema_version :: proc() -> int {
	v := 0
	stmt := db_prepare("SELECT COALESCE(MAX(version), 0) FROM schema_migrations")
	if stmt == nil do return 0
	defer _ = sqlite3_finalize(stmt)
	if sqlite3_step(stmt) == SQLITE_ROW do v = int(sqlite3_column_int64(stmt, 0))
	return v
}

db_exec :: proc(sql: string) -> bool {
	if !db_ensure() do return false
	csql, _ := strings.clone_to_cstring(sql, context.allocator)
	errmsg: cstring
	rc := sqlite3_exec(g_db, csql, nil, nil, &errmsg)
	if rc != SQLITE_OK {
		if errmsg != nil do sqlite3_free(rawptr(errmsg))
		return false
	}
	return true
}

db_begin :: proc() -> bool { return db_exec("BEGIN IMMEDIATE") }
db_commit :: proc() -> bool { return db_exec("COMMIT") }
db_rollback :: proc() -> bool { return db_exec("ROLLBACK") }

health_check :: proc() -> (ok: bool, body: string) {
	ok = db_ensure()
	ver := 0
	if ok do ver = schema_version()
	status := ok ? "true" : "false"
	body = strings.concatenate([]string{`{"ok":`, status, `,"db":`, status, `,"schema":`, fmt.tprintf("%d", ver), `,"site":"`, json_escape(site_name()), `"}`}, context.allocator)
	if ok && ver < CURRENT_SCHEMA_VERSION {
		ok = false
		status = "false"
		body = strings.concatenate([]string{`{"ok":false,"db":true,"schema":`, fmt.tprintf("%d", ver), `,"site":"`, json_escape(site_name()), `"}`}, context.allocator)
	}
	return
}

db_prepare :: proc(sql: string) -> ^SQLite3_Stmt {
	if !db_ensure() do return nil
	csql, _ := strings.clone_to_cstring(sql, context.allocator)
	stmt: ^SQLite3_Stmt
	if sqlite3_prepare_v2(g_db, csql, -1, &stmt, nil) != SQLITE_OK do return nil
	return stmt
}

stmt_bind_text :: proc(stmt: ^SQLite3_Stmt, idx: c.int, value: string) {
	if len(value) == 0 {
		_ = sqlite3_bind_text(stmt, idx, "", 0, nil)
		return
	}
	_ = sqlite3_bind_text(stmt, idx, cstring(raw_data(value)), c.int(len(value)), nil)
}

stmt_col_text :: proc(stmt: ^SQLite3_Stmt, col: c.int) -> string {
	ptr := sqlite3_column_text(stmt, col)
	if ptr == nil do return ""
	n := int(sqlite3_column_bytes(stmt, col))
	if n <= 0 do return ""
	raw := ([^]u8)(ptr)[:n]
	return strings.clone(string(raw), context.allocator)
}

now_unix :: proc() -> i64 {
	return time.time_to_unix(time.now())
}

// ---------------------------------------------------------------------------
// Password hashing (Argon2id)
// ---------------------------------------------------------------------------

hex_encode :: proc(data: []u8) -> string {
	consts := "0123456789abcdef"
	out := make([]u8, len(data) * 2)
	for b, i in data {
		out[i * 2] = consts[b >> 4]
		out[i * 2 + 1] = consts[b & 0x0f]
	}
	return string(out)
}

hex_decode :: proc(text: string) -> ([]u8, bool) {
	if len(text) % 2 != 0 do return nil, false
	out := make([]u8, len(text) / 2)
	for i in 0..<len(out) {
		hi := hex_nibble(text[i * 2])
		lo := hex_nibble(text[i * 2 + 1])
		if hi < 0 || lo < 0 do return nil, false
		out[i] = u8(hi * 16 + lo)
	}
	return out, true
}

hex_nibble :: proc(ch: u8) -> int {
	if ch >= '0' && ch <= '9' do return int(ch - '0')
	if ch >= 'a' && ch <= 'f' do return int(ch - 'a') + 10
	if ch >= 'A' && ch <= 'F' do return int(ch - 'A') + 10
	return -1
}

STORY_TITLE_MAX :: 200
STORY_SUBTITLE_MAX :: 300
STORY_BODY_MAX :: 512 * 1024
STORY_COVER_MAX :: 600

story_fields_error :: proc(title, subtitle, body, cover: string) -> string {
	if len(strings.trim_space(title)) > STORY_TITLE_MAX do return "Title is too long (max 200 characters)."
	if len(strings.trim_space(subtitle)) > STORY_SUBTITLE_MAX do return "Subtitle is too long (max 300 characters)."
	if len(body) > STORY_BODY_MAX do return "Story body is too large (max 512 KB)."
	if len(strings.trim_space(cover)) > STORY_COVER_MAX do return "Cover image URL is too long (max 600 characters)."
	return ""
}

PASSWORD_MIN_LENGTH :: 8
ARGON2_MEMORY_KIB :: 19 * 1024
ARGON2_PASSES :: 2
ARGON2_PARALLELISM :: 1
ARGON2_SALT_SIZE :: 16
ARGON2_TAG_SIZE :: 32

constant_time_equal :: proc(a, b: string) -> bool {
	if len(a) != len(b) do return false
	diff: u8
	for i in 0..<len(a) do diff = diff | (a[i] ~ b[i])
	return diff == 0
}

argon2_derive :: proc(password: string, salt: []u8, memory_kib, passes, parallelism, tag_size: int) -> (digest: []u8, ok: bool) {
	if memory_kib < 8 * parallelism || memory_kib > 1024 * 1024 || passes < 1 || passes > 64 || parallelism < 1 || parallelism > 16 || tag_size < 16 || tag_size > 128 do return nil, false
	dst := make([]u8, tag_size)
	params := argon2id.Parameters{memory_size = u32(memory_kib), passes = u32(passes), parallelism = u32(parallelism)}
	err := argon2id.derive(&params, transmute([]u8)password, salt, dst)
	if err != nil {
		delete(dst)
		return nil, false
	}
	return dst, true
}

make_password_record :: proc(password: string) -> string {
	salt: [16]u8
	crypto.rand_bytes(salt[:])
	digest, ok := argon2_derive(password, salt[:], ARGON2_MEMORY_KIB, ARGON2_PASSES, ARGON2_PARALLELISM, ARGON2_TAG_SIZE)
	if !ok do return ""
	defer delete(digest)
	return strings.concatenate([]string{
		"argon2id$", fmt.tprintf("%d", ARGON2_MEMORY_KIB), "$", fmt.tprintf("%d", ARGON2_PASSES), "$",
		fmt.tprintf("%d", ARGON2_PARALLELISM), "$", hex_encode(salt[:]), "$", hex_encode(digest),
	}, context.allocator)
}

verify_password :: proc(password, record: string) -> bool {
	if !strings.has_prefix(record, "argon2id$") do return false
	parts := strings.split(record, "$", context.temp_allocator)
	if len(parts) != 6 do return false
	memory, mok := parse_i64(parts[1])
	passes, pok := parse_i64(parts[2])
	parallelism, parok := parse_i64(parts[3])
	if !mok || !pok || !parok || memory <= 0 || passes <= 0 || parallelism <= 0 do return false
	if memory > 1024 * 1024 || passes > 64 || parallelism > 16 do return false
	salt, sok := hex_decode(parts[4])
	if !sok do return false
	expected, eok := hex_decode(parts[5])
	if !eok || len(expected) < 16 || len(expected) > 128 do return false
	actual, aok := argon2_derive(password, salt, int(memory), int(passes), int(parallelism), len(expected))
	if !aok do return false
	defer delete(actual)
	return constant_time_equal(string(actual), string(expected))
}

password_needs_rehash :: proc(record: string) -> bool {
	if !strings.has_prefix(record, "argon2id$") do return true
	parts := strings.split(record, "$", context.temp_allocator)
	if len(parts) != 6 do return true
	memory, mok := parse_i64(parts[1])
	passes, pok := parse_i64(parts[2])
	parallelism, parok := parse_i64(parts[3])
	return !mok || !pok || !parok || int(memory) != ARGON2_MEMORY_KIB || int(passes) != ARGON2_PASSES || int(parallelism) != ARGON2_PARALLELISM
}
