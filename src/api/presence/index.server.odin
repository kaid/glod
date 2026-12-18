package api_presence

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
	user, found := app.find_user_by_id(uid)
	if !found {
		server.respond_json(res, 401, `{"ok":false,"error":"account not found"}`)
		return
	}
	fd := hg.parse_form(req.body)
	sid, sok := app.parse_i64(hg.form_get(&fd, "story_id"))
	if !sok || sid <= 0 {
		server.respond_json(res, 400, `{"ok":false,"error":"invalid story"}`)
		return
	}
	story, exists := app.get_story(sid)
	if !exists {
		server.respond_json(res, 404, `{"ok":false,"error":"story not found"}`)
		return
	}
	if story.status != "published" && !app.can_edit_story(uid, sid) {
		server.respond_json(res, 403, `{"ok":false,"error":"forbidden"}`)
		return
	}
	tab_id := strings.trim_space(hg.form_get(&fd, "tab_id"))
	if len(tab_id) == 0 do tab_id = "default"
	if len(tab_id) > 80 do tab_id = tab_id[:80]
	if hg.form_get(&fd, "leave") == "1" {
		app.presence_leave(sid, uid, tab_id)
		server.respond_json(res, 200, app.presence_json(sid, uid))
		return
	}
	editing := hg.form_get(&fd, "editing") != "0"
	app.presence_touch(user, sid, tab_id, editing)
	if hg.form_get(&fd, "release_lease") == "1" {
		app.presence_release_lease(sid, uid, tab_id)
	} else if hg.form_get(&fd, "wants_lease") == "1" {
		app.presence_acquire_lease(user, sid, tab_id, hg.form_get(&fd, "takeover") == "1")
	}
	server.respond_json(res, 200, app.presence_json(sid, uid))
}
