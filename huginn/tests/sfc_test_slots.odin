package tests

import "core:strings"
import "core:testing"
import sfc "../compiler/sfc"

@(test)
test_sfc_child_slot_children_codegen :: proc(t: ^testing.T) {
	opts := SFC_OPTS
	opts.component_name = "Page"
	opts.file_stem = "page"
	opts.package_name = "page"
	card := [1]sfc.Child_Descriptor{{tag = "Card", alias = "card", import_path = "../card", has_slot = true}}
	opts.children = card[:]
	src := `<script lang="odin">
State :: struct { msg: ^hg.Signal(string) }
bump :: proc(ctx: ^State) { _ = ctx }
</script>
<template><div><Card title="x"><p>{hg.get(ctx.msg)}</p><button @click={bump}>go</button></Card></div></template>`
	files, err := sfc.compile(src, opts)
	testing.expect_value(t, err, "")
	defer free_files(files)
	ssr, hydrate := "", ""
	for f in files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(ssr, "_huginn_slot_0_ssr :: proc(sb: ^strings.Builder, ctx: ^State)"))
	expect_true(t, strings.contains(ssr, "_huginn_slot_0_ssr(&_child_slot_0_0, ctx)"))
	expect_true(t, strings.contains(ssr, "card.ssr_Card(&_child_html_0, _child_ctx_0, _child_slots_0[:])"))
	expect_true(t, strings.contains(hydrate, "dom.find_attr(root, \"data-hg-id\", ") || strings.contains(hydrate, "dom.find_comment(root, \"hg-t:"))

	// A non-layout component with <slot /> emits slot content directly, without wrappers.
	card_opts := SFC_OPTS
	card_opts.component_name = "Card"
	card_opts.file_stem = "card"
	card_opts.package_name = "card"
	card_src := `<script lang="odin">State :: struct{}</script><template><div><slot /><slot name="header" /></div></template>`
	card_files, card_err := sfc.compile(card_src, card_opts)
	testing.expect_value(t, card_err, "")
	defer free_files(card_files)
	card_ssr := ""
	for f in card_files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do card_ssr = f.content
	}
	expect_true(t, strings.contains(card_ssr, `strings.write_string(sb, hg.slot_get(slots, ""))`))
	expect_true(t, strings.contains(card_ssr, `strings.write_string(sb, hg.slot_get(slots, "header"))`))
	expect_true(t, !strings.contains(card_ssr, "huginn-slot"))
	expect_true(t, strings.contains(card_ssr, "ssr_Card :: proc(sb: ^strings.Builder, ctx: ^State, slots: []hg.Slot_Content)"))
	// Slot fallback content is emitted only when the slot has no provided content and is hydrated by the owner component.
	fb_opts := SFC_OPTS
	fb_opts.component_name = "Card"
	fb_opts.file_stem = "card"
	fb_opts.package_name = "card"
	fb_src := `<script lang="odin">State :: struct { title: ^hg.Signal(string) }</script><template><div><slot name="footer"><span>{hg.get(ctx.title)}</span></slot></div></template>`
	fb_files, fb_err := sfc.compile(fb_src, fb_opts)
	testing.expect_value(t, fb_err, "")
	defer free_files(fb_files)
	fb_ssr, fb_hy := "", ""
	for f in fb_files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do fb_ssr = f.content
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do fb_hy = f.content
	}
	expect_true(t, strings.contains(fb_ssr, `if len(hg.slot_get(slots, "footer")) > 0 {`))
	expect_true(t, strings.contains(fb_ssr, `strings.write_string(sb, hg.slot_get(slots, "footer"))`))
	expect_true(t, strings.contains(fb_ssr, `_write_val(sb, hg.get(ctx.title))`))
	expect_true(t, !strings.contains(fb_ssr, "huginn-slot"))
	expect_true(t, !strings.contains(fb_ssr, `style=\"display:none\"`))
	expect_true(t, strings.contains(fb_hy, "dom.find_comment(root, \"hg-t:"))
	expect_true(t, strings.contains(fb_hy, "hg.get(b.ctx.title)"))

	// Layouts do not support slot fallback yet.
	layout_fb_opts := SFC_OPTS
	layout_fb_opts.is_layout = true
	layout_fb_opts.component_name = "Layout"
	layout_fb_opts.file_stem = "layout"
	layout_fb_opts.package_name = "layout"
	layout_fb_files, layout_fb_err := sfc.compile(`<script lang="odin">State :: struct{}</script><template><div><slot>fallback</slot></div></template>`, layout_fb_opts)
	expect_true(t, len(layout_fb_files) == 0)
	expect_true(t, strings.contains(layout_fb_err, "layout slot fallback"))

	// Children on a child component without <slot /> are rejected.
	bad_opts := opts
	no_slot := [1]sfc.Child_Descriptor{{tag = "Card", alias = "card", import_path = "../card"}}
	bad_opts.children = no_slot[:]
	bad_files, bad_err := sfc.compile(src, bad_opts)
	expect_true(t, len(bad_files) == 0)
	expect_true(t, strings.contains(bad_err, "no <slot />"))

	// Duplicate slot names are rejected.
	multi_src := `<script lang="odin">State :: struct{}</script><template><div><slot name="a" /><slot name="a" /></div></template>`
	multi_files, multi_err := sfc.compile(multi_src, card_opts)
	expect_true(t, len(multi_files) == 0)
	expect_true(t, strings.contains(multi_err, "duplicate <slot /> name"))
}

@(test)
test_sfc_child_slots_capture_each_item :: proc(t: ^testing.T) {
	opts := SFC_OPTS
	opts.component_name = "Page"
	opts.file_stem = "page"
	opts.package_name = "page"
	card := [1]sfc.Child_Descriptor{{tag = "Card", alias = "card", import_path = "../card", has_slot = true, has_render = true}}
	opts.children = card[:]
	src := `<script lang="odin">
State :: struct { cards: []Card_Item }
Card_Item :: struct { id: string, title: string }
</script>
<template><div>{#each ctx.cards as item (item.id)}<Card key={item.id}><span>{item.title}</span></Card>{/each}</div></template>`
	files, err := sfc.compile(src, opts)
	testing.expect_value(t, err, "")
	defer free_files(files)
	ssr := ""
	for f in files do if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
	expect_true(t, strings.contains(ssr, "_huginn_slot_0_ssr :: proc(sb: ^strings.Builder, ctx: ^State, item: $Slot_Item_0)"))
	expect_true(t, strings.contains(ssr, "_huginn_slot_0_ssr(&_child_slot_0_0, ctx, item)"))
	expect_true(t, strings.contains(ssr, "item.title"))
}

@(test)
test_sfc_layout_slot_codegen :: proc(t: ^testing.T) {
	opts := SFC_OPTS
	opts.component_name = "Layout"
	opts.file_stem = "layout"
	opts.package_name = "layout"
	opts.is_layout = true
	src := `<script lang="odin">
State :: struct { site: string }
Props :: struct {}
setup :: proc(ctx: ^State, props: Props) { _ = props; ctx.site = "site" }
</script>
<template><div><header>{ctx.site}</header><main><slot /></main></div></template>`
	files, err := sfc.compile(src, opts)
	testing.expect_value(t, err, "")
	defer free_files(files)
	ssr := ""
	hydrate := ""
	for f in files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(ssr, "ssr_Layout :: proc(sb: ^strings.Builder, ctx: ^State, slot_html: string)"))
	expect_true(t, strings.contains(ssr, "strings.write_string(sb, slot_html)"))
	// Layout slots emit slot_html directly and hydrate via comment/attr markers.
	expect_true(t, strings.contains(hydrate, "hydrate_Layout :: proc(root: dom.DOM_Node, ctx: ^State)"))

	// <slot /> outside a layout is allowed and emits content inline (no wrapper).
	outside_files, outside_err := sfc.compile(`<script lang="odin">State :: struct{}</script><template><div><slot /></div></template>`, SFC_OPTS)
	testing.expect_value(t, outside_err, "")
	expect_true(t, len(outside_files) > 0)
	free_files(outside_files)
}

@(test)
test_sfc_raw_html_and_user_script_imports :: proc(t: ^testing.T) {
	opts := SFC_OPTS
	opts.component_name = "Story"
	opts.file_stem = "story"
	opts.package_name = "story"
	src := `<script lang="odin">
import app "probe:lib"

State :: struct {
	html: ^hg.Signal(string),
}

Props :: struct {}

setup :: proc(ctx: ^State, props: Props) {
	_ = props
	ctx.html = hg.create_signal(app.sample_html())
}

@(form_action)
save :: proc(req: ^server.Request, res: ^server.Response) -> server.Form_Result {
	_ = req
	_ = res
	return server.Form_Result{}
}
</script>
<template><div class="story-body">{@html hg.get(ctx.html)}</div></template>`
	files, err := sfc.compile(src, opts)
	testing.expect_value(t, err, "")
	defer free_files(files)
	ssr, hydrate, script, form := "", "", "", ""
	for f in files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
		if strings.has_suffix(f.name, "_script.gen.odin") do script = f.content
		if strings.has_suffix(f.name, "_form.gen.odin") do form = f.content
	}
	testing.expect_value(t, len(ssr) > 0, true)
	expect_true(t, strings.contains(ssr, "<!--hg-raw:"))
	expect_true(t, strings.contains(ssr, "<!--hg-eraw:"))
	expect_true(t, !strings.contains(ssr, "huginn-raw"))
	expect_true(t, strings.contains(ssr, "strings.write_string(sb, hg.text(hg.get(ctx.html)))"))
	expect_true(t, !strings.contains(ssr, "_esc_write(sb, ctx.html"))
	expect_true(t, strings.contains(hydrate, "dom.find_comment(root, \"hg-raw:"))
	expect_true(t, strings.contains(hydrate, "dom.find_comment(root, \"hg-eraw:"))
	expect_true(t, strings.contains(hydrate, "dom.range_set_html(b.start, b.end, hg.text(hg.get(b.ctx.html)))"))
	expect_true(t, !strings.contains(hydrate, "huginn-raw"))
	expect_true(t, strings.contains(script, `import app "probe:lib"`))
	expect_true(t, strings.contains(form, `import app "probe:lib"`))

	// SSR-only raw output omits anchors entirely.
	raw_ssr_opts := opts
	raw_ssr_opts.ssr_only = true
	raw_ssr_files, raw_ssr_err := sfc.compile(src, raw_ssr_opts)
	testing.expect_value(t, raw_ssr_err, "")
	for f in raw_ssr_files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") {
			expect_true(t, !strings.contains(f.content, "hg-raw:"))
			expect_true(t, !strings.contains(f.content, "huginn-raw"))
			expect_true(t, strings.contains(f.content, "strings.write_string(sb, hg.text(hg.get(ctx.html)))"))
		}
	}
	free_files(raw_ssr_files)
}


@(test)
test_sfc_keyed_each_rebuilds_on_item_change :: proc(t: ^testing.T) {
	src := `<script lang="odin">
Item :: struct { id: i64, label: string }
State :: struct { items: ^hg.Signal([]Item) }
</script>
<template><ul>{#each hg.get(ctx.items) as item (item.id)}<li>{item.label}</li>{/each}</ul></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	hydrate := ""
	for f in files do if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	expect_true(t, strings.contains(hydrate, "sig: string"))
	expect_true(t, strings.contains(hydrate, "b.entries[_found].sig == _sig"))
	expect_true(t, strings.contains(hydrate, "sig = strings.clone(_sig"))
}


@(test)
test_sfc_slot_client_render :: proc(t: ^testing.T) {
	src := `<script lang="odin">
State :: struct { title: string }
Props :: struct { title: string }
setup :: proc(ctx: ^State, props: Props) { ctx.title = props.title }
</script>
<template><div><header><slot name="header"><span>fallback</span></slot></header><slot /></div></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	hydrate := ""
	for f in files do if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	expect_true(t, strings.contains(hydrate, "render_Counter :: proc(parent: dom.DOM_Node, props: Props, _slots: []dom.Slot_Node = nil)"))
	expect_true(t, strings.contains(hydrate, `dom.move_children(_n0, _slot_`))
	expect_true(t, strings.contains(hydrate, `_slot_hit_`))
	expect_true(t, strings.contains(hydrate, `dom.create_text("fallback")`))
	expect_true(t, !strings.contains(hydrate, "huginn-slot"))
}

@(test)
test_sfc_parent_passes_slot_nodes_to_child_render :: proc(t: ^testing.T) {
	opts := SFC_OPTS
	child := [1]sfc.Child_Descriptor{{tag = "Card", alias = "card", import_path = "../card", has_slot = true, has_render = true}}
	opts.component_name = "Page"
	opts.file_stem = "page"
	opts.package_name = "page"
	opts.children = child[:]
	src := `<script lang="odin">State :: struct {}</script><template><div><Card title="Hi"><span>body</span></Card></div></template>`
	files, err := sfc.compile(src, opts)
	testing.expect_value(t, err, "")
	defer free_files(files)
	hydrate := ""
	for f in files do if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	expect_true(t, strings.contains(hydrate, `dom.create_fragment()`))
	expect_true(t, strings.contains(hydrate, `card.render_Card(_root, card.Props{title = "Hi"}, _child_slots_`))
	expect_true(t, !strings.contains(hydrate, "huginn-slot"))
}
