package api_media_replace

import "core:strings"
import hg "huginn:core"
import app "muninn:lib"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .POST {
		server.respond_json(res, 405, `{"ok":false,"error":"method not allowed"}`)
		return
	}
	uid_raw := server.get_local(req, "uid")
	uid, uok := app.parse_i64(uid_raw)
	if !uok || uid <= 0 {
		server.respond_json(res, 401, `{"ok":false,"error":"not signed in"}`)
		return
	}
	if len(req.body) == 0 {
		server.respond_json(res, 400, `{"ok":false,"error":"empty upload"}`)
		return
	}
	if len(req.body) > app.max_upload_bytes() {
		server.respond_json(res, 413, `{"ok":false,"error":"image too large"}`)
		return
	}
	lreq := hg.Load_Request{query = req.query}
	name := strings.trim_space(hg.load_query(&lreq, "name"))
	result, err := app.replace_media(name, uid, req.body)
	if len(err) > 0 {
		server.respond_json(res, 400, strings.concatenate([]string{`{"ok":false,"error":"`, app.json_escape(err), `"}`}, context.allocator))
		return
	}
	server.respond_json(res, 200, app.upload_result_json(result))
}
