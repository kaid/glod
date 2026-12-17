package api_claps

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
	fd := hg.parse_form(req.body)
	sid, sok := app.parse_i64(hg.form_get(&fd, "story_id"))
	if !sok || sid <= 0 {
		server.respond_json(res, 400, `{"ok":false,"error":"invalid story"}`)
		return
	}
	count := int(app.parse_i64_or_zero(hg.form_get(&fd, "count")))
	if count < 1 do count = 1
	total, mine, err := app.add_clap(sid, uid, count)
	if len(err) > 0 {
		msg := app.json_escape(err)
		server.respond_json(res, 400, strings.concatenate([]string{`{"ok":false,"error":"`, msg, `"}`}, context.allocator))
		return
	}
	body := strings.concatenate([]string{
		`{"ok":true,"total":`, app.i64_string(i64(total)),
		`,"mine":`, app.i64_string(i64(mine)),
		`,"max":`, app.i64_string(i64(app.CLAP_MAX)),
		`}`,
	}, context.allocator)
	server.respond_json(res, 200, body)
}
