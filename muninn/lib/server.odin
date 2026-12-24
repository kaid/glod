#+build !js
package app

import "core:c"
import "core:crypto"
import "core:crypto/pbkdf2"
import argon2id "core:crypto/argon2id"
import "core:crypto/hash"
import "core:fmt"
import "core:os"
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:time"
import server "huginn:server"
import stbi "vendor:stb/image"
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
	_ = sqlite3_busy_timeout(g_db, 5000)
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
CREATE INDEX IF NOT EXISTS idx_stories_published ON stories(status, published_at DESC);
CREATE INDEX IF NOT EXISTS idx_stories_author ON stories(author_id, updated_at DESC);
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
CREATE TABLE IF NOT EXISTS user_identities (
  user_id INTEGER NOT NULL,
  provider TEXT NOT NULL,
  subject TEXT NOT NULL,
  profile_json TEXT NOT NULL DEFAULT '{}',
  created_at INTEGER NOT NULL,
  last_used_at INTEGER NOT NULL,
  PRIMARY KEY (provider, subject)
);
CREATE INDEX IF NOT EXISTS idx_user_identities_user ON user_identities(user_id, provider);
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
CREATE TABLE IF NOT EXISTS themes (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  slug TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  version TEXT NOT NULL DEFAULT '0.0.0',
  api INTEGER NOT NULL DEFAULT 1,
  extends TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '',
  manifest TEXT NOT NULL DEFAULT '',
  template_source TEXT NOT NULL DEFAULT '',
  template_hash TEXT NOT NULL DEFAULT '',
  builtin INTEGER NOT NULL DEFAULT 0,
  installed_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS theme_assets (
  theme_id INTEGER NOT NULL,
  path TEXT NOT NULL,
  mime TEXT NOT NULL DEFAULT 'application/octet-stream',
  content BLOB NOT NULL,
  sha256 TEXT NOT NULL DEFAULT '',
  size INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (theme_id, path)
);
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
	for alter_sql in ([16]string{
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
		"ALTER TABLE notifications ADD COLUMN detail TEXT NOT NULL DEFAULT ''",
		"ALTER TABLE media_meta ADD COLUMN uploader_id INTEGER NOT NULL DEFAULT 0",
		"ALTER TABLE stories ADD COLUMN pinned_at INTEGER NOT NULL DEFAULT 0",
	}) {
		csql_alter_invite, _ := strings.clone_to_cstring(alter_sql, context.allocator)
		_ = sqlite3_exec(g_db, csql_alter_invite, nil, nil, nil)
	}
	csql_email_idx, _ := strings.clone_to_cstring("CREATE UNIQUE INDEX IF NOT EXISTS idx_users_email_unique ON users(email) WHERE email != ''", context.allocator)
	_ = sqlite3_exec(g_db, csql_email_idx, nil, nil, nil)
	csql_theme_rename, _ := strings.clone_to_cstring("UPDATE settings SET value = 'neobrutalism' WHERE key = 'public_theme' AND value IN ('blogware', 'blogware-admin', 'blogware-front', 'neo', 'neo-brutalism', 'neobrutal', '')", context.allocator)
	_ = sqlite3_exec(g_db, csql_theme_rename, nil, nil, nil)
	_ = record_schema_migration(CURRENT_SCHEMA_VERSION)
	settings_seed_legacy_raw()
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
// Password hashing (PBKDF2-HMAC-SHA256)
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
PASSWORD_ITERATIONS :: 600_000
ARGON2_MEMORY_KIB :: 19 * 1024
ARGON2_PASSES :: 2
ARGON2_PARALLELISM :: 1
ARGON2_SALT_SIZE :: 16
ARGON2_TAG_SIZE :: 32

hash_password_iter :: proc(password: string, salt: []u8, iterations: int) -> string {
	key: [32]u8
	pbkdf2.derive(.SHA256, transmute([]u8)password, salt, u32(iterations), key[:])
	return hex_encode(key[:])
}

hash_password :: proc(password: string, salt: []u8) -> string {
	return hash_password_iter(password, salt, PASSWORD_ITERATIONS)
}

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
	if strings.has_prefix(record, "argon2id$") {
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
	if strings.has_prefix(record, "pbkdf2-sha256$") {
		parts := strings.split(record, "$", context.temp_allocator)
		if len(parts) != 4 do return false
		iters, iok := parse_i64(parts[1])
		if !iok || iters <= 0 || iters > 10_000_000 do return false
		salt, sok := hex_decode(parts[2])
		if !sok do return false
		actual := hash_password_iter(password, salt, int(iters))
		return constant_time_equal(actual, parts[3])
	}
	// Legacy salt:digest records (60k PBKDF2 iterations).
	colon := strings.index_byte(record, ':')
	if colon <= 0 do return false
	salt, sok := hex_decode(record[:colon])
	if !sok do return false
	expected := record[colon + 1:]
	actual := hash_password_iter(password, salt, 60_000)
	return constant_time_equal(actual, expected)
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

// ---------------------------------------------------------------------------
// Domain types + queries
// ---------------------------------------------------------------------------

@(private="file")
telemetry_annotate_id :: proc(key: string, id: i64) {
	if id <= 0 || !telemetry.trace_active() do return
	telemetry.append_trace_context(fmt.tprintf("%s=%d", key, id))
}

find_user_by_id :: proc(id: i64) -> (u: User, ok: bool) {
	span := telemetry.begin_child_named("db.user")
	defer telemetry.span_end(span)
	if id <= 0 do return {}, false
	telemetry_annotate_id("user", id)
	stmt := db_prepare("SELECT id, username, display_name, bio, created_at, avatar, role, email, email_verified FROM users WHERE id = ?1")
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
	}, true
}

find_user_by_username :: proc(username: string) -> (u: User, ok: bool) {
	if len(username) == 0 do return {}, false
	stmt := db_prepare("SELECT id, username, display_name, bio, created_at, avatar, role, email, email_verified FROM users WHERE username = ?1 COLLATE NOCASE")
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
	}, true
}

find_user_by_email :: proc(email: string) -> (u: User, ok: bool) {
	addr := strings.to_lower(strings.trim_space(email), context.allocator)
	if len(addr) == 0 do return {}, false
	stmt := db_prepare("SELECT id, username, display_name, bio, created_at, avatar, role, email, email_verified FROM users WHERE email = ?1 COLLATE NOCASE")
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
	record := stmt_col_text(stmt, 7)
	legacy_verifier := ""
	verified := verify_password(password, record)
	if !verified {
		if legacy_ok, verifier_id := legacy_verify_password(record, password); legacy_ok {
			verified = true
			legacy_verifier = verifier_id
		}
	}
	if !verified do return {}, false
	user_id_for_rehash := sqlite3_column_int64(stmt, 0)
	if password_needs_rehash(record) {
		if up := db_prepare("UPDATE users SET password_hash = ?1 WHERE id = ?2"); up != nil {
			stmt_bind_text(up, 1, make_password_record(password))
			_ = sqlite3_bind_int64(up, 2, user_id_for_rehash)
			_ = sqlite3_step(up)
			_ = sqlite3_finalize(up)
		}
		if len(legacy_verifier) > 0 do record_audit(user_id_for_rehash, "password_upgrade", "user", user_id_for_rehash, legacy_verifier)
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
	}, true
}

STORY_SELECT :: `SELECT s.id, s.author_id, s.title, s.body, s.status, s.created_at, s.updated_at, s.published_at, s.cover_image, s.subtitle, u.username, u.display_name, s.preview_token, s.assigned_editor_id, s.scheduled_at, s.pre_schedule_status, s.pinned_at, s.content_json FROM stories s JOIN users u ON u.id = s.author_id `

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
	lim := limit
	if lim <= 0 do lim = 5
	out := make([dynamic]Story, 0, lim)
	sql := strings.concatenate([]string{STORY_SELECT, "WHERE s.status = 'published' AND s.deleted_at = 0 AND s.pinned_at > 0 ORDER BY s.pinned_at DESC, s.id DESC LIMIT ?1"}, context.allocator)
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

sync_story_fts :: proc(story_id: i64) {
	del := db_prepare("DELETE FROM stories_fts WHERE story_id = ?1")
	if del != nil {
		stmt_bind_text(del, 1, i64_string(story_id))
		_ = sqlite3_step(del)
		_ = sqlite3_finalize(del)
	}
	st, ok := get_story(story_id)
	if !ok do return
	if _, _, deleted, mok := story_meta(story_id); !mok || deleted do return
	text_body := st.body
	if looks_like_html(text_body) do text_body = strip_html_tags(text_body)
	author := strings.concatenate([]string{st.author_username, " ", st.author_name}, context.allocator)
	ins := db_prepare("INSERT INTO stories_fts (title, subtitle, body, author, story_id) VALUES (?1, ?2, ?3, ?4, ?5)")
	if ins == nil do return
	defer _ = sqlite3_finalize(ins)
	stmt_bind_text(ins, 1, st.title)
	stmt_bind_text(ins, 2, st.subtitle)
	stmt_bind_text(ins, 3, text_body)
	stmt_bind_text(ins, 4, author)
	stmt_bind_text(ins, 5, i64_string(story_id))
	_ = sqlite3_step(ins)
}

rebuild_fts :: proc() {
	_ = db_exec("DELETE FROM stories_fts")
	ids := make([dynamic]i64, 0, 16)
	stmt := db_prepare("SELECT id FROM stories WHERE deleted_at = 0")
	if stmt != nil {
		for sqlite3_step(stmt) == SQLITE_ROW do append(&ids, sqlite3_column_int64(stmt, 0))
		_ = sqlite3_finalize(stmt)
	}
	for id in ids do sync_story_fts(id)
}

sync_author_fts :: proc(author_id: i64) {
	ids := make([dynamic]i64, 0, 8)
	stmt := db_prepare("SELECT id FROM stories WHERE author_id = ?1 AND deleted_at = 0")
	if stmt != nil {
		_ = sqlite3_bind_int64(stmt, 1, author_id)
		for sqlite3_step(stmt) == SQLITE_ROW do append(&ids, sqlite3_column_int64(stmt, 0))
		_ = sqlite3_finalize(stmt)
	}
	for id in ids do sync_story_fts(id)
}

// Build a safe FTS5 MATCH expression from user input: each token is quoted
// (so FTS operators cannot error) and treated as a prefix match, ANDed together.
fts_match_query :: proc(raw: string) -> string {
	b := strings.builder_make()
	has_term := false
	start := -1
	flush_token :: proc(tok: string, out: ^strings.Builder, has: ^bool) {
		clean := strings.builder_make()
		word := false
		for i in 0..<len(tok) {
			ch := tok[i]
			if ch == '"' do continue
			if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch >= 128 do word = true
			strings.write_byte(&clean, ch)
		}
		if !word || strings.builder_len(clean) == 0 do return
		if has^ do strings.write_byte(out, ' ')
		strings.write_byte(out, '"')
		strings.write_string(out, strings.to_string(clean))
		strings.write_string(out, "\"*")
		has^ = true
	}
	for i := 0; i <= len(raw); i += 1 {
		sep := i == len(raw) || raw[i] == ' ' || raw[i] == '\t' || raw[i] == '\n' || raw[i] == '\r'
		if !sep {
			if start < 0 do start = i
			continue
		}
		if start >= 0 {
			flush_token(raw[start:i], &b, &has_term)
			start = -1
		}
	}
	if !has_term do return ""
	return strings.to_string(b)
}

// Feed query with optional tag filter, full-text LIKE search and pagination.
feed_query :: proc(page := 1, page_size := 8, tag_slug := "", query := "", author := "", sort := "") -> (out: []Story, total: int, effective_page: int) {
	span := telemetry.begin_child_named("db.feed_query")
	defer telemetry.span_end(span)
	psize := page_size
	if psize <= 0 do psize = 8
	p := page
	if p < 1 do p = 1
	where_b := strings.builder_make()
	strings.write_string(&where_b, " WHERE s.status = 'published' AND s.deleted_at = 0")
	binds := make([dynamic]string, 0, 6)
	tag_trim := strings.trim_space(tag_slug)
	q_trim := strings.trim_space(query)
	author_trim := strings.trim_space(author)
	if len(tag_trim) > 0 {
		strings.write_string(&where_b, " AND EXISTS (SELECT 1 FROM story_tags st JOIN tags t ON t.id = st.tag_id WHERE st.story_id = s.id AND t.slug = ?)")
		append(&binds, tag_trim)
	}
	if len(author_trim) > 0 {
		strings.write_string(&where_b, " AND u.username = ? COLLATE NOCASE")
		append(&binds, author_trim)
	}
	fts_match := ""
	if len(q_trim) > 0 {
		fts_match = fts_match_query(q_trim)
		if len(fts_match) > 0 {
			strings.write_string(&where_b, " AND s.id IN (SELECT CAST(story_id AS INTEGER) FROM stories_fts WHERE stories_fts MATCH ?)")
			append(&binds, fts_match)
		} else {
			strings.write_string(&where_b, " AND (s.title LIKE ? OR s.subtitle LIKE ? OR s.body LIKE ? OR u.display_name LIKE ?)")
			pat := strings.concatenate([]string{"%", q_trim, "%"}, context.allocator)
			append(&binds, pat)
			append(&binds, pat)
			append(&binds, pat)
			append(&binds, pat)
		}
	}
	where_sql := strings.to_string(where_b)

	count_stmt := db_prepare(strings.concatenate([]string{"SELECT COUNT(*) FROM stories s JOIN users u ON u.id = s.author_id", where_sql}, context.allocator))
	if count_stmt == nil do return nil, 0, 1
	defer _ = sqlite3_finalize(count_stmt)
	for b, i in binds {
		stmt_bind_text(count_stmt, c.int(i + 1), b)
	}
	if sqlite3_step(count_stmt) == SQLITE_ROW do total = int(sqlite3_column_int64(count_stmt, 0))
	pages := (total + psize - 1) / psize
	if pages < 1 do pages = 1
	if p > pages do p = pages
	effective_page = p
	offset := (p - 1) * psize

	order_sql := " ORDER BY (s.pinned_at > 0) DESC, s.pinned_at DESC, s.published_at DESC, s.id DESC"
	if strings.equal_fold(strings.trim_space(sort), "popular") {
		order_sql = " ORDER BY (s.pinned_at > 0) DESC, s.pinned_at DESC, (SELECT COALESCE(SUM(count), 0) FROM claps WHERE story_id = s.id) DESC, s.published_at DESC, s.id DESC"
	}
	data_sql := strings.concatenate([]string{STORY_SELECT, where_sql, order_sql, " LIMIT ? OFFSET ?"}, context.allocator)
	stmt := db_prepare(data_sql)
	if stmt == nil do return nil, total, effective_page
	defer _ = sqlite3_finalize(stmt)
	for b, i in binds {
		stmt_bind_text(stmt, c.int(i + 1), b)
	}
	next_idx := len(binds) + 1
	_ = sqlite3_bind_int64(stmt, c.int(next_idx), i64(psize))
	_ = sqlite3_bind_int64(stmt, c.int(next_idx + 1), i64(offset))
	dyn := make([dynamic]Story, 0, psize)
	for sqlite3_step(stmt) == SQLITE_ROW {
		st := story_from_row(stmt)
		attach_story_tags(&st)
		if len(fts_match) > 0 {
			title_text := st.title
			if len(title_text) == 0 do title_text = "Untitled"
			ex_text := st.subtitle
			if len(ex_text) == 0 do ex_text = excerpt(st.body, 170)
			st.title_html = html_escape_text(title_text)
			st.excerpt_html = html_escape_text(ex_text)
			hstmt := db_prepare("SELECT highlight(stories_fts, 0, char(1), char(2)), highlight(stories_fts, 1, char(1), char(2)), snippet(stories_fts, 2, char(1), char(2), '…', 18) FROM stories_fts WHERE story_id = ?1 AND stories_fts MATCH ?2 LIMIT 1")
			if hstmt != nil {
				stmt_bind_text(hstmt, 1, i64_string(st.id))
				stmt_bind_text(hstmt, 2, fts_match)
				if sqlite3_step(hstmt) == SQLITE_ROW {
					ht := stmt_col_text(hstmt, 0)
					hs := stmt_col_text(hstmt, 1)
					hb := stmt_col_text(hstmt, 2)
					if len(ht) > 0 do st.title_html = highlight_to_html(ht)
					if len(st.subtitle) > 0 && strings.contains(hs, "\x01") {
						st.excerpt_html = highlight_to_html(hs)
					} else if len(hb) > 0 {
						st.excerpt_html = highlight_to_html(hb)
					} else if len(st.subtitle) > 0 {
						st.excerpt_html = highlight_to_html(hs)
					}
				}
				_ = sqlite3_finalize(hstmt)
			}
		}
		append(&dyn, st)
	}
	return dyn[:], total, effective_page
}

list_published :: proc(limit := 30) -> []Story {
	stories, _, _ := feed_query(1, limit, "", "")
	return stories
}

list_published_by_author :: proc(author_id: i64) -> []Story {
	out := make([dynamic]Story, 0, 4)
	sql := strings.concatenate([]string{STORY_SELECT, "WHERE s.status = 'published' AND s.deleted_at = 0 AND (s.author_id = ?1 OR EXISTS (SELECT 1 FROM story_collaborators sc WHERE sc.story_id = s.id AND sc.user_id = ?1)) ORDER BY s.published_at DESC, s.id DESC"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, author_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		st := story_from_row(stmt)
		attach_story_tags(&st)
		append(&out, st)
	}
	return out[:]
}

list_stories_by_author :: proc(author_id: i64) -> []Story {
	return list_stories_filtered(author_id, "all")
}

// filter: "all" | "drafts" | "published" | "trash"
story_filter_where :: proc(filter: string) -> (clause: string, ok: bool) {
	parts := strings.split(filter, ",", context.temp_allocator)
	want_trash := false
	statuses := make([dynamic]string, 0, 4, context.temp_allocator)
	add_status :: proc(statuses: ^[dynamic]string, value: string) {
		for x in statuses^ do if x == value do return
		append(statuses, value)
	}
	for part in parts {
		t := strings.to_lower(strings.trim_space(part), context.temp_allocator)
		switch t {
		case "", "all":
			continue
		case "drafts", "draft":
			add_status(&statuses, "draft")
		case "published", "published_stories":
			add_status(&statuses, "published")
		case "review":
			add_status(&statuses, "review")
		case "scheduled":
			add_status(&statuses, "scheduled")
		case "trash", "deleted":
			want_trash = true
		}
	}
	if want_trash {
		return " AND s.deleted_at > 0", true
	}
	if len(statuses) == 0 do return " AND s.deleted_at = 0", true
	b := strings.builder_make()
	strings.write_string(&b, " AND s.deleted_at = 0 AND s.status IN (")
	for st, i in statuses {
		if i > 0 do strings.write_string(&b, ", ")
		strings.write_byte(&b, '\'')
		strings.write_string(&b, st)
		strings.write_byte(&b, '\'')
	}
	strings.write_byte(&b, ')')
	return strings.to_string(b), true
}

list_stories_filtered :: proc(author_id: i64, filter := "all") -> []Story {
	out := make([dynamic]Story, 0, 8)
	clause, _ := story_filter_where(filter)
	sql := strings.concatenate([]string{STORY_SELECT, "WHERE (s.author_id = ?1 OR EXISTS (SELECT 1 FROM story_collaborators sc WHERE sc.story_id = s.id AND sc.user_id = ?1))", clause, " ORDER BY s.updated_at DESC, s.id DESC"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, author_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		st := story_from_row(stmt)
		attach_story_tags(&st)
		append(&out, st)
	}
	return out[:]
}

list_my_stories_query :: proc(author_id: i64, filter: My_Story_Filter) -> ([]Story, int) {
	out := make([dynamic]Story, 0, 16)
	filter_clause, _ := story_filter_where(filter.filter)
	clauses := make([dynamic]string, 0, 6)
	args := make([dynamic]string, 0, 6)
	if len(strings.trim_space(filter.q)) > 0 {
		pat := fmt.tprintf("%%%s%%", strings.trim_space(filter.q))
		idx := len(args) + 2
		append(&clauses, fmt.tprintf("(s.title LIKE ?%d OR s.subtitle LIKE ?%d OR s.body LIKE ?%d)", idx, idx, idx))
		append(&args, pat)
	}
	if len(strings.trim_space(filter.tag)) > 0 {
		_, slug := normalize_tag(filter.tag)
		if len(slug) > 0 {
			idx := len(args) + 2
			append(&clauses, fmt.tprintf("EXISTS (SELECT 1 FROM story_tags st JOIN tags t ON t.id = st.tag_id WHERE st.story_id = s.id AND t.slug = ?%d)", idx))
			append(&args, slug)
		}
	}
	extra := ""
	if len(clauses) > 0 do extra = strings.concatenate([]string{" AND ", strings.join(clauses[:], " AND ", context.allocator)}, context.allocator)
	base_where := fmt.tprintf("WHERE (s.author_id = ?1 OR EXISTS (SELECT 1 FROM story_collaborators sc WHERE sc.story_id = s.id AND sc.user_id = ?1))%s%s", filter_clause, extra)
	total := 0
	count_sql := fmt.tprintf("SELECT COUNT(*) FROM stories s %s", base_where)
	cstmt := db_prepare(count_sql)
	if cstmt != nil {
		_ = sqlite3_bind_int64(cstmt, 1, author_id)
		for a, i in args do stmt_bind_text(cstmt, i32(i + 2), a)
		if sqlite3_step(cstmt) == SQLITE_ROW do total = int(sqlite3_column_int64(cstmt, 0))
		_ = sqlite3_finalize(cstmt)
	}
	page := filter.page
	if page < 1 do page = 1
	per_page := filter.per_page
	if per_page <= 0 do per_page = 20
	if per_page > 100 do per_page = 100
	offset := (page - 1) * per_page
	order := "ORDER BY s.updated_at DESC, s.id DESC"
	switch strings.trim_space(filter.sort) {
	case "newest": order = "ORDER BY s.created_at DESC, s.id DESC"
	case "title": order = "ORDER BY s.title COLLATE NOCASE ASC, s.id DESC"
	}
	sql := fmt.tprintf("%s%s %s LIMIT %d OFFSET %d", STORY_SELECT, base_where, order, per_page, offset)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:], total
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, author_id)
	for a, i in args do stmt_bind_text(stmt, i32(i + 2), a)
	for sqlite3_step(stmt) == SQLITE_ROW {
		st := story_from_row(stmt)
		attach_story_tags(&st)
		append(&out, st)
	}
	return out[:], total
}

admin_story_counts :: proc() -> (all, drafts, review, scheduled, published: int) {
	stmt := db_prepare(`SELECT
		COALESCE(SUM(CASE WHEN deleted_at = 0 THEN 1 ELSE 0 END), 0),
		COALESCE(SUM(CASE WHEN deleted_at = 0 AND status = 'draft' THEN 1 ELSE 0 END), 0),
		COALESCE(SUM(CASE WHEN deleted_at = 0 AND status = 'review' THEN 1 ELSE 0 END), 0),
		COALESCE(SUM(CASE WHEN deleted_at = 0 AND status = 'scheduled' THEN 1 ELSE 0 END), 0),
		COALESCE(SUM(CASE WHEN deleted_at = 0 AND status = 'published' THEN 1 ELSE 0 END), 0)
		FROM stories`)
	if stmt == nil do return 0, 0, 0, 0, 0
	defer _ = sqlite3_finalize(stmt)
	if sqlite3_step(stmt) == SQLITE_ROW {
		return int(sqlite3_column_int64(stmt, 0)),
			int(sqlite3_column_int64(stmt, 1)),
			int(sqlite3_column_int64(stmt, 2)),
			int(sqlite3_column_int64(stmt, 3)),
			int(sqlite3_column_int64(stmt, 4))
	}
	return 0, 0, 0, 0, 0
}

story_counts :: proc(author_id: i64) -> (all, drafts, review, scheduled, published, trash: int) {
	stmt := db_prepare(`SELECT
		SUM(CASE WHEN deleted_at = 0 THEN 1 ELSE 0 END),
		SUM(CASE WHEN deleted_at = 0 AND status = 'draft' THEN 1 ELSE 0 END),
		SUM(CASE WHEN deleted_at = 0 AND status = 'review' THEN 1 ELSE 0 END),
		SUM(CASE WHEN deleted_at = 0 AND status = 'scheduled' THEN 1 ELSE 0 END),
		SUM(CASE WHEN deleted_at = 0 AND status = 'published' THEN 1 ELSE 0 END),
		SUM(CASE WHEN deleted_at > 0 THEN 1 ELSE 0 END)
		FROM stories WHERE (author_id = ?1 OR EXISTS (SELECT 1 FROM story_collaborators sc WHERE sc.story_id = stories.id AND sc.user_id = ?1))`)
	if stmt == nil do return 0, 0, 0, 0, 0, 0
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, author_id)
	if sqlite3_step(stmt) == SQLITE_ROW {
		return int(sqlite3_column_int64(stmt, 0)),
			int(sqlite3_column_int64(stmt, 1)),
			int(sqlite3_column_int64(stmt, 2)),
			int(sqlite3_column_int64(stmt, 3)),
			int(sqlite3_column_int64(stmt, 4)),
			int(sqlite3_column_int64(stmt, 5))
	}
	return 0, 0, 0, 0, 0, 0
}

story_meta :: proc(id: i64) -> (author_id: i64, status: string, deleted: bool, ok: bool) {
	if id <= 0 do return 0, "", false, false
	stmt := db_prepare("SELECT author_id, status, deleted_at FROM stories WHERE id = ?1")
	if stmt == nil do return 0, "", false, false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, id)
	if sqlite3_step(stmt) != SQLITE_ROW do return 0, "", false, false
	return sqlite3_column_int64(stmt, 0), stmt_col_text(stmt, 1), sqlite3_column_int64(stmt, 2) > 0, true
}

trash_story :: proc(id, author_id: i64) -> string {
	owner, status, deleted, ok := story_meta(id)
	if !ok do return "Story not found."
	if !can_edit_story(author_id, id) do return "You can only edit your own stories."
	if deleted do return "Story is already in trash."
	if status == "published" do return "Unpublish the story before moving it to trash."
	stmt := db_prepare("UPDATE stories SET deleted_at = ?1, updated_at = ?1, scheduled_at = 0, pre_schedule_status = 'draft' WHERE id = ?2 AND deleted_at = 0")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	now := now_unix()
	_ = sqlite3_bind_int64(stmt, 1, now)
	_ = sqlite3_bind_int64(stmt, 2, id)
	_ = sqlite3_bind_int64(stmt, 3, author_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not move story to trash."
	if sqlite3_changes(g_db) == 0 do return "Story not found."
	sync_story_fts(id)
	record_audit(author_id, "story_trash", "story", id)
	return ""
}

restore_story :: proc(id, author_id: i64) -> string {
	owner, _, deleted, ok := story_meta(id)
	if !ok do return "Story not found."
	if !can_edit_story(author_id, id) do return "You can only restore your own stories."
	if !deleted do return "Story is not in trash."
	stmt := db_prepare("UPDATE stories SET deleted_at = 0, updated_at = ?1 WHERE id = ?2 AND deleted_at > 0")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, now_unix())
	_ = sqlite3_bind_int64(stmt, 2, id)
	_ = sqlite3_bind_int64(stmt, 3, author_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not restore story."
	if sqlite3_changes(g_db) == 0 do return "Story not found."
	sync_story_fts(id)
	record_audit(author_id, "story_restore", "story", id)
	return ""
}

purge_story :: proc(id, author_id: i64) -> string {
	owner, _, deleted, ok := story_meta(id)
	if !ok do return "Story not found."
	if !can_edit_story(author_id, id) do return "You can only delete your own stories."
	if !deleted do return "Move the story to trash before deleting it forever."
	if !db_begin() do return "Database error."
	del_tags := db_prepare("DELETE FROM story_tags WHERE story_id = ?1")
	if del_tags != nil {
		_ = sqlite3_bind_int64(del_tags, 1, id)
		_ = sqlite3_step(del_tags)
		_ = sqlite3_finalize(del_tags)
	}
	del_claps := db_prepare("DELETE FROM claps WHERE story_id = ?1")
	if del_claps != nil {
		_ = sqlite3_bind_int64(del_claps, 1, id)
		_ = sqlite3_step(del_claps)
		_ = sqlite3_finalize(del_claps)
	}
	del_comments := db_prepare("DELETE FROM comments WHERE story_id = ?1")
	if del_comments != nil {
		_ = sqlite3_bind_int64(del_comments, 1, id)
		_ = sqlite3_step(del_comments)
		_ = sqlite3_finalize(del_comments)
	}
	stmt := db_prepare("DELETE FROM stories WHERE id = ?1")
	if stmt == nil {
		_ = db_rollback()
		return "Database error."
	}
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, id)
	_ = sqlite3_bind_int64(stmt, 2, author_id)
	if sqlite3_step(stmt) != SQLITE_DONE {
		_ = db_rollback()
		return "Could not delete story."
	}
	del_fts := db_prepare("DELETE FROM stories_fts WHERE story_id = ?1")
	if del_fts != nil {
		stmt_bind_text(del_fts, 1, i64_string(id))
		_ = sqlite3_step(del_fts)
		_ = sqlite3_finalize(del_fts)
	}
	_ = db_commit()
	record_audit(author_id, "story_purge", "story", id)
	return ""
}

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

list_users :: proc() -> []User {
	out := make([dynamic]User, 0, 16)
	stmt := db_prepare("SELECT id, username, display_name, bio, created_at, avatar, role, email, email_verified FROM users ORDER BY created_at ASC, id ASC")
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

set_user_role :: proc(actor_id, target_id: i64, role: string) -> string {
	actor, ok := find_user_by_id(actor_id)
	if !ok || !is_admin_role(actor.role) do return "Only admins can change roles."
	if role != "admin" && role != "editor" && role != "author" do return "Invalid role."
	target, tok := find_user_by_id(target_id)
	if !tok do return "User not found."
	if target.role == "admin" && role != "admin" {
		stmt := db_prepare("SELECT COUNT(*) FROM users WHERE role = 'admin'")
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

list_all_stories_query :: proc(filter: Admin_Story_Filter) -> []Story {
	out := make([dynamic]Story, 0, 16)
	clauses := make([dynamic]string, 0, 8)
	args := make([dynamic]string, 0, 8)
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
	order := "ORDER BY s.updated_at DESC, s.id DESC"
	switch strings.trim_space(filter.sort) {
	case "newest": order = "ORDER BY s.created_at DESC, s.id DESC"
	case "oldest": order = "ORDER BY s.created_at ASC, s.id ASC"
	case "title": order = "ORDER BY s.title COLLATE NOCASE ASC, s.id DESC"
	}
	where_sql := strings.join(clauses[:], " AND ", context.allocator)
	sql := fmt.tprintf("%sWHERE %s %s LIMIT 200", STORY_SELECT, where_sql, order)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for a, i in args do stmt_bind_text(stmt, i32(i + 1), a)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, story_from_row(stmt))
	}
	delete(clauses)
	delete(args)
	return out[:]
}

list_all_stories_filtered :: proc(status: string) -> []Story {
	return list_all_stories_query(Admin_Story_Filter{status = status})
}

list_all_stories :: proc() -> []Story {
	return list_all_stories_filtered("")
}

list_story_views :: proc(user_id: i64) -> []Story_View {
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

list_tags_with_counts :: proc() -> []Tag_Info {
	out := make([dynamic]Tag_Info, 0, 8)
	stmt := db_prepare(`SELECT t.name, t.slug, t.description, COUNT(st.story_id) AS cnt
		FROM tags t JOIN story_tags st ON st.tag_id = t.id JOIN stories s ON s.id = st.story_id
		WHERE s.status = 'published' AND s.deleted_at = 0
		GROUP BY t.id ORDER BY cnt DESC, t.name COLLATE NOCASE ASC LIMIT 24`)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Tag_Info{
			name = stmt_col_text(stmt, 0),
			slug = stmt_col_text(stmt, 1),
			description = stmt_col_text(stmt, 2),
			count = int(sqlite3_column_int64(stmt, 3)),
		})
	}
	return out[:]
}

list_public_tags :: proc() -> []Tag_Info {
	out := make([dynamic]Tag_Info, 0, 16)
	stmt := db_prepare(`SELECT t.name, t.slug, t.description, COUNT(st.story_id) AS cnt
		FROM tags t JOIN story_tags st ON st.tag_id = t.id JOIN stories s ON s.id = st.story_id
		WHERE s.status = 'published' AND s.deleted_at = 0
		GROUP BY t.id ORDER BY cnt DESC, t.name COLLATE NOCASE ASC`)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Tag_Info{
			name = stmt_col_text(stmt, 0),
			slug = stmt_col_text(stmt, 1),
			description = stmt_col_text(stmt, 2),
			count = int(sqlite3_column_int64(stmt, 3)),
		})
	}
	return out[:]
}

list_admin_tags :: proc(query := "") -> []Admin_Tag {
	out := make([dynamic]Admin_Tag, 0, 16)
	q := strings.trim_space(query)
	stmt := db_prepare(`SELECT t.id, t.name, t.slug, t.description, COUNT(st.story_id) AS cnt
		FROM tags t
		LEFT JOIN story_tags st ON st.tag_id = t.id
		WHERE (?1 = '' OR t.name LIKE ?2 OR t.slug LIKE ?2)
		GROUP BY t.id
		ORDER BY cnt DESC, t.name COLLATE NOCASE ASC, t.id ASC
		LIMIT 200`)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, q)
	pat := fmt.tprintf("%%%s%%", q)
	stmt_bind_text(stmt, 2, pat)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Admin_Tag{
			id = sqlite3_column_int64(stmt, 0),
			name = stmt_col_text(stmt, 1),
			slug = stmt_col_text(stmt, 2),
			description = stmt_col_text(stmt, 3),
			count = int(sqlite3_column_int64(stmt, 4)),
		})
	}
	return out[:]
}

tag_by_id :: proc(tag_id: i64) -> (Admin_Tag, bool) {
	if tag_id <= 0 do return {}, false
	stmt := db_prepare("SELECT t.id, t.name, t.slug, t.description, COUNT(st.story_id) FROM tags t LEFT JOIN story_tags st ON st.tag_id = t.id WHERE t.id = ?1 GROUP BY t.id")
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, tag_id)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	return Admin_Tag{
		id = sqlite3_column_int64(stmt, 0),
		name = stmt_col_text(stmt, 1),
		slug = stmt_col_text(stmt, 2),
		description = stmt_col_text(stmt, 3),
		count = int(sqlite3_column_int64(stmt, 4)),
	}, true
}

tag_by_slug :: proc(slug: string) -> (Tag_Info, bool) {
	s := strings.trim_space(slug)
	if len(s) == 0 do return {}, false
	stmt := db_prepare("SELECT t.id, t.name, t.slug, t.description FROM tags t WHERE t.slug = ?1 COLLATE NOCASE LIMIT 1")
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, s)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	id := sqlite3_column_int64(stmt, 0)
	info := Tag_Info{
		name = stmt_col_text(stmt, 1),
		slug = stmt_col_text(stmt, 2),
		description = stmt_col_text(stmt, 3),
	}
	cstmt := db_prepare("SELECT COUNT(*) FROM story_tags st JOIN stories s ON s.id = st.story_id WHERE st.tag_id = ?1 AND s.status = 'published' AND s.deleted_at = 0")
	if cstmt != nil {
		_ = sqlite3_bind_int64(cstmt, 1, id)
		if sqlite3_step(cstmt) == SQLITE_ROW do info.count = int(sqlite3_column_int64(cstmt, 0))
		_ = sqlite3_finalize(cstmt)
	}
	return info, true
}

set_tag_description :: proc(tag_id, actor_id: i64, description: string) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Only staff can manage tags."
	tag, ok := tag_by_id(tag_id)
	if !ok do return "Tag not found."
	desc := strings.trim_space(description)
	if len(desc) > 240 do return "Tag description is too long (max 240 characters)."
	up := db_prepare("UPDATE tags SET description = ?1 WHERE id = ?2")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, desc)
	_ = sqlite3_bind_int64(up, 2, tag_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not update tag description."
	record_audit(actor_id, "tag_describe", "tag", tag_id, tag.slug)
	return ""
}

rename_tag :: proc(tag_id, actor_id: i64, new_name: string) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Only staff can manage tags."
	tag, ok := tag_by_id(tag_id)
	if !ok do return "Tag not found."
	name, slug := normalize_tag(new_name)
	if len(slug) == 0 do return "Tag name is required."
	conflict := db_prepare("SELECT id FROM tags WHERE slug = ?1 AND id != ?2")
	if conflict != nil {
		stmt_bind_text(conflict, 1, slug)
		_ = sqlite3_bind_int64(conflict, 2, tag_id)
		if sqlite3_step(conflict) == SQLITE_ROW {
			_ = sqlite3_finalize(conflict)
			return "A tag with that URL already exists."
		}
		_ = sqlite3_finalize(conflict)
	}
	up := db_prepare("UPDATE tags SET name = ?1, slug = ?2 WHERE id = ?3")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, name)
	stmt_bind_text(up, 2, slug)
	_ = sqlite3_bind_int64(up, 3, tag_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not rename tag."
	record_audit(actor_id, "tag_rename", "tag", tag_id, strings.concatenate([]string{tag.slug, " -> ", slug}, context.allocator))
	return ""
}

merge_tags :: proc(source_id, target_id, actor_id: i64) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Only staff can manage tags."
	if source_id <= 0 || target_id <= 0 do return "Choose a tag to merge into."
	if source_id == target_id do return "Choose a different target tag."
	source, sok := tag_by_id(source_id)
	if !sok do return "Tag not found."
	target, tok := tag_by_id(target_id)
	if !tok do return "Target tag not found."
	if !db_begin() do return "Database error."
	ins := db_prepare("INSERT OR IGNORE INTO story_tags (story_id, tag_id) SELECT story_id, ?1 FROM story_tags WHERE tag_id = ?2")
	if ins == nil { db_rollback(); return "Database error." }
	_ = sqlite3_bind_int64(ins, 1, target_id)
	_ = sqlite3_bind_int64(ins, 2, source_id)
	if sqlite3_step(ins) != SQLITE_DONE {
		_ = sqlite3_finalize(ins)
		db_rollback()
		return "Could not merge tag."
	}
	_ = sqlite3_finalize(ins)
	del_links := db_prepare("DELETE FROM story_tags WHERE tag_id = ?1")
	if del_links != nil {
		_ = sqlite3_bind_int64(del_links, 1, source_id)
		_ = sqlite3_step(del_links)
		_ = sqlite3_finalize(del_links)
	}
	del_tag := db_prepare("DELETE FROM tags WHERE id = ?1")
	if del_tag == nil { db_rollback(); return "Database error." }
	_ = sqlite3_bind_int64(del_tag, 1, source_id)
	if sqlite3_step(del_tag) != SQLITE_DONE {
		_ = sqlite3_finalize(del_tag)
		db_rollback()
		return "Could not merge tag."
	}
	_ = sqlite3_finalize(del_tag)
	if !db_commit() {
		db_rollback()
		return "Could not merge tag."
	}
	record_audit(actor_id, "tag_merge", "tag", source_id, strings.concatenate([]string{source.slug, " -> ", target.slug}, context.allocator))
	return ""
}

delete_tag :: proc(tag_id, actor_id: i64) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Only staff can manage tags."
	tag, ok := tag_by_id(tag_id)
	if !ok do return "Tag not found."
	if tag.count > 0 do return "Tag is still in use."
	del := db_prepare("DELETE FROM tags WHERE id = ?1")
	if del == nil do return "Database error."
	defer _ = sqlite3_finalize(del)
	_ = sqlite3_bind_int64(del, 1, tag_id)
	if sqlite3_step(del) != SQLITE_DONE do return "Could not delete tag."
	record_audit(actor_id, "tag_delete", "tag", tag_id, tag.name)
	return ""
}

normalize_tag :: proc(raw: string) -> (name, slug: string) {
	t := strings.trim_space(raw)
	for len(t) > 0 && t[0] == '#' do t = strings.trim_space(t[1:])
	if len(t) == 0 do return "", ""
	if len(t) > 24 {
		cut := 24
		for cut > 0 && (t[cut] & 0xC0) == 0x80 do cut -= 1
		t = strings.trim_space(t[:cut])
	}
	b := strings.builder_make()
	last_dash := false
	for i in 0..<len(t) {
		ch := t[i]
		if ch >= 0x80 {
			strings.write_byte(&b, ch)
			last_dash = false
		} else if ch >= 'A' && ch <= 'Z' {
			strings.write_byte(&b, ch + 32)
			last_dash = false
		} else if (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') {
			strings.write_byte(&b, ch)
			last_dash = false
		} else if ch == ' ' || ch == '-' || ch == '_' || ch == '\t' {
			if !last_dash && strings.builder_len(b) > 0 {
				strings.write_byte(&b, '-')
				last_dash = true
			}
		}
	}
	slug = strings.to_string(b)
	for len(slug) > 0 && slug[len(slug) - 1] == '-' do slug = slug[:len(slug) - 1]
	if len(slug) == 0 do return "", ""
	return t, slug
}

ensure_tag_id :: proc(name, slug: string) -> i64 {
	stmt := db_prepare("INSERT OR IGNORE INTO tags (name, slug) VALUES (?1, ?2)")
	if stmt != nil {
		stmt_bind_text(stmt, 1, name)
		stmt_bind_text(stmt, 2, slug)
		_ = sqlite3_step(stmt)
		_ = sqlite3_finalize(stmt)
	}
	sel := db_prepare("SELECT id FROM tags WHERE slug = ?1")
	if sel == nil do return 0
	defer _ = sqlite3_finalize(sel)
	stmt_bind_text(sel, 1, slug)
	if sqlite3_step(sel) == SQLITE_ROW do return sqlite3_column_int64(sel, 0)
	return 0
}

normalize_tag_refs :: proc(raw: string) -> []Tag_Ref {
	out := make([dynamic]Tag_Ref, 0, 4)
	seen := make(map[string]bool)
	defer delete(seen)
	start := 0
	for i := 0; i <= len(raw); i += 1 {
		if i == len(raw) || raw[i] == ',' {
			part := raw[start:i]
			start = i + 1
			name, slug := normalize_tag(part)
			if len(slug) == 0 do continue
			if seen[slug] do continue
			if len(out) >= 5 do break
			seen[slug] = true
			append(&out, Tag_Ref{name = name, slug = slug})
		}
	}
	return out[:]
}

tag_refs_equal :: proc(a, b: []Tag_Ref) -> bool {
	if len(a) != len(b) do return false
	for i in 0..<len(a) {
		if a[i].slug != b[i].slug do return false
	}
	return true
}

write_story_tags :: proc(id: i64, refs: []Tag_Ref) -> string {
	if !db_begin() do return "Database error."
	del := db_prepare("DELETE FROM story_tags WHERE story_id = ?1")
	if del == nil {
		_ = db_rollback()
		return "Database error."
	}
	_ = sqlite3_bind_int64(del, 1, id)
	_ = sqlite3_step(del)
	_ = sqlite3_finalize(del)
	for ref in refs {
		tag_id := ensure_tag_id(ref.name, ref.slug)
		if tag_id <= 0 do continue
		ins := db_prepare("INSERT OR IGNORE INTO story_tags (story_id, tag_id) VALUES (?1, ?2)")
		if ins != nil {
			_ = sqlite3_bind_int64(ins, 1, id)
			_ = sqlite3_bind_int64(ins, 2, tag_id)
			_ = sqlite3_step(ins)
			_ = sqlite3_finalize(ins)
		}
	}
	_ = db_commit()
	return ""
}

set_story_tags :: proc(id, author_id: i64, raw: string) -> string {
	existing, ok := get_story(id)
	if !ok do return "Story not found."
	if !can_edit_loaded_story(author_id, existing) do return "You can only edit your own stories."
	refs := normalize_tag_refs(raw)
	if tag_refs_equal(existing.tags, refs) do return ""
	return write_story_tags(id, refs)
}

update_story_subtitle :: proc(id, author_id: i64, subtitle: string) -> string {
	existing, ok := get_story(id)
	if !ok do return "Story not found."
	if !can_edit_loaded_story(author_id, existing) do return "You can only edit your own stories."
	sub := strings.trim_space(subtitle)
	if len(sub) > STORY_SUBTITLE_MAX do return "Subtitle is too long (max 300 characters)."
	if existing.subtitle == sub do return ""
	stmt := db_prepare("UPDATE stories SET subtitle = ?1, updated_at = ?2 WHERE id = ?3")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, sub)
	_ = sqlite3_bind_int64(stmt, 2, now_unix())
	_ = sqlite3_bind_int64(stmt, 3, id)
	_ = sqlite3_bind_int64(stmt, 4, author_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not update subtitle."
	sync_story_fts(id)
	return ""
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

rss_date :: proc(ts: i64) -> string {
	if ts <= 0 do return ""
	t := time.Time{_nsec = ts * 1_000_000_000}
	dt, ok := time.time_to_datetime(t)
	if !ok do return ""
	return fmt.aprintf("%04d-%02d-%02dT%02d:%02d:%02dZ", int(dt.year), int(dt.month), int(dt.day), int(dt.hour), int(dt.minute), int(dt.second))
}

site_url :: proc(path: string) -> string {
	base := strings.trim_right(base_url(), "/")
	if len(base) == 0 do return path
	return strings.concatenate([]string{base, path}, context.allocator)
}

build_rss_feed :: proc() -> string {
	b := strings.builder_make()
	strings.write_string(&b, `<?xml version="1.0" encoding="UTF-8"?>`)
	strings.write_string(&b, "\n<rss version=\"2.0\"><channel>")
	strings.write_string(&b, "<title>")
	strings.write_string(&b, xml_escape(site_name()))
	strings.write_string(&b, "</title><link>")
	strings.write_string(&b, xml_escape(site_url("/")))
	strings.write_string(&b, "</link><description>")
	rss_desc := site_name()
	if len(site_tagline()) > 0 do rss_desc = site_tagline()
	else if len(site_description()) > 0 do rss_desc = site_description()
	strings.write_string(&b, xml_escape(rss_desc))
	strings.write_string(&b, "</description>")
	stories := list_published(30)
	for s in stories {
		title := len(s.title) > 0 ? s.title : "Untitled"
		link := site_url(strings.concatenate([]string{"/story/", fmt.tprintf("%d", s.id)}, context.allocator))
		strings.write_string(&b, "<item><title>")
		strings.write_string(&b, xml_escape(title))
		strings.write_string(&b, "</title><link>")
		strings.write_string(&b, xml_escape(link))
		strings.write_string(&b, "</link><guid>")
		strings.write_string(&b, xml_escape(link))
		strings.write_string(&b, "</guid><description>")
		desc := len(s.subtitle) > 0 ? s.subtitle : excerpt(s.body, 240)
		strings.write_string(&b, xml_escape(desc))
		strings.write_string(&b, "</description><pubDate>")
		strings.write_string(&b, xml_escape(rss_date(s.published_at)))
		strings.write_string(&b, "</pubDate></item>")
	}
	strings.write_string(&b, "</channel></rss>\n")
	return strings.to_string(b)
}

build_sitemap :: proc() -> string {
	b := strings.builder_make()
	strings.write_string(&b, `<?xml version="1.0" encoding="UTF-8"?>`)
	strings.write_string(&b, "\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">")
	add_url :: proc(b: ^strings.Builder, loc: string, lastmod: string) {
		strings.write_string(b, "<url><loc>")
		strings.write_string(b, xml_escape(loc))
		strings.write_string(b, "</loc>")
		if len(lastmod) > 0 {
			strings.write_string(b, "<lastmod>")
			strings.write_string(b, xml_escape(lastmod))
			strings.write_string(b, "</lastmod>")
		}
		strings.write_string(b, "</url>")
	}
	add_url(&b, site_url("/"), "")
	stories := list_published(200)
	for s in stories {
		add_url(&b, site_url(strings.concatenate([]string{"/story/", fmt.tprintf("%d", s.id)}, context.allocator)), format_date(s.updated_at))
		u := strings.concatenate([]string{"/u/", s.author_username}, context.allocator)
		_ = u
	}
	for t in list_public_tags() {
		add_url(&b, site_url(strings.concatenate([]string{"/tag/", url_encode(t.slug)}, context.allocator)), "")
	}
	strings.write_string(&b, "</urlset>\n")
	return strings.to_string(b)
}

ensure_preview_token :: proc(story_id, actor_id: i64) -> (token: string, err: string) {
	st, ok := get_story(story_id)
	if !ok do return "", "Story not found."
	if !can_edit_story(actor_id, story_id) do return "", "You can only edit your own stories."
	if len(st.preview_token) > 0 do return st.preview_token, ""
	rnd: [16]u8
	crypto.rand_bytes(rnd[:])
	token = hex_encode(rnd[:])
	up := db_prepare("UPDATE stories SET preview_token = ?1 WHERE id = ?2")
	if up == nil do return "", "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, token)
	_ = sqlite3_bind_int64(up, 2, story_id)
	if sqlite3_step(up) != SQLITE_DONE do return "", "Could not create preview link."
	return token, ""
}

find_story_by_preview_token :: proc(token: string) -> (story: Story, ok: bool) {
	tok := strings.trim_space(token)
	if len(tok) == 0 do return {}, false
	sql := strings.concatenate([]string{STORY_SELECT, "WHERE s.preview_token = ?1 AND s.deleted_at = 0"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, tok)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	s := story_from_row(stmt)
	attach_story_tags(&s)
	return s, true
}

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
	if len(r) > 500 do r = r[:500]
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
	if backend != "filesystem" && backend != "s3" do return 0, "Choose a storage backend (filesystem or s3)."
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

update_site_settings :: proc(actor_id: i64, site_name, base_url, site_tagline, site_description: string, comments_enabled, claps_enabled, analytics_enabled: bool, prefetch_enabled: bool, registration_mode, public_theme: string) -> string {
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

upload_join :: proc(dir, name: string) -> string {
	if len(dir) > 0 && dir[len(dir) - 1] == '/' do return strings.concatenate([]string{dir, name}, context.allocator)
	return strings.concatenate([]string{dir, "/", name}, context.allocator)
}

uint32_le :: proc(data: []u8, off: int) -> u32 {
	if off + 4 > len(data) do return 0
	return u32(data[off]) | (u32(data[off + 1]) << 8) | (u32(data[off + 2]) << 16) | (u32(data[off + 3]) << 24)
}

detect_image :: proc(data: []u8) -> (ext, mime: string, ok: bool) {
	if len(data) >= 8 && data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4E && data[3] == 0x47 &&
	   data[4] == 0x0D && data[5] == 0x0A && data[6] == 0x1A && data[7] == 0x0A {
		return "png", "image/png", true
	}
	if len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF {
		return "jpg", "image/jpeg", true
	}
	if len(data) >= 12 && string(data[0:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return "webp", "image/webp", true
	}
	if len(data) >= 6 && (string(data[0:6]) == "GIF87a" || string(data[0:6]) == "GIF89a") {
		return "gif", "image/gif", true
	}
	return "", "", false
}

UPLOAD_VARIANT_DEF :: struct {
	label: string,
	width: int,
}

UPLOAD_VARIANT_DEFS := [3]UPLOAD_VARIANT_DEF{
	{label = "thumb", width = 320},
	{label = "medium", width = 640},
	{label = "large", width = 1280},
}

variant_file_name :: proc(name, label: string) -> (string, bool) {
	dot := -1
	for i := len(name) - 1; i >= 0; i -= 1 {
		if name[i] == '.' {
			dot = i
			break
		}
	}
	if dot <= 0 do return "", false
	ext := strings.to_lower(name[dot + 1:], context.allocator)
	if ext != "png" && ext != "jpg" && ext != "jpeg" do return "", false
	return fmt.tprintf("%s_%s%s", name[:dot], label, name[dot:]), true
}

is_variant_file :: proc(name: string) -> (base: string, label: string, ok: bool) {
	dot := -1
	for i := len(name) - 1; i >= 0; i -= 1 {
		if name[i] == '.' {
			dot = i
			break
		}
	}
	if dot <= 0 do return "", "", false
	ext := name[dot:]
	stem := name[:dot]
	for def in UPLOAD_VARIANT_DEFS {
		suffix := strings.concatenate([]string{"_", def.label}, context.allocator)
		if strings.has_suffix(stem, suffix) {
			return strings.concatenate([]string{stem[:len(stem) - len(suffix)], ext}, context.allocator), def.label, true
		}
	}
	return "", "", false
}

variant_count :: proc(name: string) -> int {
	n := 0
	for def in UPLOAD_VARIANT_DEFS {
		if vname, ok := variant_file_name(name, def.label); ok {
			if storage_exists(vname) do n += 1
		}
	}
	return n
}

variant_url :: proc(url, label: string) -> (string, bool) {
	name, nok := upload_url_name(url)
	if !nok do return "", false
	vname, ok := variant_file_name(name, label)
	if !ok do return "", false
	if !storage_exists(vname) do return "", false
	return upload_public_url(vname), true
}

image_srcset :: proc(url: string) -> string {
	b := strings.builder_make()
	for def in UPLOAD_VARIANT_DEFS {
		vurl, ok := variant_url(url, def.label)
		if !ok do continue
		if strings.builder_len(b) > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, vurl)
		strings.write_byte(&b, ' ')
		fmt.sbprintf(&b, "%dw", def.width)
	}
	return strings.to_string(b)
}

enhance_img_srcset :: proc(html: string, sizes := "100vw") -> string {
	if !strings.contains(html, "<img") do return html
	b := strings.builder_make()
	i := 0
	for i < len(html) {
		if html[i] == '<' && i + 4 <= len(html) && html[i:i+4] == "<img" {
			end := strings.index_byte(html[i:], '>')
			if end < 0 {
				strings.write_string(&b, html[i:])
				break
			}
			tag := html[i:i + end + 1]
			src := ""
			if src_idx := strings.index(tag, "src=\""); src_idx >= 0 {
				start := src_idx + 5
				if q := strings.index_byte(tag[start:], '"'); q >= 0 do src = tag[start:start + q]
			}
			srcset := image_srcset(src)
			extra := strings.builder_make()
			if len(srcset) > 0 && !strings.contains(tag, "srcset=") {
				strings.write_string(&extra, " srcset=\"")
				strings.write_string(&extra, srcset)
				strings.write_string(&extra, "\" sizes=\"")
				strings.write_string(&extra, sizes)
				strings.write_string(&extra, "\"")
			}
			if !strings.contains(tag, "loading=") do strings.write_string(&extra, " loading=\"lazy\"")
			if !strings.contains(tag, "decoding=") do strings.write_string(&extra, " decoding=\"async\"")
			if strings.builder_len(extra) > 0 {
				close_idx := len(tag) - 1
				if strings.has_suffix(tag, "/>") do close_idx = len(tag) - 2
				strings.write_string(&b, tag[:close_idx])
				strings.write_string(&b, strings.to_string(extra))
				strings.write_string(&b, tag[close_idx:])
			} else {
				strings.write_string(&b, tag)
			}
			strings.builder_destroy(&extra)
			i += end + 1
			continue
		}
		strings.write_byte(&b, html[i])
		i += 1
	}
	return strings.to_string(b)
}

Image_Encode_Buf :: struct {
	data: [dynamic]u8,
}

stbi_write_cb :: proc "c" (ctx: rawptr, data: rawptr, size: c.int) {
	context = runtime.default_context()
	b := cast(^Image_Encode_Buf)ctx
	p := cast([^]u8)data
	for i in 0..<int(size) do append(&b.data, p[i])
}

encode_image_bytes :: proc(ext_lower: string, w, h: int, pixels: []u8) -> []u8 {
	buf: Image_Encode_Buf
	if ext_lower == "png" {
		_ = stbi.write_png_to_func(stbi_write_cb, &buf, i32(w), i32(h), 4, raw_data(pixels), 0)
	} else {
		_ = stbi.write_jpg_to_func(stbi_write_cb, &buf, i32(w), i32(h), 4, raw_data(pixels), 82)
	}
	return buf.data[:]
}

write_upload_variants :: proc(name, ext: string, data: []u8) -> (width, height: int, variants: []Upload_Variant) {
	ext_lower := strings.to_lower(ext)
	w, h, ch: i32
	pixels := stbi.load_from_memory(raw_data(data), i32(len(data)), &w, &h, &ch, 4)
	if pixels == nil do return 0, 0, nil
	defer stbi.image_free(pixels)
	if w > 0 && h > 0 {
		width = int(w)
		height = int(h)
	}
	if (ext_lower == "png" || ext_lower == "jpg" || ext_lower == "jpeg") && w > 0 && h > 0 {
		vars := make([dynamic]Upload_Variant, 0, 3)
		for def in UPLOAD_VARIANT_DEFS {
			if def.width >= int(w) do continue
			out_w := def.width
			out_h := int((i64(h) * i64(out_w) + i64(w) - 1) / i64(w))
			if out_h < 1 do out_h = 1
			out := make([]u8, out_w * out_h * 4)
			rp := stbi.resize_uint8_srgb(pixels, i64(w), i64(h), 0, raw_data(out), i64(out_w), i64(out_h), 0, .RGBA)
			if rp != nil {
				if vname, ok := variant_file_name(name, def.label); ok {
					encoded := encode_image_bytes(ext_lower, out_w, out_h, out)
					if len(encoded) > 0 && storage_write(vname, encoded) {
						append(&vars, Upload_Variant{label = def.label, url = upload_public_url(vname)})
					}
					delete(encoded)
				}
			}
			delete(out)
		}
		variants = vars[:]
	}
	return
}

image_dimensions_safe :: proc(data: []u8) -> bool {
	w, h, ch: c.int
	ok := stbi.info_from_memory(raw_data(data), c.int(len(data)), &w, &h, &ch)
	if ok == 0 do return true
	if w <= 0 || h <= 0 || w > 12000 || h > 12000 do return false
	return i64(w) * i64(h) <= 40_000_000
}

save_upload :: proc(actor_id: i64, data: []u8, ext: string) -> (result: Upload_Result, err: string) {
	span := telemetry.begin_child_named("media.upload")
	defer telemetry.span_end(span)
	if actor_id <= 0 do return {}, "Not signed in."
	if len(data) == 0 do return {}, "empty image"
	if !image_dimensions_safe(data) do return {}, "image dimensions are too large"
	if strings.equal_fold(storage_backend(), "filesystem") {
		dir := uploads_dir()
		if !os.exists(dir) {
			if mk := os.make_directory_all(dir); mk != nil do return {}, "cannot create uploads directory"
		}
	}
	rnd: [16]u8
	crypto.rand_bytes(rnd[:])
	name := strings.concatenate([]string{hex_encode(rnd[:]), ".", ext}, context.allocator)
	if !storage_write(name, data) do return {}, "cannot save uploaded image"
	now := now_unix()
	if mstmt := db_prepare("INSERT OR REPLACE INTO media_meta (name, alt, caption, uploader_id, created_at, updated_at) VALUES (?1, '', '', ?2, ?3, ?3)"); mstmt != nil {
		stmt_bind_text(mstmt, 1, name)
		_ = sqlite3_bind_int64(mstmt, 2, actor_id)
		_ = sqlite3_bind_int64(mstmt, 3, now)
		_ = sqlite3_step(mstmt)
		_ = sqlite3_finalize(mstmt)
	}
	result.url = upload_public_url(name)
	result.width, result.height, result.variants = write_upload_variants(name, ext, data)
	return result, ""
}

replace_media :: proc(name: string, actor_id: i64, data: []u8) -> (result: Upload_Result, err: string) {
	span := telemetry.begin_child_named("media.replace")
	defer telemetry.span_end(span)
	if actor_id <= 0 do return {}, "Not signed in."
	if !valid_upload_name(name) do return {}, "Image not found."
	if _, _, is_var := is_variant_file(name); is_var do return {}, "Image not found."
	if !storage_exists(name) do return {}, "Image not found."
	if !can_manage_media(actor_id, name) do return {}, "You can only manage your own media."
	old_ext := upload_ext(name)
	new_ext, _, ok := detect_image(data)
	if !ok do return {}, "unsupported image format"
	if !image_dimensions_safe(data) do return {}, "image dimensions are too large"
	norm_old := old_ext == "jpeg" ? "jpg" : old_ext
	norm_new := new_ext == "jpeg" ? "jpg" : new_ext
	if norm_old != norm_new do return {}, "Replace with the same image format."
	for def in UPLOAD_VARIANT_DEFS {
		if vname, okv := variant_file_name(name, def.label); okv {
			if storage_exists(vname) do _ = storage_delete(vname)
		}
	}
	if !storage_write(name, data) do return {}, "cannot replace image"
	result.url = upload_public_url(name)
	result.width, result.height, result.variants = write_upload_variants(name, old_ext, data)
	record_audit(actor_id, "media_replace", "upload", 0, name)
	return result, ""
}

upload_result_json :: proc(result: Upload_Result) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"ok":true,"url":"`)
	strings.write_string(&b, json_escape(result.url))
	strings.write_string(&b, `","width":`)
	strings.write_string(&b, i64_string(i64(result.width)))
	strings.write_string(&b, `,"height":`)
	strings.write_string(&b, i64_string(i64(result.height)))
	strings.write_string(&b, `,"variants":{`)
	for v, i in result.variants {
		if i > 0 do strings.write_byte(&b, ',')
		strings.write_byte(&b, '"')
		strings.write_string(&b, json_escape(v.label))
		strings.write_string(&b, `":"`)
		strings.write_string(&b, json_escape(v.url))
		strings.write_byte(&b, '"')
	}
	strings.write_string(&b, `}}`)
	return strings.to_string(b)
}

upload_ext :: proc(name: string) -> string {
	for i := len(name) - 1; i >= 0; i -= 1 {
		if name[i] == '.' do return strings.to_lower(name[i + 1:], context.allocator)
	}
	return ""
}

upload_content_type_for_name :: proc(name: string) -> string {
	switch upload_ext(name) {
	case "png": return "image/png"
	case "jpg", "jpeg": return "image/jpeg"
	case "webp": return "image/webp"
	case "gif": return "image/gif"
	}
	return "application/octet-stream"
}

valid_upload_name :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > 96 do return false
	if name == "." || name == ".." do return false
	for i in 0..<len(name) {
		ch := name[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '.' || ch == '_' || ch == '-'
		if !ok do return false
	}
	return true
}

upload_in_use :: proc(name: string) -> bool {
	if len(name) == 0 do return false
	if !db_ensure() do return true
	needle := name
	// Check stories, revisions, and profile avatars so deletion can't break content.
	queries := [3]string{
		"SELECT body, cover_image FROM stories",
		"SELECT body, cover_image FROM story_revisions",
		"SELECT avatar FROM users",
	}
	for q in queries {
		stmt := db_prepare(q)
		if stmt == nil do continue
		for sqlite3_step(stmt) == SQLITE_ROW {
			cols := 2
			if q == queries[2] do cols = 1
			for col in 0..<cols {
				val := stmt_col_text(stmt, c.int(col))
				if strings.contains(val, needle) {
					_ = sqlite3_finalize(stmt)
					return true
				}
			}
		}
		_ = sqlite3_finalize(stmt)
	}
	return false
}

get_media_meta :: proc(name: string) -> (alt, caption: string) {
	stmt := db_prepare("SELECT alt, caption FROM media_meta WHERE name = ?1")
	if stmt == nil do return "", ""
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, name)
	if sqlite3_step(stmt) == SQLITE_ROW {
		return stmt_col_text(stmt, 0), stmt_col_text(stmt, 1)
	}
	return "", ""
}

get_media_owner :: proc(name: string) -> i64 {
	stmt := db_prepare("SELECT uploader_id FROM media_meta WHERE name = ?1")
	if stmt == nil do return 0
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, name)
	if sqlite3_step(stmt) == SQLITE_ROW do return sqlite3_column_int64(stmt, 0)
	return 0
}

can_manage_media :: proc(actor_id: i64, name: string) -> bool {
	if actor_id <= 0 do return false
	actor, ok := find_user_by_id(actor_id)
	if !ok do return false
	if is_staff_role(actor.role) do return true
	return get_media_owner(name) == actor_id
}

upload_rate_limited :: proc(user_id: i64) -> bool {
	key := strings.concatenate([]string{"upload:", i64_string(user_id)}, runtime.heap_allocator())
	return rate_limited(key, 100, 3600)
}

set_media_meta :: proc(actor_id: i64, name, alt, caption: string) -> string {
	if actor_id <= 0 do return "Not signed in."
	if !valid_upload_name(name) do return "Image not found."
	if _, _, is_var := is_variant_file(name); is_var do return "Image not found."
	if !storage_exists(name) do return "Image not found."
	if !can_manage_media(actor_id, name) do return "You can only manage your own media."
	a := strings.trim_space(alt)
	c := strings.trim_space(caption)
	if len(a) > 200 do a = a[:200]
	if len(c) > 500 do c = c[:500]
	now := now_unix()
	stmt := db_prepare("INSERT INTO media_meta (name, alt, caption, uploader_id, created_at, updated_at) VALUES (?1, ?2, ?3, ?4, ?5, ?5) ON CONFLICT(name) DO UPDATE SET alt = ?2, caption = ?3, updated_at = ?5")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, name)
	stmt_bind_text(stmt, 2, a)
	stmt_bind_text(stmt, 3, c)
	_ = sqlite3_bind_int64(stmt, 4, actor_id)
	_ = sqlite3_bind_int64(stmt, 5, now)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not update media details."
	record_audit(actor_id, "media_meta", "upload", 0, name)
	return ""
}

media_references :: proc(name: string) -> []Media_Use {
	out := make([dynamic]Media_Use, 0, 4)
	if len(name) == 0 do return out[:]
	needle := name
	pattern := strings.concatenate([]string{"%", needle, "%"}, context.allocator)
	stmt := db_prepare("SELECT id, title, author_id FROM stories WHERE deleted_at = 0 AND (body LIKE ?1 OR cover_image LIKE ?1) ORDER BY updated_at DESC LIMIT 12")
	if stmt != nil {
		stmt_bind_text(stmt, 1, pattern)
		for sqlite3_step(stmt) == SQLITE_ROW {
			id := sqlite3_column_int64(stmt, 0)
			title := stmt_col_text(stmt, 1)
			if len(title) == 0 do title = "Untitled story"
			append(&out, Media_Use{kind = "story", label = title, href = story_path(id)})
		}
		_ = sqlite3_finalize(stmt)
	}
	rstmt := db_prepare("SELECT story_id, title, note FROM story_revisions WHERE body LIKE ?1 OR cover_image LIKE ?1 ORDER BY created_at DESC LIMIT 8")
	if rstmt != nil {
		stmt_bind_text(rstmt, 1, pattern)
		for sqlite3_step(rstmt) == SQLITE_ROW {
			sid := sqlite3_column_int64(rstmt, 0)
			title := stmt_col_text(rstmt, 1)
			if len(title) == 0 do title = "Untitled story"
			append(&out, Media_Use{kind = "revision", label = fmt.tprintf("Revision: %s", title), href = fmt.tprintf("/workspace/story/%d/revisions", sid)})
		}
		_ = sqlite3_finalize(rstmt)
	}
	ustmt := db_prepare("SELECT id, username FROM users WHERE avatar LIKE ?1 LIMIT 8")
	if ustmt != nil {
		stmt_bind_text(ustmt, 1, pattern)
		for sqlite3_step(ustmt) == SQLITE_ROW {
			uname := stmt_col_text(ustmt, 1)
			append(&out, Media_Use{kind = "avatar", label = fmt.tprintf("Avatar: @%s", uname), href = fmt.tprintf("/u/%s", uname)})
		}
		_ = sqlite3_finalize(ustmt)
	}
	return out[:]
}

list_media_with_meta :: proc() -> []Media_File {
	out := make([dynamic]Media_File, 0, 16)
	objs := storage_list()
	for o in objs {
		if !valid_upload_name(o.name) do continue
		if _, _, is_var := is_variant_file(o.name); is_var do continue
		ext := upload_ext(o.name)
		if ext != "png" && ext != "jpg" && ext != "jpeg" && ext != "webp" && ext != "gif" do continue
		used := upload_in_use(o.name)
		alt, caption := get_media_meta(o.name)
		append(&out, Media_File{
			name = strings.clone(o.name, context.allocator),
			url = upload_public_url(o.name),
			size = o.size,
			size_text = format_bytes(o.size),
			date_text = format_date(o.modified_at),
			modified_at = o.modified_at,
			used = used,
			variants = variant_count(o.name),
			alt = alt,
			caption = caption,
		})
	}
	return out[:]
}

list_media :: proc() -> []Media_File {
	return list_media_with_meta()
}

list_media_query :: proc(query := "", sort := "newest", page := 1, page_size := 12) -> (out: []Media_File, total: int, cur_page: int, pages: int) {
	all := list_media_with_meta()
	q := strings.to_lower(strings.trim_space(query), context.allocator)
	filtered := make([dynamic]Media_File, 0, len(all))
	for f in all {
		if len(q) > 0 {
			hay := strings.to_lower(strings.concatenate([]string{f.name, " ", f.alt, " ", f.caption}, context.allocator), context.allocator)
			if !strings.contains(hay, q) do continue
		}
		append(&filtered, f)
	}
	switch sort {
	case "oldest":
		slice.sort_by(filtered[:], proc(a, b: Media_File) -> bool { return a.modified_at < b.modified_at })
	case "name":
		slice.sort_by(filtered[:], proc(a, b: Media_File) -> bool { return a.name < b.name })
	case "size":
		slice.sort_by(filtered[:], proc(a, b: Media_File) -> bool { return a.size > b.size })
	case:
		slice.sort_by(filtered[:], proc(a, b: Media_File) -> bool { return a.modified_at > b.modified_at })
	}
	total = len(filtered)
	psize := page_size
	if psize <= 0 do psize = 12
	pages = (total + psize - 1) / psize
	if pages < 1 do pages = 1
	p := page
	if p < 1 do p = 1
	if p > pages do p = pages
	cur_page = p
	start := (p - 1) * psize
	end := start + psize
	if end > total do end = total
	res := make([dynamic]Media_File, 0, max(0, end - start))
	if start < total {
		for i in start..<end {
			f := filtered[i]
			f.uses = media_references(f.name)
			append(&res, f)
		}
	}
	return res[:], total, cur_page, pages
}

media_storage_stats :: proc() -> (images, variants: int, total_bytes, variant_bytes: i64) {
	objs := storage_list()
	for o in objs {
		if !valid_upload_name(o.name) do continue
		if _, _, is_var := is_variant_file(o.name); is_var {
			variants += 1
			variant_bytes += o.size
		} else {
			ext := upload_ext(o.name)
			if ext != "png" && ext != "jpg" && ext != "jpeg" && ext != "webp" && ext != "gif" do continue
			images += 1
			total_bytes += o.size
		}
	}
	return
}

delete_media :: proc(actor_id: i64, name: string) -> string {
	if actor_id <= 0 do return "Not signed in."
	if !valid_upload_name(name) do return "Image not found."
	if _, _, is_var := is_variant_file(name); is_var do return "Image not found."
	if !storage_exists(name) do return "Image not found."
	if !can_manage_media(actor_id, name) do return "You can only manage your own media."
	if upload_in_use(name) do return "Image is still in use."
	if !storage_delete(name) do return "Could not delete image."
	for def in UPLOAD_VARIANT_DEFS {
		if vname, ok := variant_file_name(name, def.label); ok {
			if storage_exists(vname) do _ = storage_delete(vname)
		}
	}
	stmt := db_prepare("DELETE FROM media_meta WHERE name = ?1")
	if stmt != nil {
		stmt_bind_text(stmt, 1, name)
		_ = sqlite3_step(stmt)
		_ = sqlite3_finalize(stmt)
	}
	record_audit(actor_id, "media_delete", "upload", 0, name)
	return ""
}

read_upload :: proc(name: string) -> (data: []u8, content_type: string, ok: bool) {
	if !valid_upload_name(name) do return nil, "", false
	ext := upload_ext(name)
	if ext != "png" && ext != "jpg" && ext != "jpeg" && ext != "webp" && ext != "gif" do return nil, "", false
	bytes, rok := storage_read(name)
	if !rok do return nil, "", false
	return bytes, upload_content_type_for_name(name), true
}
