package api_count

import hg "huginn:core"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = req
	_ = params
	server.respond_text(res, 200, "7")
}
