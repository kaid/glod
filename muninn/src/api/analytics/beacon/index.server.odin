package beacon

import hg "huginn:core"
import app "muninn:lib"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .POST {
		server.respond_json(res, 405, `{"ok":false,"error":"method not allowed"}`)
		return
	}
	if !app.analytics_record_event(req, res) {
		server.respond_json(res, 400, `{"ok":false}`)
		return
	}
	server.respond_json(res, 200, `{"ok":true}`)
}
