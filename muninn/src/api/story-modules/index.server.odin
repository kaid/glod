package api_story_modules

import "core:fmt"
import "core:strings"
import hg "huginn:core"
import app "muninn:lib"
import ext "muninn:ext"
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
	strings.write_string(&b, `,"disabled":`)
	strings.write_string(&b, m.disabled ? "true" : "false")
	strings.write_string(&b, `,"updated_at":`)
	fmt.sbprintf(&b, "%d", m.updated_at)
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

field_kind_name :: proc(kind: ext.Field_Kind) -> string {
	switch kind {
	case .Text: return "text"
	case .Textarea: return "textarea"
	case .Number: return "number"
	case .Scale: return "scale"
	case .Select: return "select"
	case .Toggle: return "toggle"
	case .List: return "list"
	case .Group: return "group"
	case .Image: return "image"
	case .Item_Ref: return "item_ref"
	}
	return "text"
}

field_def_json :: proc(b: ^strings.Builder, f: ext.Field_Def) {
	strings.write_string(b, `{"name":`)
	json_string(b, f.name)
	strings.write_string(b, `,"label":`)
	json_string(b, f.label)
	strings.write_string(b, `,"kind":`)
	json_string(b, field_kind_name(f.kind))
	strings.write_string(b, `,"required":`)
	strings.write_string(b, f.required ? "true" : "false")
	strings.write_string(b, `,"default_json":`)
	json_string(b, f.default_json)
	strings.write_string(b, `,"min":`)
	fmt.sbprintf(b, "%g", f.min_value)
	strings.write_string(b, `,"max":`)
	fmt.sbprintf(b, "%g", f.max_value)
	strings.write_string(b, `,"step":`)
	fmt.sbprintf(b, "%g", f.step)
	strings.write_string(b, `,"max_items":`)
	fmt.sbprintf(b, "%d", f.max_items)
	if len(f.preview) > 0 {
		strings.write_string(b, `,"preview":`)
		json_string(b, f.preview)
	}
	options := f.options
	if f.options_proc != nil do options = f.options_proc()
	strings.write_string(b, `,"options":[`)
	for opt, i in options {
		if i > 0 do strings.write_byte(b, ',')
		strings.write_string(b, `{"value":`)
		json_string(b, opt.value)
		strings.write_string(b, `,"label":`)
		json_string(b, opt.label)
		strings.write_byte(b, '}')
	}
	strings.write_string(b, `],"fields":[`)
	for sub, i in f.fields {
		if i > 0 do strings.write_byte(b, ',')
		field_def_json(b, sub)
	}
	strings.write_string(b, `]}`)
}

module_def_json :: proc(def: ext.Module_Def) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"id":`)
	json_string(&b, def.id)
	strings.write_string(&b, `,"name":`)
	json_string(&b, def.name)
	strings.write_string(&b, `,"schema_version":`)
	fmt.sbprintf(&b, "%d", def.schema_version)
	strings.write_string(&b, `,"cardinality":`)
	json_string(&b, def.cardinality == .Single ? "single" : "multi")
	strings.write_string(&b, `,"default_enabled":`)
	strings.write_string(&b, def.default_enabled ? "true" : "false")
	strings.write_string(&b, `,"hosts":[`)
	for h, i in def.hosts {
		if i > 0 do strings.write_byte(&b, ',')
		json_string(&b, h == .Attachment ? "attachment" : "content")
	}
	strings.write_string(&b, `],"placements":[`)
	for placement, i in def.placements {
		if i > 0 do strings.write_byte(&b, ',')
		json_string(&b, placement)
	}
	strings.write_string(&b, `],"fields":[`)
	for f, i in def.fields {
		if i > 0 do strings.write_byte(&b, ',')
		field_def_json(&b, f)
	}
	strings.write_string(&b, `]}`)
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
		story_raw := strings.trim_space(app.theme_query_param(req.query, "story_id"))
		story_id := i64(0)
		if len(story_raw) > 0 {
			parsed, sok := app.parse_i64(story_raw)
			if !sok || parsed < 0 {
				server.respond_json(res, 400, `{"ok":false,"error":"story_id is required"}`)
				return
			}
			story_id = parsed
		}
		if story_id > 0 && !app.can_edit_story(uid, story_id) {
			server.respond_json(res, 403, `{"ok":false,"error":"forbidden"}`)
			return
		}
		mods := make([]app.Module_Instance, 0)
		if story_id > 0 do mods = app.list_story_modules(story_id)
		b := strings.builder_make()
		strings.write_string(&b, `{"ok":true,"modules":[`)
		for m, i in mods {
			if i > 0 do strings.write_byte(&b, ',')
			strings.write_string(&b, module_json(m))
		}
		strings.write_string(&b, `],"definitions":[`)
		first_def := true
		for def in ext.list_modules() {
			if !ext.module_allows_host(def, ext.Module_Host_Attachment) do continue
			if !first_def do strings.write_byte(&b, ',')
			first_def = false
			strings.write_string(&b, module_def_json(def))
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
	if intent == "disabled" {
		mod_id := hg.form_get(&fd, "id")
		disabled_val := strings.to_lower(strings.trim_space(hg.form_get(&fd, "disabled")))
		disabled := disabled_val == "1" || disabled_val == "true"
		err := app.set_story_module_disabled(uid, story_id, mod_id, disabled)
		if len(err) > 0 {
			server.respond_json(res, 400, error_json(err))
			return
		}
		server.respond_json(res, 200, `{"ok":true}`)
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
	disabled_val := strings.to_lower(strings.trim_space(hg.form_get(&fd, "disabled")))
	disabled := disabled_val == "1" || disabled_val == "true"
	id, err := app.save_story_module(
		uid, story_id,
		hg.form_get(&fd, "id"),
		hg.form_get(&fd, "host"),
		hg.form_get(&fd, "module_type"),
		hg.form_get(&fd, "placement"),
		hg.form_get(&fd, "data_json"),
		sv, pos, disabled,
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

