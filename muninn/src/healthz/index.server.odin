package healthz

import hg "huginn:core"
import app "muninn:lib"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .GET && req.method != .HEAD {
		server.respond_json(res, 405, `{"ok":false,"error":"method not allowed"}`)
		return
	}
	ok, body := app.health_check()
	server.respond_json(res, ok ? 200 : 503, body)
}
