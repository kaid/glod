package api_story_modules

import "core:fmt"
import "core:strings"
import hg "huginn:core"
import app "muninn:lib"
import server "huginn:server"

json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	strings.write_string(b, app.json_escape(s))
	strings.write_byte(b, '"')
}

error_json :: proc(msg: string) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"ok":false,"error":`)
	json_string(&b, msg)
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

module_json :: proc(m: app.Module_Instance) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"id":`)
	json_string(&b, m.id)
	strings.write_string(&b, `,"story_id":`)
	fmt.sbprintf(&b, "%d", m.story_id)
	strings.write_string(&b, `,"host":`)
	json_string(&b, m.host)
	strings.write_string(&b, `,"module_type":`)
	json_string(&b, m.module_type)
	strings.write_string(&b, `,"schema_version":`)
	fmt.sbprintf(&b, "%d", m.schema_version)
	strings.write_string(&b, `,"placement":`)
	json_string(&b, m.placement)
	strings.write_string(&b, `,"position":`)
	fmt.sbprintf(&b, "%d", m.position)
	strings.write_string(&b, `,"data_json":`)
	json_string(&b, m.data_json)
	strings.write_string(&b, `,"created_at":`)
	fmt.sbprintf(&b, "%d", m.created_at)
	strings.write_string(&b, `,"updated_at":`)
	fmt.sbprintf(&b, "%d", m.updated_at)
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	uid_raw := server.get_local(req, "uid")
	uid, uok := app.parse_i64(uid_raw)
	if !uok || uid <= 0 {
		server.respond_json(res, 401, `{"ok":false,"error":"not signed in"}`)
		return
	}
	if req.method == .GET {
		story_id, sok := app.parse_i64(strings.trim_space(app.theme_query_param(req.query, "story_id")))
		if !sok || story_id <= 0 {
			server.respond_json(res, 400, `{"ok":false,"error":"story_id is required"}`)
			return
		}
		if !app.can_edit_story(uid, story_id) {
			server.respond_json(res, 403, `{"ok":false,"error":"forbidden"}`)
			return
		}
		mods := app.list_story_modules(story_id)
		b := strings.builder_make()
		strings.write_string(&b, `{"ok":true,"modules":[`)
		for m, i in mods {
			if i > 0 do strings.write_byte(&b, ',')
			strings.write_string(&b, module_json(m))
		}
		strings.write_string(&b, `]}`)
		server.respond_json(res, 200, strings.to_string(b))
		return
	}
	if req.method != .POST {
		server.respond_json(res, 405, `{"ok":false,"error":"method not allowed"}`)
		return
	}
	fd := hg.parse_form(req.body)
	defer hg.form_destroy(&fd)
	intent := hg.form_get(&fd, "intent")
	story_id, sok := app.parse_i64(hg.form_get(&fd, "story_id"))
	if !sok || story_id <= 0 {
		server.respond_json(res, 400, `{"ok":false,"error":"story_id is required"}`)
		return
	}
	if !app.can_edit_story(uid, story_id) {
		server.respond_json(res, 403, `{"ok":false,"error":"forbidden"}`)
		return
	}
	if intent == "delete" {
		mod_id := hg.form_get(&fd, "id")
		err := app.delete_story_module(uid, story_id, mod_id)
		if len(err) > 0 {
			server.respond_json(res, 400, error_json(err))
			return
		}
		server.respond_json(res, 200, `{"ok":true}`)
		return
	}
	if intent != "save" && intent != "" {
		server.respond_json(res, 400, `{"ok":false,"error":"unknown intent"}`)
		return
	}
	sv := int(app.parse_i64_or_zero(hg.form_get(&fd, "schema_version")))
	pos := int(app.parse_i64_or_zero(hg.form_get(&fd, "position")))
	id, err := app.save_story_module(
		uid, story_id,
		hg.form_get(&fd, "id"),
		hg.form_get(&fd, "host"),
		hg.form_get(&fd, "module_type"),
		hg.form_get(&fd, "placement"),
		hg.form_get(&fd, "data_json"),
		sv, pos,
	)
	if len(err) > 0 {
		server.respond_json(res, 400, error_json(err))
		return
	}
	b := strings.builder_make()
	strings.write_string(&b, `{"ok":true,"id":`)
	json_string(&b, id)
	strings.write_byte(&b, '}')
	server.respond_json(res, 200, strings.to_string(b))
}

