package server

// Generic registry for compile-time page components that replace a theme's
// named page fragment. Huginc generates the typed SSR/load adapter for each
// component and registers it here at startup; application code only deals with
// the slug/page pair and the rendered HTML fragment.

import "core:strings"
import hg "../core"

Theme_Render_Result :: struct {
	title:       string,
	description: string,
	canonical:   string,
	image:       string,
}

Theme_Component_Render_Proc :: proc(req: ^Request, params: []hg.Param, out: ^strings.Builder) -> (result: Theme_Render_Result, ok: bool)
Theme_Layout_Render_Proc :: proc(req: ^Request, params: []hg.Param, content_html: string, out: ^strings.Builder) -> (result: Theme_Render_Result, ok: bool)
Theme_Component_Style_Proc :: proc() -> string

Theme_Component_Def :: struct {
	slug:          string,
	page:          string,
	name:          string,
	interactive:   bool,
	is_layout:     bool,
	render:        Theme_Component_Render_Proc,
	render_layout: Theme_Layout_Render_Proc,
	style:         Theme_Component_Style_Proc,
}

@(private = "file")
g_theme_components: [dynamic]Theme_Component_Def

theme_component_register :: proc(def: Theme_Component_Def) {
	if len(def.slug) == 0 || len(def.page) == 0 do return
	if def.is_layout {
		if def.render_layout == nil do return
	} else if def.render == nil {
		return
	}
	for i in 0..<len(g_theme_components) {
		if g_theme_components[i].slug == def.slug && g_theme_components[i].page == def.page {
			g_theme_components[i] = def
			return
		}
	}
	append(&g_theme_components, def)
}

theme_component_lookup :: proc(slug, page: string) -> (Theme_Component_Def, bool) {
	for def in g_theme_components {
		if def.slug == slug && def.page == page do return def, true
	}
	return {}, false
}

theme_component_has :: proc(slug, page: string) -> bool {
	_, ok := theme_component_lookup(slug, page)
	return ok
}

theme_component_style :: proc(def: Theme_Component_Def) -> string {
	if def.style == nil do return ""
	return def.style()
}

theme_component_interactive_json :: proc(slug: string) -> string {
	b := strings.builder_make()
	strings.write_byte(&b, '[')
	first := true
	for def in g_theme_components {
		if def.slug != slug || !def.interactive do continue
		if !first do strings.write_byte(&b, ',')
		strings.write_byte(&b, '"')
		strings.write_string(&b, def.name)
		strings.write_byte(&b, '"')
		first = false
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}
