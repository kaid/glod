package data

import hg "huginn:core"
import app "muninn:lib"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .GET {
		server.respond_json(res, 405, `{"ok":false}`)
		return
	}
	role := server.get_local(req, "role")
	if !app.is_admin_role(role) {
		server.respond_json(res, 403, `{"ok":false,"error":"forbidden"}`)
		return
	}
	days := app.analytics_days_from_query(req.query)
	server.respond_json(res, 200, app.analytics_snapshot_json(days))
}
