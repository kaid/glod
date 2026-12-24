// User identities (OAuth/SMS/legacy provider links) and auth session helpers
// used by core login flows and compile-time auth extensions.
#+build !js
package app

import "core:crypto"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:time"
import server "huginn:server"

User_Identity :: struct {
	user_id:      i64,
	provider:     string,
	subject:      string,
	profile_json: string,
	created_at:   i64,
	last_used_at: i64,
}

identity_provider_valid :: proc(provider: string) -> bool {
	if len(provider) == 0 || len(provider) > 80 do return false
	for i in 0..<len(provider) {
		c := provider[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.'
		if !ok do return false
	}
	return true
}

identity_subject_valid :: proc(subject: string) -> bool {
	if len(subject) == 0 || len(subject) > 200 do return false
	for i in 0..<len(subject) {
		if subject[i] < 32 || subject[i] == 127 do return false
	}
	return true
}

find_user_id_by_identity :: proc(provider, subject: string) -> (i64, bool) {
	if !identity_provider_valid(provider) || !identity_subject_valid(subject) do return 0, false
	stmt := db_prepare("SELECT user_id FROM user_identities WHERE provider = ?1 AND subject = ?2")
	if stmt == nil do return 0, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, provider)
	stmt_bind_text(stmt, 2, subject)
	if sqlite3_step(stmt) != SQLITE_ROW do return 0, false
	return sqlite3_column_int64(stmt, 0), true
}

link_user_identity :: proc(user_id: i64, provider, subject: string, profile_json := "{}") -> string {
	if user_id <= 0 do return "Not signed in."
	if !identity_provider_valid(provider) do return "Invalid identity provider."
	if !identity_subject_valid(subject) do return "Invalid identity subject."
	if _, ok := find_user_by_id(user_id); !ok do return "User not found."
	profile := strings.trim_space(profile_json)
	if len(profile) == 0 do profile = "{}"
	if len(profile) > 16 * 1024 do return "Identity profile is too large."
	if _, err := json.parse_string(profile, .JSON, true, context.temp_allocator); err != nil do return "Identity profile must be valid JSON."
	if owner, exists := find_user_id_by_identity(provider, subject); exists && owner != user_id {
		return "This identity is already linked to another account."
	}
	now := time.time_to_unix(time.now())
	stmt := db_prepare("INSERT INTO user_identities (user_id, provider, subject, profile_json, created_at, last_used_at) VALUES (?1, ?2, ?3, ?4, ?5, ?5) ON CONFLICT(provider, subject) DO UPDATE SET profile_json = excluded.profile_json, last_used_at = excluded.last_used_at")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	stmt_bind_text(stmt, 2, provider)
	stmt_bind_text(stmt, 3, subject)
	stmt_bind_text(stmt, 4, profile)
	_ = sqlite3_bind_int64(stmt, 5, now)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not link identity."
	return ""
}

unlink_user_identity :: proc(user_id: i64, provider, subject: string) -> string {
	if user_id <= 0 do return "Not signed in."
	stmt := db_prepare("DELETE FROM user_identities WHERE user_id = ?1 AND provider = ?2 AND subject = ?3")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	stmt_bind_text(stmt, 2, provider)
	stmt_bind_text(stmt, 3, subject)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not unlink identity."
	return ""
}

touch_user_identity :: proc(provider, subject: string) {
	if !identity_provider_valid(provider) || !identity_subject_valid(subject) do return
	stmt := db_prepare("UPDATE user_identities SET last_used_at = ?1 WHERE provider = ?2 AND subject = ?3")
	if stmt == nil do return
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, time.time_to_unix(time.now()))
	stmt_bind_text(stmt, 2, provider)
	stmt_bind_text(stmt, 3, subject)
	_ = sqlite3_step(stmt)
}

list_user_identities :: proc(user_id: i64) -> []User_Identity {
	out := make([dynamic]User_Identity, 0, 4)
	if user_id <= 0 do return out[:]
	stmt := db_prepare("SELECT user_id, provider, subject, profile_json, created_at, last_used_at FROM user_identities WHERE user_id = ?1 ORDER BY created_at ASC, provider ASC, subject ASC")
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, User_Identity{
			user_id = sqlite3_column_int64(stmt, 0),
			provider = stmt_col_text(stmt, 1),
			subject = stmt_col_text(stmt, 2),
			profile_json = stmt_col_text(stmt, 3),
			created_at = sqlite3_column_int64(stmt, 4),
			last_used_at = sqlite3_column_int64(stmt, 5),
		})
	}
	return out[:]
}

// Issue a standard Muninn session cookie after an extension authenticates a
// user (OAuth callback, SMS code verification, legacy password upgrade, ...).
login_user_session :: proc(req: ^server.Request, res: ^server.Response, user_id: i64, audit_action := "login") {
	if user_id <= 0 || res == nil do return
	if len(audit_action) > 0 do record_audit(user_id, audit_action, "user", user_id)
	server.session_store_rotate_cookie(req, res, SESSION_COOKIE, i64_string(user_id), SESSION_MAX_AGE, server.Cookie_Options{
		path      = "/",
		http_only = true,
		secure    = session_cookie_secure(),
		same_site = "Lax",
	})
}

// Create a reader account for a first-contact external identity. The caller
// should ensure the identity is not already linked and choose a unique username.
create_identity_user :: proc(provider, subject, nickname: string) -> (user_id: i64, err: string) {
	if !identity_provider_valid(provider) || !identity_subject_valid(subject) do return 0, "Invalid identity."
	if uid, ok := find_user_id_by_identity(provider, subject); ok do return uid, ""
	rnd: [16]u8
	crypto.rand_bytes(rnd[:])
	base_b := strings.builder_make()
	raw_nick := strings.trim_space(nickname)
	for i in 0..<len(raw_nick) {
		c := raw_nick[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
		if ok && strings.builder_len(base_b) < 16 do strings.write_byte(&base_b, c)
	}
	base_username := strings.to_string(base_b)
	if len(base_username) < 3 do base_username = fmt.tprintf("user_%s", hex_encode(rnd[:4]))
	username := base_username
	n := 1
	for {
		if valid_username(username) {
			if _, exists := find_user_by_username(username); !exists do break
		}
		n += 1
		suffix := fmt.tprintf("%d", n)
		trim_len := len(base_username)
		if trim_len + len(suffix) > 24 do trim_len = 24 - len(suffix)
		if trim_len < 3 do trim_len = 3
		username = fmt.tprintf("%s%s", base_username[:trim_len], suffix)
	}
	display := strings.trim_space(nickname)
	if len(display) == 0 do display = username
	if len(display) > 80 do display = display[:80]
	// Random unguessable password: the account signs in through its identity
	// until the user sets a password.
	password := fmt.tprintf("oauth-%s-%d", hex_encode(rnd[:]), time.time_to_unix(time.now()))
	id, cerr := create_user(username, display, password)
	if len(cerr) > 0 do return 0, cerr
	if lerr := link_user_identity(id, provider, subject, "{}"); len(lerr) > 0 do return 0, lerr
	return id, ""
}
