package api_uploads

import "core:fmt"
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
	if app.upload_rate_limited(uid) {
		server.respond_json(res, 429, `{"ok":false,"error":"upload limit reached; try again later"}`)
		return
	}
	max_bytes := app.max_upload_bytes()
	if len(req.body) > max_bytes {
		msg := fmt.tprintf("image must be under %dMB", max_bytes / (1024 * 1024))
		server.respond_json(res, 413, strings.concatenate([]string{`{"ok":false,"error":"`, app.json_escape(msg), `"}`}, context.allocator))
		return
	}
	ext, _, ok := app.detect_image(req.body)
	if !ok {
		server.respond_json(res, 400, `{"ok":false,"error":"unsupported image format (use png, jpg, webp, or gif)"}`)
		return
	}
	result, err := app.save_upload(uid, req.body, ext)
	if len(err) > 0 {
		msg := app.json_escape(err)
		server.respond_json(res, 500, strings.concatenate([]string{`{"ok":false,"error":"`, msg, `"}`}, context.allocator))
		return
	}
	server.respond_json(res, 200, app.upload_result_json(result))
}
