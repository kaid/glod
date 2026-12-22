package uploads_files

import hg "huginn:core"
import app "muninn:lib"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	if req.method != .GET && req.method != .HEAD {
		server.respond_text(res, 405, "method not allowed")
		return
	}
	lreq := hg.Load_Request{params = params}
	name := hg.load_param(&lreq, "file")
	data, ctype, ok := app.read_upload(name)
	if !ok {
		server.respond_text(res, 404, "not found")
		return
	}
	server.set_header(res, "Content-Type", ctype)
	server.set_header(res, "Cache-Control", "public, max-age=31536000, immutable")
	server.set_header(res, "X-Content-Type-Options", "nosniff")
	res.status = 200
	res.body = data
}
