package review_ext

import "core:strings"
import ext "muninn:ext"

review_validate :: proc(data_json: string) -> string {
	if !strings.contains(data_json, "\"scores\"") do return "review module requires scores"
	return ""
}

review_render :: proc(ctx: ^ext.Render_Context, data_json: string) -> ext.Render_Result {
	b := strings.builder_make()
	strings.write_string(&b, `<aside class="review-radar" data-review-ext="1" data-module-id="`)
	strings.write_string(&b, ctx.module_id)
	strings.write_string(&b, `" data-placement="`)
	strings.write_string(&b, ctx.placement)
	strings.write_string(&b, `"><pre class="review-radar-data">`)
	strings.write_string(&b, data_json)
	strings.write_string(&b, `</pre></aside>`)
	return ext.Render_Result{html = strings.to_string(b)}
}

content_note_render :: proc(ctx: ^ext.Render_Context, data_json: string) -> ext.Render_Result {
	b := strings.builder_make()
	strings.write_string(&b, `<div class="content-note" data-content-ext="1" data-module-id="`)
	strings.write_string(&b, ctx.module_id)
	strings.write_string(&b, `">`)
	strings.write_string(&b, data_json)
	strings.write_string(&b, `</div>`)
	return ext.Render_Result{html = strings.to_string(b)}
}

register :: proc() {
	ext.register_module(ext.Module_Def{
		id = "test.review_radar",
		name = "Review radar",
		schema_version = 1,
		hosts = []ext.Module_Host{.Attachment},
		cardinality = .Single,
		placements = []string{ext.Placement_Sidebar},
		validate = review_validate,
		render = review_render,
	})
	ext.register_module(ext.Module_Def{
		id = "test.content_note",
		name = "Content note",
		schema_version = 1,
		hosts = []ext.Module_Host{.Content},
		cardinality = .Multi,
		placements = []string{ext.Placement_Content},
		render = content_note_render,
	})
}
