package ext_assets_file

import "core:strings"
import hg "huginn:core"
import ext "muninn:ext"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	if req.method != .GET && req.method != .HEAD {
		server.respond_text(res, 405, "method not allowed")
		return
	}
	lreq := hg.Load_Request{params = params}
	name := hg.load_param(&lreq, "file")
	id := name
	if strings.has_suffix(id, ".js") do id = id[:len(id) - 3]
	content, ok := ext.find_workspace_script(id)
	if !ok {
		server.respond_text(res, 404, "not found")
		return
	}
	server.set_header(res, "Cache-Control", "no-cache")
	server.set_header(res, "X-Content-Type-Options", "nosniff")
	server.respond_text(res, 200, content, "application/javascript; charset=utf-8")
}
