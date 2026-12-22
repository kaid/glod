package api_hello

import hg "huginn:core"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .GET {
		server.respond_text(res, 405, "method not allowed")
		return
	}
	server.respond_json(res, 200, `{"message":"hello from huginn api"}`)
}
