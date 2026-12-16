package api_echo

import hg "huginn:core"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .POST {
		server.respond_text(res, 405, "method not allowed")
		return
	}
	server.respond_text(res, 200, string(req.body))
}
