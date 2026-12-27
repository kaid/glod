// Auth session helper shared by core login and compile-time auth extensions.
#+build !js
package app

import server "huginn:server"

// Issue a standard Muninn session cookie after an extension authenticates a
// user (OAuth callback, SMS code verification, password upgrade, ...).
login_user_session :: proc(req: ^server.Request, res: ^server.Response, user_id: i64, audit_action := "login") {
	if user_id <= 0 || res == nil do return
	if u, ok := find_user_by_id(user_id); !ok || u.disabled do return
	if len(audit_action) > 0 do record_audit(user_id, audit_action, "user", user_id)
	server.session_store_rotate_cookie(req, res, SESSION_COOKIE, i64_string(user_id), SESSION_MAX_AGE, server.Cookie_Options{
		path      = "/",
		http_only = true,
		secure    = session_cookie_secure(),
		same_site = "Lax",
	})
}
