package api_autosave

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
	id_raw := hg.form_get(&fd, "id")
	title := hg.form_get(&fd, "title")
	subtitle := hg.form_get(&fd, "subtitle")
	tags_raw := hg.form_get(&fd, "tags")
	body := app.editor_html(hg.form_get(&fd, "body"))
	cover_image := hg.form_get(&fd, "cover_image")
	id, _ := app.parse_i64(id_raw)
	_ = hg.form_get(&fd, "tab_id")

	if id > 0 {
		if lease, has := app.presence_lease_for(id); has && lease.user_id != uid {
			holder := lease.display_name
			if len(holder) == 0 do holder = lease.username
			if len(holder) == 0 do holder = "Another editor"
			msg := strings.concatenate([]string{holder, " is editing this story. Take over to continue."}, context.allocator)
			server.respond_json(res, 409, strings.concatenate([]string{
				`{"ok":false,"conflict":true,"holder":"`, app.json_escape(holder), `","error":"`, app.json_escape(msg), `"}`,
			}, context.allocator))
			return
		}
	}

	story_id := id
	err := ""
	if id <= 0 {
		story_id, err = app.create_draft(uid, title, body)
	} else {
		err = app.update_story_content(id, uid, title, body)
	}
	if len(err) > 0 {
		msg := app.json_escape(err)
		server.respond_json(res, 400, strings.concatenate([]string{`{"ok":false,"error":"`, msg, `"}`}, context.allocator))
		return
	}
	if story_id > 0 {
		_ = app.update_story_cover(story_id, uid, cover_image)
		_ = app.update_story_subtitle(story_id, uid, subtitle)
		_ = app.set_story_tags(story_id, uid, tags_raw)
	}
	server.respond_json(res, 200, strings.concatenate([]string{`{"ok":true,"id":`, app.i64_string(story_id), `}`}, context.allocator))
}
