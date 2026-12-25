package tests

import "core:strings"
import "core:testing"
import sfc "../compiler/sfc"

@(test)
test_sfc_client_render_generation :: proc(t: ^testing.T) {
	src := `<script lang="odin">
State :: struct { label: string }
Props :: struct { label: string }
setup :: proc(ctx: ^State, props: Props) { ctx.label = props.label }
noop :: proc(ctx: ^State) { _ = ctx }
</script>
<template><div class="probe"><span>{ctx.label}</span><button @click={noop}>{ctx.label}</button></div></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	hydrate := ""
	for f in files {
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(hydrate, "render_Counter :: proc(parent: dom.DOM_Node, props: Props, _slots: []dom.Slot_Node = nil) -> dom.DOM_Node"))
	expect_true(t, strings.contains(hydrate, "setup(ctx, props)"))
	expect_true(t, strings.contains(hydrate, `dom.create_element("div")`))
	expect_true(t, strings.contains(hydrate, "return _root"))
	expect_true(t, strings.contains(hydrate, "_huginn_root_set(ctx, _root)"))
	expect_true(t, strings.contains(hydrate, "emit :: proc(ctx: ^State, name: string, detail: string = \"\")"))
	expect_true(t, strings.contains(hydrate, "event_detail :: proc() -> string"))
	events_file := ""
	for f in files do if strings.has_suffix(f.name, "_events.gen.odin") do events_file = f.content
	expect_true(t, strings.contains(events_file, "#+build !js"))
	expect_true(t, strings.contains(events_file, "emit :: proc(ctx: ^State"))
}

@(test)
test_sfc_client_render_lifecycle_hooks :: proc(t: ^testing.T) {
	src := `<script lang="odin">
State :: struct { label: string }
Props :: struct { label: string }
setup :: proc(ctx: ^State, props: Props) { ctx.label = props.label }
on_mount :: proc(ctx: ^State) { _ = ctx }
on_destroy :: proc(ctx: ^State) { _ = ctx }
</script>
<template><div>{ctx.label}</div></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	hydrate := ""
	for f in files do if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	expect_true(t, strings.contains(hydrate, "_render_destroy_Counter :: proc(data: rawptr)"))
	expect_true(t, strings.contains(hydrate, "on_mount(ctx)"))
	expect_true(t, strings.contains(hydrate, "hg.on_cleanup(hg.get_env().current_scope, _render_destroy_Counter, rawptr(ctx))"))
}

@(test)
test_sfc_client_render_calls_renderable_child :: proc(t: ^testing.T) {
	opts := SFC_OPTS
	child := [1]sfc.Child_Descriptor{{tag = "Counter", alias = "counter", import_path = "../counter", has_render = true}}
	opts.component_name = "Page"
	opts.file_stem = "page"
	opts.package_name = "page"
	opts.children = child[:]
	src := `<script lang="odin">State :: struct { base: string }</script><template><div><Counter initial="x" /></div></template>`
	files, err := sfc.compile(src, opts)
	testing.expect_value(t, err, "")
	defer free_files(files)
	hydrate := ""
	for f in files do if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	expect_true(t, strings.contains(hydrate, `import counter "../counter"`))
	expect_true(t, strings.contains(hydrate, `counter.render_Counter(_root, counter.Props{initial = "x"}, nil)`))
}

@(test)
test_sfc_static_child_ssr_inlining :: proc(t: ^testing.T) {
	opts := SFC_OPTS
	child := [1]sfc.Child_Descriptor{{tag = "Badge", alias = "badge", import_path = "../badge"}}
	opts.component_name = "Page"
	opts.file_stem = "page"
	opts.package_name = "page"
	opts.children = child[:]
	opts.inline_static_children = true
	src := `<script lang="odin">State :: struct { label: string }</script><template><div><Badge label={ctx.label} /></div></template>`
	files, err := sfc.compile(src, opts)
	testing.expect_value(t, err, "")
	defer free_files(files)
	ssr := ""
	for f in files do if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
	expect_true(t, strings.contains(ssr, "badge.ssr_Badge(sb, _child_ctx_0)"))
	expect_true(t, !strings.contains(ssr, "<huginn-island"))
	expect_true(t, !strings.contains(ssr, "base64.encode"))
	expect_true(t, !strings.contains(ssr, "encode_typed"))
	expect_true(t, !strings.contains(ssr, "core:encoding/base64"))

	// An interactive child inside a static parent still needs its island wrapper.
	interactive_child := [1]sfc.Child_Descriptor{{tag = "Badge", alias = "badge", import_path = "../badge", has_render = true, interactive = true}}
	interactive_opts := opts
	interactive_opts.children = interactive_child[:]
	iso_files, iso_err := sfc.compile(src, interactive_opts)
	testing.expect_value(t, iso_err, "")
	defer free_files(iso_files)
	iso_ssr := ""
	for f in iso_files do if strings.has_suffix(f.name, "_ssr.gen.odin") do iso_ssr = f.content
	expect_true(t, strings.contains(iso_ssr, `<huginn-island name=\"Badge\"`))
	expect_true(t, strings.contains(iso_ssr, "data-props"))
	expect_true(t, strings.contains(iso_ssr, "base64.encode"))

	// Interactive parents keep child wrappers so hydration paths stay aligned.
	hydrating_opts := opts
	hydrating_opts.inline_static_children = false
	hy_files, hy_err := sfc.compile(src, hydrating_opts)
	testing.expect_value(t, hy_err, "")
	defer free_files(hy_files)
	hy_ssr := ""
	for f in hy_files do if strings.has_suffix(f.name, "_ssr.gen.odin") do hy_ssr = f.content
	expect_true(t, strings.contains(hy_ssr, `<huginn-island name=\"Badge\"`))
	expect_true(t, strings.contains(hy_ssr, "data-props"))
}

@(test)
test_sfc_child_component_codegen_and_validation :: proc(t: ^testing.T) {
	opts := SFC_OPTS
	child := [1]sfc.Child_Descriptor{{tag = "Counter", alias = "counter", import_path = "../counter"}}
	opts.component_name = "Page"
	opts.file_stem = "page"
	opts.package_name = "page"
	opts.children = child[:]

	src := `<script lang="odin">
State :: struct { base: ^hg.Signal(int) }
Props :: struct { start: i64 }
setup :: proc(ctx: ^State, props: Props) { ctx.base = hg.create_signal(int(props.start)) }
</script>
<template><div><span>{hg.get(ctx.base)}</span><Counter initial={i64(hg.get(ctx.base))} /></div></template>`
	files, err := sfc.compile(src, opts)
	testing.expect_value(t, err, "")
	defer free_files(files)
	ssr := ""
	hydrate := ""
	for f in files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(ssr, `import counter "../counter"`))
	expect_true(t, strings.contains(ssr, `import base64 "core:encoding/base64"`))
	expect_true(t, strings.contains(ssr, "_child_props_0 := counter.Props{initial = i64(hg.get(ctx.base))}"))
	expect_true(t, strings.contains(ssr, "counter.setup(_child_ctx_0, _child_props_0)"))
	expect_true(t, strings.contains(ssr, "counter.ssr_Counter(&_child_html_0, _child_ctx_0)"))
	expect_true(t, strings.contains(ssr, `strings.write_string(sb, "<huginn-island name=\"Counter\"")`))
	expect_true(t, strings.contains(ssr, "data-props="))
	// Parent hydrate only traverses the child island as one static element.
	expect_true(t, !strings.contains(hydrate, "counter."))

	// Child inside a static {#each} is supported (SSR per item + nested islands).
	good_each := `<script lang="odin">State :: struct { items: []int }</script><template><ul>{#each ctx.items as item}<li><Counter initial={1} /></li>{/each}</ul></template>`
	good_files, good_err := sfc.compile(good_each, opts)
	testing.expect_value(t, good_err, "")
	good_ssr := ""
	for f in good_files do if strings.has_suffix(f.name, "_ssr.gen.odin") do good_ssr = f.content
	expect_true(t, strings.contains(good_ssr, `strings.write_string(sb, "<huginn-island name=\"Counter\"")`))
	free_files(good_files)

	// Child inside a reactive {#each} is allowed when the child has a client render.
	renderable_child := [1]sfc.Child_Descriptor{{tag = "Counter", alias = "counter", import_path = "../counter", has_render = true}}
	good_reactive := `<script lang="odin">State :: struct { items: ^hg.Signal([]int) }</script><template><ul>{#each hg.get(ctx.items) as item}<li><Counter initial={1} /></li>{/each}</ul></template>`
	good_r_opts := opts
	good_r_opts.children = renderable_child[:]
	good_r_files, good_r_err := sfc.compile(good_reactive, good_r_opts)
	testing.expect_value(t, good_r_err, "")
	good_r_hydrate := ""
	for f in good_r_files do if strings.has_suffix(f.name, "_hydrate.gen.odin") do good_r_hydrate = f.content
	expect_true(t, strings.contains(good_r_hydrate, "counter.render_Counter("))
	expect_true(t, strings.contains(good_r_hydrate, `import counter "../counter"`))
	free_files(good_r_files)

	// Child without a client render is still rejected inside reactive {#each}.
	bad_each := `<script lang="odin">State :: struct { items: ^hg.Signal([]int) }</script><template><ul>{#each hg.get(ctx.items) as item}<li><Counter initial={1} /></li>{/each}</ul></template>`
	bad_opts := opts
	bad_opts.children = child[:]
	bad_files, bad_err := sfc.compile(bad_each, bad_opts)
	expect_true(t, len(bad_files) == 0)
	expect_true(t, strings.contains(bad_err, "client-renderable component"))

	// Events on child components are bound on the child island/root (bubbled DOM events).
	child_event := `<script lang="odin">State :: struct{}</script><template><div><Counter initial={1} @click={inc} /></div></template>`
	ev_files, ev_err := sfc.compile(child_event, bad_opts)
	testing.expect_value(t, ev_err, "")
	ev_hydrate := ""
	ev_ssr := ""
	for f in ev_files {
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do ev_hydrate = f.content
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ev_ssr = f.content
	}
	expect_true(t, strings.contains(ev_hydrate, `dom.on_event(_e0, "click", proc(data: rawptr) { inc(cast(^State)data) }, rawptr(ctx))`))
	expect_true(t, !strings.contains(ev_ssr, "click ="))
	free_files(ev_files)
}

@(test)
test_sfc_await_block_codegen_and_errors :: proc(t: ^testing.T) {
	src := `<script lang="odin">State :: struct { res: ^hg.Resource(int) }</script>
<template><div>{#await ctx.res}<span>loading</span>{:then value}<span>{value}</span>{:catch err}<span>{err}</span>{/await}</div></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	ssr, hydrate := "", ""
	for f in files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(ssr, "hg.get((ctx.res).loading)"))
	expect_true(t, strings.contains(ssr, "has_data"))
	expect_true(t, strings.contains(ssr, "len(hg.get((ctx.res).error)) > 0"))
	expect_true(t, strings.contains(ssr, "_write_val(sb, hg.get((ctx.res).error))"))
	expect_true(t, strings.contains(ssr, "_write_val(sb, hg.get((ctx.res).data))"))
	expect_true(t, strings.contains(hydrate, "hg.get((b.ctx.res).error)"))
	expect_true(t, strings.contains(hydrate, "hg.get((b.ctx.res).data)"))
	expect_true(t, strings.contains(hydrate, "dom.find_comment(root, \"hg-if:"))
	expect_true(t, strings.contains(hydrate, "_if_") && strings.contains(hydrate, "_build_t"))
	expect_true(t, strings.contains(ssr, "<!--hg-if:"))
	expect_true(t, strings.contains(ssr, "<!--hg-eif:"))
	expect_true(t, !strings.contains(ssr, "huginn-await"))
	expect_true(t, !strings.contains(hydrate, "huginn-await"))

	// {:then} without catch is allowed.
	no_catch := `<script lang="odin">State :: struct { res: ^hg.Resource(int) }</script><template><div>{#await ctx.res}{:then v}<span>{v}</span>{/await}</div></template>`
	nc_files, nc_err := sfc.compile(no_catch, SFC_OPTS)
	testing.expect_value(t, nc_err, "")
	expect_true(t, len(nc_files) > 0)
	free_files(nc_files)

	unclosed := `<script lang="odin">State :: struct { res: ^hg.Resource(int) }</script><template><div>{#await ctx.res}<span>x</span></template>`
	bad_files, bad_err := sfc.compile(unclosed, SFC_OPTS)
	expect_true(t, len(bad_files) == 0)
	expect_true(t, strings.contains(bad_err, "unclosed template block"))

	invalid_name := `<script lang="odin">State :: struct { res: ^hg.Resource(int) }</script><template><div>{#await ctx.res}{:then 123}<span>x</span>{/await}</div></template>`
	inv_files, inv_err := sfc.compile(invalid_name, SFC_OPTS)
	expect_true(t, len(inv_files) == 0)
	expect_true(t, strings.contains(inv_err, "invalid {:then} binding name"))
}

