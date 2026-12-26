#+build !js
package app

import "base:runtime"
import "core:c"
import "core:strings"
import "core:time"

// Application settings live in SQLite (settings table); muninn.toml is only a
// bootstrap file for DB path, uploads and storage/secret configuration. Env
// variables still override everything for deployment.

g_settings_cache: map[string]string
g_settings_loaded: bool
g_settings_loaded_at: i64
SETTINGS_CACHE_TTL_SECONDS :: 1

settings_cache_clear :: proc() {
	for k, v in g_settings_cache {
		delete(k, runtime.heap_allocator())
		delete(v, runtime.heap_allocator())
	}
	delete(g_settings_cache)
	g_settings_cache = nil
	g_settings_loaded = false
	g_settings_loaded_at = 0
}

settings_cache_invalidate :: proc() {
	g_settings_loaded = false
}

stmt_col_text_dup :: proc(stmt: ^SQLite3_Stmt, col: c.int, allocator := context.allocator) -> string {
	ptr := sqlite3_column_text(stmt, col)
	n := int(sqlite3_column_bytes(stmt, col))
	if ptr == nil || n <= 0 do return ""
	raw := ([^]u8)(ptr)[:n]
	out := make([]u8, n, allocator)
	copy(out, raw)
	return string(out)
}

settings_ensure_loaded :: proc() -> bool {
	now := time.time_to_unix(time.now())
	if g_settings_loaded && g_settings_cache != nil {
		if now - g_settings_loaded_at < SETTINGS_CACHE_TTL_SECONDS do return true
		settings_cache_clear()
	}
	if !db_ensure() do return false
	g_settings_cache = make(map[string]string, runtime.heap_allocator())
	stmt := db_prepare("SELECT key, value FROM settings")
	if stmt == nil do return false
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW {
		key := stmt_col_text_dup(stmt, 0, runtime.heap_allocator())
		if len(key) == 0 do continue
		val := stmt_col_text_dup(stmt, 1, runtime.heap_allocator())
		g_settings_cache[key] = val
	}
	g_settings_loaded = true
	g_settings_loaded_at = time.time_to_unix(time.now())
	return true
}

// Returns the DB-backed setting and whether it exists.
setting_get :: proc(key: string) -> (value: string, ok: bool) {
	if !settings_ensure_loaded() do return "", false
	if v, found := g_settings_cache[key]; found do return v, true
	return "", false
}

setting_bool :: proc(key: string, fallback: bool) -> bool {
	if v, ok := setting_get(key); ok {
		t := strings.trim_space(v)
		return strings.equal_fold(t, "true") || t == "1"
	}
	return fallback
}

setting_app :: proc(key: string, fallback: string) -> string {
	if v, ok := setting_get(key); ok do return v
	return fallback
}

setting_put :: proc(key, value: string) -> bool {
	if len(key) == 0 do return false
	if !db_ensure() do return false
	now := time.time_to_unix(time.now())
	stmt := db_prepare("INSERT INTO settings (key, value, updated_at) VALUES (?1, ?2, ?3) ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at")
	if stmt == nil do return false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, key)
	stmt_bind_text(stmt, 2, value)
	_ = sqlite3_bind_int64(stmt, 3, now)
	ok := sqlite3_step(stmt) == SQLITE_DONE
	if ok && g_settings_loaded {
		heap := runtime.heap_allocator()
		old_key, old_val := delete_key(&g_settings_cache, key)
		if len(old_key) > 0 {
			delete(old_key, heap)
			delete(old_val, heap)
		}
		g_settings_cache[strings.clone(key, heap)] = strings.clone(value, heap)
		g_settings_loaded_at = time.time_to_unix(time.now())
	}
	return ok
}

settings_seed_defaults_raw :: proc() {
	if g_db == nil do return
	raw := runtime_config_raw()
	now := time.time_to_unix(time.now())
	seed := proc(key, value: string, now: i64) {
		if len(key) == 0 do return
		stmt := db_prepare("INSERT OR IGNORE INTO settings (key, value, updated_at) VALUES (?1, ?2, ?3)")
		if stmt == nil do return
		defer _ = sqlite3_finalize(stmt)
		stmt_bind_text(stmt, 1, key)
		stmt_bind_text(stmt, 2, value)
		_ = sqlite3_bind_int64(stmt, 3, now)
		_ = sqlite3_step(stmt)
	}
	seed("setup_complete", raw.setup_complete ? "true" : "false", now)
	seed("site_name", raw.site_name, now)
	seed("site_tagline", raw.site_tagline, now)
	seed("site_description", raw.site_description, now)
	seed("comments_enabled", raw.comments_enabled ? "true" : "false", now)
	seed("claps_enabled", raw.claps_enabled ? "true" : "false", now)
	seed("analytics_enabled", raw.analytics_enabled ? "true" : "false", now)
	seed("prefetch_enabled", raw.prefetch_enabled ? "true" : "false", now)
	seed("registration_mode", normalize_registration_mode(raw.registration_mode), now)
	seed("public_theme", normalize_public_theme(raw.public_theme), now)
	seed("locale", normalize_locale(raw.locale), now)
	seed("base_url", raw.base_url, now)
	seed("smtp_host", raw.smtp_host, now)
	seed("smtp_port", raw.smtp_port, now)
	seed("smtp_user", raw.smtp_user, now)
	seed("smtp_password", raw.smtp_password, now)
	seed("smtp_from", raw.smtp_from, now)
	seed("smtp_tls", normalize_smtp_tls(raw.smtp_tls), now)
}

settings_seed_defaults :: proc() {
	settings_seed_defaults_raw()
	settings_cache_invalidate()
}

settings_write_from_config :: proc(cfg: Runtime_Config, setup_complete: bool) -> bool {
	ok := true
	ok = setting_put("setup_complete", setup_complete ? "true" : "false") && ok
	ok = setting_put("site_name", cfg.site_name) && ok
	ok = setting_put("base_url", cfg.base_url) && ok
	ok = setting_put("site_tagline", cfg.site_tagline) && ok
	ok = setting_put("site_description", cfg.site_description) && ok
	ok = setting_put("comments_enabled", cfg.comments_enabled ? "true" : "false") && ok
	ok = setting_put("claps_enabled", cfg.claps_enabled ? "true" : "false") && ok
	ok = setting_put("analytics_enabled", cfg.analytics_enabled ? "true" : "false") && ok
	ok = setting_put("prefetch_enabled", cfg.prefetch_enabled ? "true" : "false") && ok
	ok = setting_put("registration_mode", normalize_registration_mode(cfg.registration_mode)) && ok
	ok = setting_put("public_theme", normalize_public_theme(cfg.public_theme)) && ok
	ok = setting_put("locale", normalize_locale(cfg.locale)) && ok
	ok = setting_put("smtp_host", cfg.smtp_host) && ok
	ok = setting_put("smtp_port", cfg.smtp_port) && ok
	ok = setting_put("smtp_user", cfg.smtp_user) && ok
	if len(cfg.smtp_password) > 0 do ok = setting_put("smtp_password", cfg.smtp_password) && ok
	ok = setting_put("smtp_from", cfg.smtp_from) && ok
	ok = setting_put("smtp_tls", normalize_smtp_tls(cfg.smtp_tls)) && ok
	return ok
}

// ---------------- SQLite session backend (replaces sessions.tsv) ----------------

session_db_put :: proc(ctx: rawptr, id, value: string, expires_at: i64) -> bool {
	_ = ctx
	if !db_ensure() do return false
	stmt := db_prepare("INSERT INTO sessions (id, value, expires_at, created_at) VALUES (?1, ?2, ?3, ?4) ON CONFLICT(id) DO UPDATE SET value = excluded.value, expires_at = excluded.expires_at")
	if stmt == nil do return false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, id)
	stmt_bind_text(stmt, 2, value)
	_ = sqlite3_bind_int64(stmt, 3, expires_at)
	_ = sqlite3_bind_int64(stmt, 4, time.time_to_unix(time.now()))
	return sqlite3_step(stmt) == SQLITE_DONE
}

session_db_get :: proc(ctx: rawptr, id: string, now: i64, allocator: runtime.Allocator) -> (string, bool) {
	_ = ctx
	if !db_ensure() do return "", false
	stmt := db_prepare("SELECT value, expires_at FROM sessions WHERE id = ?1")
	if stmt == nil do return "", false
	stmt_bind_text(stmt, 1, id)
	value := ""
	found := false
	expires := i64(0)
	if sqlite3_step(stmt) == SQLITE_ROW {
		found = true
		value = stmt_col_text_dup(stmt, 0, allocator)
		expires = sqlite3_column_int64(stmt, 1)
	}
	_ = sqlite3_finalize(stmt)
	if !found do return "", false
	if expires < now {
		session_db_revoke(nil, id)
		return "", false
	}
	return value, true
}

session_db_revoke :: proc(ctx: rawptr, id: string) -> bool {
	_ = ctx
	if !db_ensure() do return false
	stmt := db_prepare("DELETE FROM sessions WHERE id = ?1")
	if stmt == nil do return false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, id)
	return sqlite3_step(stmt) == SQLITE_DONE && sqlite3_changes(g_db) > 0
}

session_db_prune :: proc(ctx: rawptr, now: i64) {
	_ = ctx
	if !db_ensure() do return
	stmt := db_prepare("DELETE FROM sessions WHERE expires_at < ?1")
	if stmt == nil do return
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, now)
	_ = sqlite3_step(stmt)
}
