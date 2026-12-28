package site_icon_svg

import hg "huginn:core"
import app "muninn:lib"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .GET && req.method != .HEAD {
		server.respond_text(res, 405, "method not allowed")
		return
	}
	server.set_header(res, "Content-Type", "image/svg+xml; charset=utf-8")
	server.set_header(res, "Cache-Control", "no-cache")
	res.status = 200
	res.body = transmute([]u8)app.site_default_icon_svg()
}
