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
	allowed, retry_after := app.presence_check_rate(uid)
	if !allowed {
		server.set_header(res, "Retry-After", app.i64_string(i64(retry_after)))
		body := strings.concatenate([]string{`{"ok":false,"error":"rate limited","retry_after":`, app.i64_string(i64(retry_after)), `}`}, context.allocator)
		server.respond_json(res, 429, body)
		return
	}
	fd := hg.parse_form(req.body)
	tab_id := strings.trim_space(hg.form_get(&fd, "tab_id"))
	if len(tab_id) == 0 do tab_id = "default"
	if len(tab_id) > 80 do tab_id = tab_id[:80]

	// List mode: up to 50 visible story ids, viewers only (editing=false).
	if resources_raw := strings.trim_space(hg.form_get(&fd, "resources")); len(resources_raw) > 0 {
		accessible: [50]i64
		accessible_count := 0
		parts := strings.split(resources_raw, ",")
		for part in parts {
			if accessible_count >= len(accessible) do break
			raw := strings.trim_space(part)
			sid, sok := app.parse_i64(raw)
			if !sok || sid <= 0 do continue
			dup := false
			for j := 0; j < accessible_count; j += 1 {
				if accessible[j] == sid do dup = true
			}
			if dup do continue
			story, exists := app.get_story(sid)
			if !exists do continue
			if story.status != "published" && !app.can_edit_story(uid, sid) do continue
			accessible[accessible_count] = sid
			accessible_count += 1
		}
		if hg.form_get(&fd, "leave") == "1" {
			for j := 0; j < accessible_count; j += 1 {
				app.presence_leave(accessible[j], uid, tab_id)
			}
			server.respond_json(res, 200, `{"ok":true,"left":true}`)
			return
		}
		for j := 0; j < accessible_count; j += 1 {
			app.presence_touch(user, accessible[j], tab_id, false)
		}
		server.respond_json(res, 200, app.presence_list_json(accessible[:accessible_count], uid))
		return
	}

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
