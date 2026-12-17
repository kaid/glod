package app

import "core:strings"
import app "muninn:lib"
import server "huginn:server"

before_request :: proc(req: ^server.Request, res: ^server.Response) -> bool {
	app.ensure_runtime()
	if !server.guard_same_origin(req, res) do return true

	if uid_raw, ok := server.session_store_get(req, app.SESSION_COOKIE); ok && len(uid_raw) > 0 {
		if uid, iok := app.parse_i64(uid_raw); iok {
			if user, uok := app.find_user_by_id(uid); uok {
				server.set_local(req, "uid", app.i64_string(user.id))
				server.set_local(req, "username", user.username)
				server.set_local(req, "display_name", user.display_name)
				server.set_local(req, "role", user.role)
			}
		}
	}

	logged_in := len(server.get_local(req, "uid")) > 0
	if len(server.get_local(req, "uid")) > 0 {
		if strings.equal_fold(req.path, "/login") || strings.equal_fold(req.path, "/register") {
			server.respond_redirect(res, "/")
			return true
		}
	}
	role := server.get_local(req, "role")
	admin_path := strings.has_prefix(req.path, "/admin")
	needs_auth := strings.equal_fold(req.path, "/write") || strings.equal_fold(req.path, "/me") || strings.equal_fold(req.path, "/settings") || admin_path
	if needs_auth && !logged_in {
		server.respond_redirect(res, "/login")
		return true
	}
	if admin_path && logged_in {
		if !app.is_staff_role(role) {
			server.respond_redirect(res, "/")
			return true
		}
		if strings.equal_fold(req.path, "/admin/users") && !app.is_admin_role(role) {
			server.respond_redirect(res, "/admin")
			return true
		}
	}
	return false
}

after_response :: proc(req: ^server.Request, res: ^server.Response) {
	_ = req
	server.set_header(res, "X-Content-Type-Options", "nosniff")
	server.set_header(res, "X-Frame-Options", "DENY")
	server.set_header(res, "Referrer-Policy", "strict-origin-when-cross-origin")
}
