package api_subscribe

import "core:strings"
import hg "huginn:core"
import server "huginn:server"


handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .POST {
		server.respond_text(res, 405, "method not allowed")
		return
	}
	fd := hg.parse_form(req.body)
	email := hg.form_get(&fd, "email")
	if len(email) == 0 {
		server.respond_text(res, 400, "missing email")
		return
	}
	msg := strings.concatenate([]string{"subscribed: ", email})
	server.respond_text(res, 200, msg)
	server.session_store_rotate_cookie(req, res, "subscribed_email", email, 3600, server.Cookie_Options{
		path      = "/",
		http_only = true,
		same_site = "Lax",
	})
}
