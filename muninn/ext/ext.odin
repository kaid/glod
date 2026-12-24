// Public extension contract for Muninn modules.
//
// An extension package is compiled into the Muninn binary through huginc's
// [extensions] hook and exports:
//
//     register :: proc() {
//         ext.register_module(ext.Module_Def{...})
//     }
//
// Module definitions are shared by content-model blocks and story attachments;
// the host/placement/cardinality fields decide where a module may live and how
// many instances a story may have.
package muninn_ext

Module_Host_Content :: "content"
Module_Host_Attachment :: "attachment"

Placement_Content :: "content"
Placement_Sidebar :: "sidebar"
Placement_Header :: "header"
Placement_After_Body :: "after_body"
Placement_Badge :: "badge"

Module_Host :: enum u8 {
	Content,
	Attachment,
}

Cardinality :: enum u8 {
	Single,
	Multi,
}

Field_Kind :: enum u8 {
	Text,
	Textarea,
	Number,
	Scale,
	Select,
	Toggle,
	List,
	Group,
	Image,
	Item_Ref,
}

Select_Option :: struct {
	value: string,
	label: string,
}

// Declarative field description used by module editors and server validation.
// Values are JSON-native (string/number/bool/array/object) inside module data.
Field_Def :: struct {
	name:          string,
	label:         string,
	kind:          Field_Kind,
	required:      bool,
	default_json:  string,
	min_value:     f64,
	max_value:     f64,
	step:          f64,
	options:       []Select_Option,
	fields:        []Field_Def, // for Group / List item schemas
	max_items:     int,
}

Preset_Def :: struct {
	id:        string,
	label:     string,
	data_json: string,
}

Render_Context :: struct {
	story_id:    i64,
	story_title: string,
	module_id:   string,
	module_type: string,
	host:        string,
	placement:   string,
}

Render_Result :: struct {
	html:        string,
	used_assets: []string,
}

Module_Def :: struct {
	id:             string, // namespaced, e.g. "acme.radar_review"
	name:           string,
	schema_version: int,
	hosts:          []Module_Host,
	cardinality:    Cardinality,
	placements:     []string,
	fields:         []Field_Def,
	presets:        []Preset_Def,
	validate:       proc(data_json: string) -> string,
	migrate:        proc(from_version: int, data_json: string) -> string,
	render:         proc(ctx: ^Render_Context, data_json: string) -> Render_Result,
	on_saved:       proc(story_id: i64, module_id, module_type, data_json: string),
}

@(private = "file")
g_modules: [dynamic]Module_Def

@(private = "file")
clone_fields :: proc(fields: []Field_Def) -> []Field_Def {
	if len(fields) == 0 do return nil
	out := make([]Field_Def, len(fields))
	for f, i in fields {
		out[i] = f
		out[i].options = make([]Select_Option, len(f.options))
		copy(out[i].options, f.options)
		out[i].fields = clone_fields(f.fields)
	}
	return out
}

// Extension packages build their Module_Def in register() with slice literals;
// those literals may live on the stack, so the registry owns deep copies.
@(private = "file")
clone_module_def :: proc(def: Module_Def) -> Module_Def {
	out := def
	if len(def.hosts) > 0 {
		out.hosts = make([]Module_Host, len(def.hosts))
		copy(out.hosts, def.hosts)
	}
	if len(def.placements) > 0 {
		out.placements = make([]string, len(def.placements))
		copy(out.placements, def.placements)
	}
	out.fields = clone_fields(def.fields)
	if len(def.presets) > 0 {
		out.presets = make([]Preset_Def, len(def.presets))
		copy(out.presets, def.presets)
	}
	return out
}

register_module :: proc(def: Module_Def) {
	if len(def.id) == 0 do return
	if def.schema_version <= 0 do return
	for existing in g_modules {
		if existing.id == def.id do return
	}
	append(&g_modules, clone_module_def(def))
}

find_module :: proc(id: string) -> (Module_Def, bool) {
	for m in g_modules {
		if m.id == id do return m, true
	}
	return {}, false
}

list_modules :: proc() -> []Module_Def {
	return g_modules[:]
}

module_count :: proc() -> int {
	return len(g_modules)
}

module_allows_host :: proc(def: Module_Def, host: string) -> bool {
	if len(def.hosts) == 0 do return host == Module_Host_Attachment
	for h in def.hosts {
		if h == Module_Host.Content && host == Module_Host_Content do return true
		if h == Module_Host.Attachment && host == Module_Host_Attachment do return true
	}
	return false
}

module_allows_placement :: proc(def: Module_Def, placement: string) -> bool {
	if len(def.placements) == 0 do return true
	for p in def.placements {
		if p == placement do return true
	}
	return false
}
