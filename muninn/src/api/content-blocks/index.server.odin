package api_content_blocks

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

field_json :: proc(b: ^strings.Builder, f: ext.Field_Def) {
	strings.write_string(b, `{"name":`)
	json_string(b, f.name)
	strings.write_string(b, `,"label":`)
	json_string(b, f.label)
	strings.write_string(b, `,"kind":`)
	json_string(b, field_kind_name(f.kind))
	strings.write_string(b, `,"required":`)
	strings.write_string(b, f.required ? "true" : "false")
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
	strings.write_string(b, `,"options":[`)
	for opt, i in f.options {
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
		field_json(b, sub)
	}
	strings.write_string(b, `]}`)
}

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .GET {
		server.respond_json(res, 405, `{"ok":false,"error":"method not allowed"}`)
		return
	}
	uid_raw := server.get_local(req, "uid")
	uid, uok := app.parse_i64(uid_raw)
	if !uok || uid <= 0 {
		server.respond_json(res, 401, `{"ok":false,"error":"not signed in"}`)
		return
	}
	b := strings.builder_make()
	strings.write_string(&b, `{"ok":true,"blocks":[`)
	first := true
	for def in ext.list_content_blocks() {
		if def.read_only || def.locks_document || len(def.fields) == 0 do continue
		if !first do strings.write_byte(&b, ',')
		first = false
		strings.write_string(&b, `{"id":`)
		json_string(&b, def.id)
		strings.write_string(&b, `,"label":`)
		json_string(&b, def.label)
		strings.write_string(&b, `,"icon":`)
		json_string(&b, def.icon)
		strings.write_string(&b, `,"fields":[`)
		for f, i in def.fields {
			if i > 0 do strings.write_byte(&b, ',')
			field_json(&b, f)
		}
		strings.write_string(&b, `]}`)
	}
	strings.write_string(&b, `]}`)
	server.respond_json(res, 200, strings.to_string(b))
}
