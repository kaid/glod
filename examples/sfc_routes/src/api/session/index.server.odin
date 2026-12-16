package api_session

import hg "huginn:core"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	email, ok := server.session_store_get(req, "subscribed_email")
	if !ok || len(email) == 0 {
		server.respond_text(res, 200, "anonymous")
		return
	}
	server.respond_text(res, 200, email)
}
