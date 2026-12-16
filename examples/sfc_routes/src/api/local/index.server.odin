package api_local

import hg "huginn:core"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	server.respond_text(res, 200, server.get_local(req, "slug"))
}
