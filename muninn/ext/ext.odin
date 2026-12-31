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

import "core:fmt"
import "core:slice"
import "core:strings"
import geo "huginn:geo"
import server "huginn:server"
import telemetry "huginn:telemetry"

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
	options_proc:  proc() -> []Select_Option, // dynamic choices (evaluated when module metadata is requested)
	fields:        []Field_Def, // for Group / List item schemas
	max_items:     int,
	preview:       string, // optional editor preview kind for list fields (e.g. "radar")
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
	default_enabled: bool,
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

// Extension hook invoked after core story tags are replaced so plugins that own
// derived/grouped tags can keep their tag memberships in sync.
Story_Tags_Hook :: proc(story_id: i64)

@(private = "file")
g_story_tags_hooks: [dynamic]Story_Tags_Hook

register_story_tags_hook :: proc(fn: Story_Tags_Hook) {
	if fn == nil do return
	append(&g_story_tags_hooks, fn)
}

run_story_tags_hooks :: proc(story_id: i64) {
	if story_id <= 0 do return
	for fn in g_story_tags_hooks do fn(story_id)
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

Module_Renderer_Proc :: proc(ctx: ^Render_Context, data_json: string) -> Render_Result

@(private = "file")
g_module_renderers: map[string]Module_Renderer_Proc

register_module_renderer :: proc(module_type: string, fn: Module_Renderer_Proc) {
	if len(module_type) == 0 || fn == nil do return
	if g_module_renderers == nil do g_module_renderers = make(map[string]Module_Renderer_Proc)
	g_module_renderers[strings.clone(module_type)] = fn
}

find_module_renderer :: proc(module_type: string) -> (Module_Renderer_Proc, bool) {
	if g_module_renderers == nil do return nil, false
	fn, ok := g_module_renderers[module_type]
	return fn, ok && fn != nil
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


// ---------------------------------------------------------------------------
// Middleware, extension routes, path resolution and permalink generation.
// These registries are populated from compile-time extension packages during
// startup (generated `_extensions_register()` call) and read by Muninn middleware.
// ---------------------------------------------------------------------------

Middleware_Phase :: enum u8 {
	After_Session,
	Before_Dispatch,
	After_Response,
}

Middleware_Context :: struct {
	req:     ^server.Request,
	res:     ^server.Response,
	user_id: i64,
	role:    string,
}

Middleware_Action :: enum u8 {
	Continue,
	Handled,
}

Middleware_Run :: #type proc(ctx: ^Middleware_Context) -> Middleware_Action

Middleware_Def :: struct {
	id:               string,
	phase:            Middleware_Phase,
	order:            int,
	path_prefixes:    []string,
	exclude_prefixes: []string,
	methods:          []server.Method,
	run:              Middleware_Run,
}

Route_Param :: struct {
	name:  string,
	value: string,
}

Route_Run :: #type proc(ctx: ^Middleware_Context, params: []Route_Param)

Route_Def :: struct {
	id:      string,
	method:  server.Method,
	pattern: string,
	order:   int,
	run:     Route_Run,
}

Path_Resolution_Kind :: enum u8 {
	Pass,
	Rewrite,
	Redirect,
}

Path_Resolution :: struct {
	kind:   Path_Resolution_Kind,
	target: string,
	status: int,
}

Path_Resolver_Run :: #type proc(ctx: ^Middleware_Context) -> Path_Resolution

Path_Resolver_Def :: struct {
	id:    string,
	order: int,
	run:   Path_Resolver_Run,
}

Link_Context :: struct {
	target_type: string,
	target_id:   i64,
	slug:        string,
	default_url: string,
}

Permalink_Run :: #type proc(ctx: ^Link_Context) -> string

Permalink_Def :: struct {
	id:    string,
	order: int,
	run:   Permalink_Run,
}

@(private = "file")
g_middlewares: [dynamic]Middleware_Def
@(private = "file")
g_routes: [dynamic]Route_Def
@(private = "file")
g_path_resolvers: [dynamic]Path_Resolver_Def
@(private = "file")
g_permalinks: [dynamic]Permalink_Def

@(private = "file")
clone_strings :: proc(values: []string) -> []string {
	if len(values) == 0 do return nil
	out := make([]string, len(values))
	for v, i in values do out[i] = strings.clone(v)
	return out
}

register_middleware :: proc(def: Middleware_Def) {
	if len(def.id) == 0 || def.run == nil do return
	for existing in g_middlewares {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	d.path_prefixes = clone_strings(def.path_prefixes)
	d.exclude_prefixes = clone_strings(def.exclude_prefixes)
	if len(def.methods) > 0 {
		d.methods = make([]server.Method, len(def.methods))
		copy(d.methods, def.methods)
	}
	append(&g_middlewares, d)
	slice.sort_by(g_middlewares[:], proc(a, b: Middleware_Def) -> bool {
		if a.phase != b.phase do return a.phase < b.phase
		if a.order != b.order do return a.order < b.order
		return a.id < b.id
	})
}

register_route :: proc(def: Route_Def) {
	if len(def.pattern) == 0 || def.run == nil do return
	for existing in g_routes {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	d.pattern = strings.clone(def.pattern)
	append(&g_routes, d)
	slice.sort_by(g_routes[:], proc(a, b: Route_Def) -> bool {
		if a.order != b.order do return a.order < b.order
		return a.id < b.id
	})
}

register_path_resolver :: proc(def: Path_Resolver_Def) {
	if len(def.id) == 0 || def.run == nil do return
	for existing in g_path_resolvers {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	append(&g_path_resolvers, d)
	slice.sort_by(g_path_resolvers[:], proc(a, b: Path_Resolver_Def) -> bool {
		if a.order != b.order do return a.order < b.order
		return a.id < b.id
	})
}

register_permalink :: proc(def: Permalink_Def) {
	if len(def.id) == 0 || def.run == nil do return
	for existing in g_permalinks {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	append(&g_permalinks, d)
	slice.sort_by(g_permalinks[:], proc(a, b: Permalink_Def) -> bool {
		if a.order != b.order do return a.order < b.order
		return a.id < b.id
	})
}

@(private = "file")
middleware_path_matches :: proc(def: Middleware_Def, path: string) -> bool {
	if len(def.path_prefixes) > 0 {
		matched := false
		for p in def.path_prefixes {
			if strings.has_prefix(path, p) do matched = true
		}
		if !matched do return false
	}
	for p in def.exclude_prefixes {
		if strings.has_prefix(path, p) do return false
	}
	return true
}

@(private = "file")
middleware_method_matches :: proc(def: Middleware_Def, method: server.Method) -> bool {
	if len(def.methods) == 0 do return true
	for m in def.methods do if m == method do return true
	return false
}

run_middleware_phase :: proc(phase: Middleware_Phase, req: ^server.Request, res: ^server.Response, user_id: i64, role: string) -> bool {
	if req == nil || res == nil do return false
	for def in g_middlewares {
		if def.phase != phase do continue
		if !middleware_method_matches(def, req.method) do continue
		if !middleware_path_matches(def, req.path) do continue
		ctx := Middleware_Context{req = req, res = res, user_id = user_id, role = role}
		if def.run(&ctx) == .Handled do return true
	}
	return false
}

@(private = "file")
path_is_reserved :: proc(path: string) -> bool {
	if strings.has_prefix(path, "/api/ext/") do return false
	if strings.has_prefix(path, "/api/") || strings.has_prefix(path, "/workspace") || strings.has_prefix(path, "/fragments/") ||
		strings.has_prefix(path, "/__huginn_") || strings.has_prefix(path, "/uploads/") || strings.has_prefix(path, "/themes/") {
		return true
	}
	exact := [?]string{"/healthz", "/feed.xml", "/sitemap.xml", "/favicon.ico", "/runes.css", "/huginn.js", "/app.wasm", "/icons.svg", "/andvari.js", "/bootstrap.js", "/theme.js", "/editor.js", "/interactions.js", "/media.js", "/presence.js", "/presence-list.js", "/admin-stories.js", "/setup.js", "/analytics.js", "/analytics-ui.js", "/telemetry-ui.js"}
	for p in exact do if strings.equal_fold(path, p) do return true
	return false
}

@(private = "file")
ext_route_match :: proc(pattern, path: string, out: []Route_Param) -> (n: int, ok: bool) {
	pi, si := 0, 0
	if pi < len(pattern) && pattern[pi] == '/' do pi += 1
	if si < len(path) && path[si] == '/' do si += 1
	for pi < len(pattern) || si < len(path) {
		pstart := pi
		for pi < len(pattern) && pattern[pi] != '/' do pi += 1
		pseg := pattern[pstart:pi]
		if pi < len(pattern) && pattern[pi] == '/' do pi += 1
		if len(pseg) == 0 do return 0, false
		if pseg[0] == '*' {
			if n >= len(out) do return 0, false
			out[n] = Route_Param{name = pseg[1:], value = path[si:]}
			return n + 1, true
		}
		sstart := si
		for si < len(path) && path[si] != '/' do si += 1
		sseg := path[sstart:si]
		if si < len(path) && path[si] == '/' do si += 1
		if pseg[0] == ':' {
			if len(sseg) == 0 || n >= len(out) do return 0, false
			out[n] = Route_Param{name = pseg[1:], value = sseg}
			n += 1
		} else if pseg != sseg {
			return 0, false
		}
	}
	return n, true
}

dispatch_routes :: proc(req: ^server.Request, res: ^server.Response, user_id: i64, role: string) -> bool {
	if req == nil || res == nil do return false
	if path_is_reserved(req.path) do return false
	params_buf: [8]Route_Param
	for def in g_routes {
		if def.method != server.Method.Unknown && def.method != req.method do continue
		n, ok := ext_route_match(def.pattern, req.path, params_buf[:])
		if !ok do continue
		ctx := Middleware_Context{req = req, res = res, user_id = user_id, role = role}
		def.run(&ctx, params_buf[:n])
		return true
	}
	return false
}

@(private = "file")
path_target_valid :: proc(target: string) -> bool {
	if len(target) == 0 || target[0] != '/' do return false
	if len(target) > 1 && target[1] == '/' do return false
	for i in 0..<len(target) {
		if target[i] < 32 || target[i] == 127 || target[i] == '\\' do return false
	}
	return true
}

resolve_request_path :: proc(req: ^server.Request, res: ^server.Response, user_id: i64, role: string) -> bool {
	if req == nil || res == nil do return false
	if path_is_reserved(req.path) do return false
	for def in g_path_resolvers {
		ctx := Middleware_Context{req = req, res = res, user_id = user_id, role = role}
		result := def.run(&ctx)
		if result.kind == .Rewrite {
			if !path_target_valid(result.target) do continue
			server.rewrite_path(req, result.target)
			return false
		}
		if result.kind == .Redirect {
			if !path_target_valid(result.target) do continue
			status := result.status
			if status < 300 || status > 399 do status = 302
			server.respond_redirect(res, result.target, status)
			return true
		}
	}
	return false
}

permalink_url :: proc(target_type: string, target_id: i64, slug, default_url: string) -> string {
	if len(g_permalinks) == 0 do return default_url
	ctx := Link_Context{target_type = target_type, target_id = target_id, slug = slug, default_url = default_url}
	for def in g_permalinks {
		value := strings.trim_space(def.run(&ctx))
		if len(value) == 0 do continue
		if path_target_valid(value) do return value
		if strings.has_prefix(value, "https://") || strings.has_prefix(value, "http://") do return value
	}
	return default_url
}

// ---------------------------------------------------------------------------
// Extension content blocks inside `stories.content_json`.
// Block JSON shape:
//   {"id":"...","type":"extension","block_type":"<registered id>",
//    "read_only":true?,"data":{...}}
// The core never interprets extension data; read_only blocks can be introduced
// only by trusted offline imports and are immutable through normal save paths.
// ---------------------------------------------------------------------------

Content_Block_Context :: struct {
	story_id:   i64,
	block_id:   string,
	block_type: string,
}

Content_Block_Def :: struct {
	id:              string,
	label:           string,
	read_only:       bool,
	locks_document:  bool,
	max_data_bytes:  int, // 0 => 64 KB default
	icon:            string,
	fields:          []Field_Def,
	validate:        proc(data_json: string) -> string,
	render:          proc(ctx: ^Content_Block_Context, data_json: string) -> Render_Result,
}

@(private = "file")
g_content_blocks: [dynamic]Content_Block_Def

register_content_block :: proc(def: Content_Block_Def) {
	if len(def.id) == 0 do return
	for existing in g_content_blocks {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	d.label = strings.clone(def.label)
	d.icon = strings.clone(def.icon)
	d.fields = clone_fields(def.fields)
	append(&g_content_blocks, d)
}

find_content_block :: proc(id: string) -> (Content_Block_Def, bool) {
	for def in g_content_blocks {
		if def.id == id do return def, true
	}
	return {}, false
}

Content_Block_Renderer_Proc :: proc(ctx: ^Content_Block_Context, data_json: string) -> Render_Result

@(private = "file")
g_content_block_renderers: map[string]Content_Block_Renderer_Proc

register_content_block_renderer :: proc(block_type: string, fn: Content_Block_Renderer_Proc) {
	if len(block_type) == 0 || fn == nil do return
	if g_content_block_renderers == nil do g_content_block_renderers = make(map[string]Content_Block_Renderer_Proc)
	g_content_block_renderers[strings.clone(block_type)] = fn
}

find_content_block_renderer :: proc(block_type: string) -> (Content_Block_Renderer_Proc, bool) {
	if g_content_block_renderers == nil do return nil, false
	fn, ok := g_content_block_renderers[block_type]
	return fn, ok && fn != nil
}

list_content_blocks :: proc() -> []Content_Block_Def {
	return g_content_blocks[:]
}

// ---------------------------------------------------------------------------
// Theme slots + scripts (generic chrome hooks for extensions/plugins)
// ---------------------------------------------------------------------------

Theme_Slot_Context :: struct {
	req:        ^server.Request,
	path:       string,
	query:      string,
	page_kind:  string,
	slot:       string,
	story_id:   i64,
	user_id:    i64,
	role:       string,
	theme_slug: string,
}

Theme_Slot_Def :: struct {
	id:    string,
	slot:  string,
	order: int,
	run:   proc(ctx: ^Theme_Slot_Context) -> Render_Result,
}

Theme_Script_Def :: struct {
	id:    string,
	src:   string,
	order: int,
}

@(private = "file")
g_theme_slots: [dynamic]Theme_Slot_Def
@(private = "file")
g_theme_scripts: [dynamic]Theme_Script_Def

register_theme_slot :: proc(def: Theme_Slot_Def) {
	if len(def.id) == 0 || len(def.slot) == 0 || def.run == nil do return
	for existing in g_theme_slots {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	d.slot = strings.clone(def.slot)
	append(&g_theme_slots, d)
	slice.sort_by(g_theme_slots[:], proc(a, b: Theme_Slot_Def) -> bool {
		if a.slot != b.slot do return a.slot < b.slot
		if a.order != b.order do return a.order < b.order
		return a.id < b.id
	})
}

list_theme_slot_names :: proc() -> []string {
	out := make([dynamic]string, 0, len(g_theme_slots))
	for def in g_theme_slots {
		seen := false
		for name in out {
			if name == def.slot {
				seen = true
				break
			}
		}
		if !seen do append(&out, def.slot)
	}
	return out[:]
}

render_theme_slot :: proc(slot: string, ctx: ^Theme_Slot_Context) -> string {
	span := telemetry.begin_child_named(fmt.tprintf("theme.slot.%s", slot))
	defer telemetry.span_end(span)
	b := strings.builder_make()
	for def in g_theme_slots {
		if def.slot != slot do continue
		if ctx != nil do ctx.slot = slot
		res := def.run(ctx)
		if len(res.html) > 0 do strings.write_string(&b, res.html)
	}
	return strings.to_string(b)
}

register_theme_script :: proc(def: Theme_Script_Def) {
	if len(def.id) == 0 || len(def.src) == 0 do return
	for existing in g_theme_scripts {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	d.src = strings.clone(def.src)
	append(&g_theme_scripts, d)
	slice.sort_by(g_theme_scripts[:], proc(a, b: Theme_Script_Def) -> bool {
		if a.order != b.order do return a.order < b.order
		return a.id < b.id
	})
}

list_theme_scripts :: proc() -> []Theme_Script_Def {
	return g_theme_scripts[:]
}

// ---------------------------------------------------------------------------
// Background tasks (scheduled extension hooks)
// ---------------------------------------------------------------------------

Background_Task_Run :: proc()

Background_Task_Def :: struct {
	id:               string,
	interval_seconds: int,
	run:              Background_Task_Run,
}

@(private = "file")
g_background_tasks: [dynamic]Background_Task_Def

register_background_task :: proc(def: Background_Task_Def) {
	if len(def.id) == 0 || def.run == nil do return
	for existing in g_background_tasks {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	if d.interval_seconds <= 0 do d.interval_seconds = 3600
	append(&g_background_tasks, d)
}

list_background_tasks :: proc() -> []Background_Task_Def {
	return g_background_tasks[:]
}

// ---------------------------------------------------------------------------
// Visitor analytics: pluggable IP -> country resolvers
// ---------------------------------------------------------------------------

Geo_Resolver_Resolve :: proc(req: ^server.Request) -> geo.Geo_Result

Geo_Resolver_Def :: struct {
	id:      string,
	order:   int,
	resolve: Geo_Resolver_Resolve,
}

@(private = "file")
g_geo_resolvers: [dynamic]Geo_Resolver_Def

register_geo_resolver :: proc(def: Geo_Resolver_Def) {
	if len(def.id) == 0 || def.resolve == nil do return
	for existing in g_geo_resolvers {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	append(&g_geo_resolvers, d)
	slice.sort_by(g_geo_resolvers[:], proc(a, b: Geo_Resolver_Def) -> bool {
		if a.order != b.order do return a.order < b.order
		return a.id < b.id
	})
}

list_geo_resolvers :: proc() -> []Geo_Resolver_Def {
	return g_geo_resolvers[:]
}

// ---------------------------------------------------------------------------
// Content Security Policy frame sources (for trusted embed plugins)
// ---------------------------------------------------------------------------

@(private = "file")
g_csp_frame_sources: [dynamic]string

register_csp_frame_source :: proc(origin: string) {
	v := strings.trim_space(origin)
	if len(v) == 0 do return
	if !strings.has_prefix(v, "https://") && !strings.has_prefix(v, "http://") do return
	for existing in g_csp_frame_sources {
		if existing == v do return
	}
	append(&g_csp_frame_sources, strings.clone(v))
}

csp_frame_sources :: proc() -> []string {
	return g_csp_frame_sources[:]
}

// Workspace extension scripts are bundled by compile-time extensions and
// served by the app at /ext-assets/<id>.js, then loaded by WorkspaceLayout.
Workspace_Script_Def :: struct {
	id:      string,
	content: string,
}

@(private = "file")
g_workspace_scripts: [dynamic]Workspace_Script_Def

register_workspace_script :: proc(def: Workspace_Script_Def) {
	if len(def.id) == 0 || len(def.content) == 0 do return
	for existing in g_workspace_scripts {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	d.content = strings.clone(def.content)
	append(&g_workspace_scripts, d)
}

list_workspace_scripts :: proc() -> []Workspace_Script_Def {
	return g_workspace_scripts[:]
}

find_workspace_script :: proc(id: string) -> (string, bool) {
	for def in g_workspace_scripts {
		if def.id == id do return def.content, true
	}
	return "", false
}

// ---------------------------------------------------------------------------
// Workspace plugin pages + sidebar navigation
// ---------------------------------------------------------------------------

Workspace_Page_Def :: struct {
	id:        string,
	method:    server.Method,
	pattern:   string,
	role:      string, // "", "staff", "admin"
	run:       Route_Run,
	nav_label: string,
	nav_href:  string,
	nav_order: int,
	nav_icon:  string,
}

Workspace_Nav_Item :: struct {
	id:    string,
	label: string,
	href:  string,
	role:  string,
	order: int,
	icon:  string,
}

// Workspace views render extension-authored HTML fragments inside the core
// WorkspaceLayout (sidebar + topbar). Registering a view keeps extension pages
// visually consistent with built-in workspace pages.
Workspace_View_Run :: proc(req: ^server.Request, user_id: i64, role: string) -> (body: string, title: string)
Workspace_View_Def :: struct {
	id:   string,
	role: string, // "", "staff", "admin"
	run:  Workspace_View_Run,
}

@(private = "file")
g_workspace_views: [dynamic]Workspace_View_Def

register_workspace_view :: proc(def: Workspace_View_Def) {
	if len(def.id) == 0 || def.run == nil do return
	for existing in g_workspace_views {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	d.role = strings.clone(def.role)
	append(&g_workspace_views, d)
}

render_workspace_view :: proc(id: string, req: ^server.Request, user_id: i64, role: string) -> (body: string, title: string, ok: bool) {
	for def in g_workspace_views {
		if def.id != id do continue
		if !workspace_role_allows(role, def.role) do return "", "", false
		b, t := def.run(req, user_id, role)
		return b, t, true
	}
	return "", "", false
}

// Account settings plugin pages render extension-authored HTML fragments
// inside the workspace layout under /workspace/account/<id>.
Account_Page_Run :: Workspace_View_Run
Account_Page_Def :: struct {
	id:    string,
	label: string,
	href:  string,
	role:  string, // "", "staff", "admin"
	order: int,
	run:   Account_Page_Run,
}

Account_Page_Item :: struct {
	id:    string,
	label: string,
	href:  string,
	order: int,
}

@(private = "file")
g_account_pages: [dynamic]Account_Page_Def

register_account_page :: proc(def: Account_Page_Def) {
	if len(def.id) == 0 || len(def.label) == 0 || def.run == nil do return
	for existing in g_account_pages {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	d.label = strings.clone(def.label)
	d.href = len(def.href) > 0 ? strings.clone(def.href) : strings.concatenate([]string{"/workspace/account/", d.id}, context.allocator)
	d.role = strings.clone(def.role)
	append(&g_account_pages, d)
}

account_page_items :: proc(role: string) -> []Account_Page_Item {
	out := make([dynamic]Account_Page_Item, 0, 4)
	for def in g_account_pages {
		if !workspace_role_allows(role, def.role) do continue
		append(&out, Account_Page_Item{id = def.id, label = def.label, href = def.href, order = def.order})
	}
	slice.sort_by(out[:], proc(a, b: Account_Page_Item) -> bool {
		if a.order != b.order do return a.order < b.order
		return a.id < b.id
	})
	return out[:]
}

render_account_page :: proc(id: string, req: ^server.Request, user_id: i64, role: string) -> (body: string, title: string, ok: bool) {
	for def in g_account_pages {
		if def.id != id do continue
		if !workspace_role_allows(role, def.role) do return "", "", false
		b, t := def.run(req, user_id, role)
		return b, t, true
	}
	return "", "", false
}

@(private = "file")
g_workspace_pages: [dynamic]Workspace_Page_Def

register_workspace_page :: proc(def: Workspace_Page_Def) {
	if len(def.id) == 0 || len(def.pattern) == 0 || def.run == nil do return
	for existing in g_workspace_pages {
		if existing.id == def.id do return
	}
	d := def
	d.id = strings.clone(def.id)
	d.pattern = strings.clone(def.pattern)
	d.role = strings.clone(def.role)
	d.nav_label = strings.clone(def.nav_label)
	d.nav_href = strings.clone(def.nav_href)
	d.nav_icon = strings.clone(def.nav_icon)
	append(&g_workspace_pages, d)
}

@(private = "file")
workspace_role_allows :: proc(role, required: string) -> bool {
	if len(required) == 0 || string(required) == "any" do return true
	if required == "admin" do return role == "admin"
	if required == "staff" do return role == "admin" || role == "editor"
	return true
}

dispatch_workspace_pages :: proc(req: ^server.Request, res: ^server.Response, user_id: i64, role: string) -> bool {
	if req == nil || res == nil do return false
	params_buf: [8]Route_Param
	for def in g_workspace_pages {
		if def.method != server.Method.Unknown && def.method != req.method do continue
		n, ok := ext_route_match(def.pattern, req.path, params_buf[:])
		if !ok do continue
		if !workspace_role_allows(role, def.role) {
			server.respond_redirect(res, "/workspace/stories", 303)
			return true
		}
		ctx := Middleware_Context{req = req, res = res, user_id = user_id, role = role}
		def.run(&ctx, params_buf[:n])
		return true
	}
	return false
}

workspace_nav_items :: proc(role: string) -> []Workspace_Nav_Item {
	out := make([dynamic]Workspace_Nav_Item, 0, 4)
	for def in g_workspace_pages {
		if len(def.nav_label) == 0 || len(def.nav_href) == 0 do continue
		if !workspace_role_allows(role, def.role) do continue
		seen := false
		for item in out {
			if item.href == def.nav_href do seen = true
		}
		if seen do continue
		append(&out, Workspace_Nav_Item{
			id = def.id,
			label = def.nav_label,
			href = def.nav_href,
			role = def.role,
			order = def.nav_order,
			icon = def.nav_icon,
		})
	}
	slice.sort_by(out[:], proc(a, b: Workspace_Nav_Item) -> bool {
		if a.order != b.order do return a.order < b.order
		return a.id < b.id
	})
	return out[:]
}
