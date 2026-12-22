package api_logout

import hg "huginn:core"
import app "muninn:lib"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .POST {
		server.respond_text(res, 405, "method not allowed")
		return
	}
	server.session_store_logout(req, res, app.SESSION_COOKIE, server.Cookie_Options{
		path      = "/",
		http_only = true,
		secure    = app.session_cookie_secure(),
		same_site = "Lax",
	})
	server.respond_redirect(res, "/")
}
