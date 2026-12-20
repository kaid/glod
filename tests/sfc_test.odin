package tests

import "core:os"
import "core:strings"
import "core:testing"
import sfc "../compiler/sfc"

SFC_SOURCE :: `// leading comment
<script lang="odin">
State :: struct {
	count: ^hg.Signal(int),
	kind:  string,
}

setup :: proc(ctx: ^State) {
	ctx.kind = "counter"
	ctx.count = hg.create_signal(0)
}

increment :: proc(ctx: ^State) {
	hg.set(ctx.count, hg.get(ctx.count) + 1)
}
</script>
<template>
	<div class={ctx.kind}>
		<span class="value">{hg.get(ctx.count)}</span>
		<button class="inc" @click={increment}>+1</button>
	</div>
</template>
<style>
.counter { color: red; }
</style>
`

SFC_OPTS :: sfc.Compile_Options{
	component_name = "Counter",
	file_stem      = "counter",
	package_name   = "components",
	core_import       = "../../../core",
	dom_import        = "../../../dom",
	driver_js_import  = "../../../drivers/js",
}

free_files :: proc(files: []sfc.Generated_File) {
	for f in files {
		delete(f.name)
		delete(f.content)
	}
	delete(files)
}

@(test)
test_sfc_compiler_generates_ssr_and_hydrate :: proc(t: ^testing.T) {
	files, err := sfc.compile(SFC_SOURCE, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	testing.expect_value(t, len(files), 5)

	script := ""
	ssr := ""
	hydrate := ""
	style := ""
	for f in files {
		if strings.has_suffix(f.name, "_script.gen.odin") do script = f.content
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
		if strings.has_suffix(f.name, "_style.gen.odin") do style = f.content
	}

	// script: package + injected hg import + user declarations
	expect_true(t, strings.has_prefix(script, "package components\n\nimport hg \"../../../core\"\n"))
	expect_true(t, strings.contains(script, "count: ^hg.Signal(int)"))
	expect_true(t, strings.contains(script, "increment :: proc(ctx: ^State)"))

	// SSR: build-header, escaped static attrs/markup, dynamic value call
	expect_true(t, strings.has_prefix(ssr, "#+build !js\npackage components\n"))
	expect_true(t, strings.contains(ssr, "import hg \"../../../core\""))
	expect_true(t, strings.contains(ssr, "ssr_Counter :: proc(sb: ^strings.Builder, ctx: ^State)"))
	expect_true(t, strings.contains(ssr, "data-huginn-"))
	expect_true(t, strings.contains(style, "style_Counter :: proc() -> string"))
	expect_true(t, strings.contains(style, ".counter[data-huginn-"))
	expect_true(t, strings.contains(style, "color: red"))
	expect_true(t, strings.contains(ssr, "_write_attr_val(sb, ctx.kind)"))
	expect_true(t, strings.contains(ssr, "_write_val(sb, hg.get(ctx.count))"))
	expect_true(t, strings.contains(ssr, "strings.write_string(sb, \"+1\")"))
	expect_true(t, !strings.contains(ssr, "@click"))

	// hydrate locates SSR nodes by comment markers / hydration ids instead of fragile child-index paths
	expect_true(t, strings.has_prefix(hydrate, "#+build js\npackage components\n"))
	expect_true(t, strings.contains(hydrate, "hydrate_Counter :: proc(root: dom.DOM_Node, ctx: ^State)"))
	expect_true(t, strings.contains(hydrate, "_Bind_0 :: struct"))
	expect_true(t, !strings.contains(hydrate, "_Attr_0 :: struct"))
	expect_true(t, strings.contains(hydrate, "dom.set_text(b.node, hg.text(hg.get(b.ctx.count)))"))
	expect_true(t, strings.contains(hydrate, "dom.find_comment(root, \"hg-t:"))
	expect_true(t, strings.contains(hydrate, "dom.find_attr(root, \"data-hg-id\", "))
	expect_true(t, strings.contains(hydrate, `dom.on_event(_e0, "click", proc(data: rawptr) { increment(cast(^State)data) }, rawptr(ctx))`))
}

@(test)
test_sfc_scoped_css_nested_media :: proc(t: ^testing.T) {
	opts := SFC_OPTS
	src := `<script lang="odin">State :: struct {}</script><template><div class="box"><span>ok</span></div></template><style>
.box { width: 170px; }
@media (max-width: 760px) {
	.box { width: 100%; }
	.label { display: none; }
}
@media (max-width: 640px) {
	.box { padding: 4px; }
}
@keyframes pulse { from { opacity: 0; } to { opacity: 1; } }
</style>`
	files, err := sfc.compile(src, opts)
	testing.expect_value(t, err, "")
	defer free_files(files)
	style := ""
	for f in files do if strings.has_suffix(f.name, "_style.gen.odin") do style = f.content
	expect_true(t, strings.contains(style, ".box[data-huginn-"))
	expect_true(t, strings.contains(style, "@media (max-width: 760px)"))
	expect_true(t, strings.contains(style, "@media (max-width: 640px)"))
	expect_true(t, !strings.contains(style, "max-width[data-huginn-"))
	expect_true(t, strings.contains(style, ".box[data-huginn-"))
	expect_true(t, strings.contains(style, ".label[data-huginn-"))
	// Keyframe steps are not selectors and must stay untouched.
	expect_true(t, strings.contains(style, "@keyframes pulse"))
	expect_true(t, !strings.contains(style, "from[data-huginn-"))
}

@(test)
test_sfc_compiler_rejects_unsupported_template_shapes :: proc(t: ^testing.T) {
	// Missing template.
	files, err := sfc.compile(`<script lang="odin">State :: struct{}</script>`, SFC_OPTS)
	expect_true(t, len(files) == 0)
	expect_true(t, strings.contains(err, "missing <template>"))

	// Mixed text + interpolation.
	mixed := `<script lang="odin">State :: struct{}</script><template><div>Hello {ctx.x}</div></template>`
	files, err = sfc.compile(mixed, SFC_OPTS)
	expect_true(t, len(files) == 0)
	expect_true(t, strings.contains(err, "mixed text"))

	// Unterminated attribute expression.
	bad_attr := `<script lang="odin">State :: struct{}</script><template><div class={ctx.x></div></template>`
	files, err = sfc.compile(bad_attr, SFC_OPTS)
	expect_true(t, len(files) == 0)
	expect_true(t, strings.contains(err, "unterminated attribute expression"))

	// Empty event handler expression.
	bad_event := `<script lang="odin">State :: struct{}</script><template><button @click={}></button></template>`
	files, err = sfc.compile(bad_event, SFC_OPTS)
	expect_true(t, len(files) == 0)
	expect_true(t, strings.contains(err, "empty event handler"))
}

@(test)
test_sfc_compiler_compiles_example_file :: proc(t: ^testing.T) {
	src, rerr := os.read_entire_file("examples/sfc_counter/counter.hg", context.allocator)
	expect_true(t, rerr == nil)
	defer delete(src)

	files, err := sfc.compile(string(src), SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	testing.expect_value(t, len(files), 6)

}

@(test)
test_sfc_if_block_codegen_and_errors :: proc(t: ^testing.T) {
	src := `<script lang="odin">State :: struct { show: ^hg.Signal(bool) }</script>
<template><div>{#if hg.get(ctx.show)}<span>yes</span>{:else}<span>no</span>{/if}</div></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	ssr := ""
	hydrate := ""
	for f in files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(ssr, "<!--hg-if:1-->"))
	expect_true(t, strings.contains(ssr, "<!--hg-eif:1-->"))
	expect_true(t, strings.contains(ssr, "if hg.get(ctx.show) {"))
	expect_true(t, !strings.contains(ssr, "<huginn-if"))
	expect_true(t, !strings.contains(ssr, "_display_write"))
	expect_true(t, strings.contains(hydrate, "dom.find_comment(root, \"hg-if:1\")"))
	expect_true(t, strings.contains(hydrate, "dom.create_fragment"))
	expect_true(t, strings.contains(hydrate, "dom.branch_capture"))
	expect_true(t, strings.contains(hydrate, "dom.branch_restore"))
	expect_true(t, strings.contains(hydrate, "_if_1_build_t"))
	expect_true(t, strings.contains(hydrate, "_if_1_build_e"))
	expect_true(t, !strings.contains(hydrate, "dom.set_display"))

	// {:else if ...} compiles into nested If nodes
	chain := `<script lang="odin">State :: struct { a: ^hg.Signal(bool), b: ^hg.Signal(bool) }</script>
<template><div>{#if hg.get(ctx.a)}<span>a</span>{:else if hg.get(ctx.b)}<span>b</span>{:else}<span>c</span>{/if}</div></template>`
	chain_files, chain_err := sfc.compile(chain, SFC_OPTS)
	testing.expect_value(t, chain_err, "")
	chain_hydrate := ""
	for f in chain_files {
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do chain_hydrate = f.content
	}
	expect_true(t, strings.contains(chain_hydrate, "_if_1_build_t"))
	expect_true(t, strings.contains(chain_hydrate, "_if_2_build_t"))
	free_files(chain_files)

	// Unclosed {#if}
	bad := `<script lang="odin">State :: struct{}</script><template><div>{#if ctx.x}<span>x</span></div></template>`
	bad_files, bad_err := sfc.compile(bad, SFC_OPTS)
	expect_true(t, len(bad_files) == 0)
	expect_true(t, strings.contains(bad_err, "unclosed") || strings.contains(bad_err, "expected"))
}

@(test)
test_sfc_ssr_only_if_renders_active_branch_only :: proc(t: ^testing.T) {
	src := `<script lang="odin">State :: struct { show: bool, other: bool }</script>
<template><div>{#if ctx.show}<span>yes</span>{/if}{#if ctx.other}<b>a</b>{:else}<i>b</i>{/if}</div></template>`
	opts := SFC_OPTS
	opts.ssr_only = true
	files, err := sfc.compile(src, opts)
	testing.expect_value(t, err, "")
	defer free_files(files)
	ssr := ""
	for f in files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
	}
	expect_true(t, strings.contains(ssr, "if ctx.show {"))
	expect_true(t, strings.contains(ssr, "if ctx.other {"))
	expect_true(t, strings.contains(ssr, "} else {"))
	expect_true(t, !strings.contains(ssr, "<huginn-if"))
	expect_true(t, !strings.contains(ssr, "_display_write"))
}

@(test)
test_sfc_compound_plain_field_condition_is_static :: proc(t: ^testing.T) {
	src := `<script lang="odin">State :: struct { a: bool, b: bool }</script>
<template><div>{#if ctx.a && !ctx.b}<span>yes</span>{:else}<span>no</span>{/if}</div></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	ssr, hydrate := "", ""
	for f in files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(ssr, "if ctx.a && !ctx.b {"))
	expect_true(t, !strings.contains(ssr, "hg-if:"))
	expect_true(t, !strings.contains(hydrate, "dom.find_comment(root, \"hg-if:"))
}

@(test)
test_sfc_each_block_codegen_and_errors :: proc(t: ^testing.T) {
	src := `<script lang="odin">State :: struct { items: ^hg.Signal([]string) }</script>
<template><ul>{#each hg.get(ctx.items) as item}<li class="item">{item}</li>{/each}</ul></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	ssr := ""
	hydrate := ""
	for f in files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(ssr, "<!--hg-each:"))
	expect_true(t, strings.contains(ssr, "<!--hg-eeach:"))
	expect_true(t, !strings.contains(ssr, "huginn-each"))
	expect_true(t, strings.contains(ssr, "for item in hg.get(ctx.items) {"))
	expect_true(t, strings.contains(ssr, "_write_val(sb, item)"))

	expect_true(t, strings.contains(hydrate, "_Each_0 :: struct"))
	expect_true(t, strings.contains(hydrate, "_each_0_build :: proc(ctx: ^State, item: $T_Item_0) -> dom.DOM_Node"))
	expect_true(t, strings.contains(hydrate, "dom.find_comment(root, \"hg-each:"))
	expect_true(t, strings.contains(hydrate, "dom.find_comment(root, \"hg-eeach:"))
	expect_true(t, strings.contains(hydrate, "dom.branch_clear(b.start, b.end)"))
	expect_true(t, strings.contains(hydrate, "dom.branch_restore(b.start, b.end, b.frag)"))
	expect_true(t, !strings.contains(hydrate, "huginn-each"))
	expect_true(t, strings.contains(hydrate, `dom.create_element("li")`))
	expect_true(t, strings.contains(hydrate, `hg.text(b.item_0)`))

	// SSR-only components omit anchors/wrappers entirely.
	ssr_opts := SFC_OPTS
	ssr_opts.ssr_only = true
	so_files, so_err := sfc.compile(src, ssr_opts)
	testing.expect_value(t, so_err, "")
	for f in so_files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") {
			expect_true(t, !strings.contains(f.content, "hg-each:"))
			expect_true(t, !strings.contains(f.content, "huginn-each"))
			expect_true(t, strings.contains(f.content, "for item in hg.get(ctx.items) {"))
		}
	}
	free_files(so_files)

	// each body must have a single root element
	bad := `<script lang="odin">State :: struct{}</script><template><ul>{#each ctx.items as item}<li>a</li><li>b</li>{/each}</ul></template>`
	bad_files, bad_err := sfc.compile(bad, SFC_OPTS)
	expect_true(t, len(bad_files) == 0)
	expect_true(t, strings.contains(bad_err, "exactly one root element"))

	// nested {#each} inside {#each} is supported
	nested := `<script lang="odin">State :: struct{}</script><template><ul>{#each ctx.items as item}<li>{#each ctx.sub as sub}<b title={item}>{sub}</b>{/each}</li>{/each}</ul></template>`
	nested_files, nested_err := sfc.compile(nested, SFC_OPTS)
	testing.expect_value(t, nested_err, "")
	testing.expect_value(t, len(nested_files), 5)
	nested_ssr, nested_hy := "", ""
	for f in nested_files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do nested_ssr = f.content
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do nested_hy = f.content
	}
	expect_true(t, strings.contains(nested_ssr, "for item in ctx.items {"))
	expect_true(t, strings.contains(nested_ssr, "for sub in ctx.sub {"))
	expect_true(t, strings.contains(nested_hy, "_EachRun_1 :: struct"))
	expect_true(t, strings.contains(nested_hy, "_each_1_build :: proc(ctx: ^State, item: $T_Item_0, sub: $T_Item_1)"))
	expect_true(t, strings.contains(nested_hy, `dom.set_attr(b.node, "title", hg.text(b.item_0))`))
	expect_true(t, strings.contains(nested_hy, `dom.create_comment("hg-each:1")`))
	expect_true(t, strings.contains(nested_hy, `dom.create_comment("hg-eeach:1")`))
	expect_true(t, !strings.contains(nested_hy, "huginn-each"))
	expect_true(t, !strings.contains(nested_ssr, "huginn-each"))
	free_files(nested_files)
}

@(test)
test_sfc_keyed_each_codegen :: proc(t: ^testing.T) {
	src := `<script lang="odin">Item :: struct { id: i64, label: string }\nState :: struct { items: ^hg.Signal([]Item) }</script>
<template><ul>{#each hg.get(ctx.items) as item (item.id)}<li>{item.label}</li>{/each}</ul></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	hydrate := ""
	for f in files {
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(hydrate, "import \"core:strings\""))
	expect_true(t, strings.contains(hydrate, "_Each_0_Entry :: struct"))
	expect_true(t, strings.contains(hydrate, "entries: [dynamic]_Each_0_Entry"))
	expect_true(t, strings.contains(hydrate, `hg.text(item.id)`))
	expect_true(t, strings.contains(hydrate, "strings.clone(_key, hg.allocator(_sc))"))
	expect_true(t, strings.contains(hydrate, "_each_0_cleanup"))
	expect_true(t, strings.contains(hydrate, "hg.destroy_scope(_old.child)"))
	expect_true(t, strings.contains(hydrate, "dom.branch_clear(b.start, b.end)"))
	expect_true(t, strings.contains(hydrate, "dom.insert_before(b.end, _node)"))
	expect_true(t, strings.contains(hydrate, "dom.detach(_old.node)"))
	expect_true(t, strings.contains(hydrate, "dom.reorder_between(b.start, b.end, _ids[:])"))
	expect_true(t, !strings.contains(hydrate, "huginn-each"))

	bad := `<script lang="odin">State :: struct{}</script><template><ul>{#each ctx.items as item ()}<li>a</li>{/each}</ul></template>`
	bad_files, bad_err := sfc.compile(bad, SFC_OPTS)
	expect_true(t, len(bad_files) == 0)
	expect_true(t, strings.contains(bad_err, "empty {#each} key expression"))
}

@(test)
test_sfc_server_action_request_context :: proc(t: ^testing.T) {
	src := `<script lang="odin">
State :: struct { count: ^hg.Signal(int) }
@(server_action)
whoami :: proc(req: ^server.Request, factor: i64) -> string {
	_ = factor
	return server.get_local(req, "uid")
}
</script><template><div>{hg.get(ctx.count)}</div></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	actions := ""
	script := ""
	for f in files {
		if strings.has_suffix(f.name, "_actions.gen.odin") do actions = f.content
		if strings.has_suffix(f.name, "_script.gen.odin") do script = f.content
	}
	expect_true(t, strings.contains(actions, "import server "))
	expect_true(t, strings.contains(actions, "whoami :: proc(req: ^server.Request, factor: i64) -> string"))
	expect_true(t, strings.contains(actions, "huginn_action_fallback :: proc(user: rawptr, req: ^server.Request, res: ^server.Response, name: string"))
	expect_true(t, strings.contains(actions, "arg_0: i64"))
	expect_true(t, strings.contains(actions, `_result := whoami(req, arg_0)`))
	expect_true(t, strings.contains(script, "whoami_rpc :: proc(factor: i64, user: rawptr"))
	expect_true(t, !strings.contains(script, "whoami_rpc :: proc(req: ^server.Request"))
}

@(test)
test_sfc_bind_directives_and_event_modifiers :: proc(t: ^testing.T) {
	src := `<script lang="odin">State :: struct { name: ^hg.Signal(string), agree: ^hg.Signal(bool) }\nsave :: proc(ctx: ^State) {}</script>
<template><form @submit.prevent.stop={save}><input bind:value={ctx.name} /><input type="checkbox" bind:checked={ctx.agree} /></form></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	hydrate := ""
	for f in files {
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(hydrate, `dom.on_event(_e0, "submit", proc(data: rawptr) { save(cast(^State)data) }, rawptr(ctx), true, true)`))
	expect_true(t, strings.contains(hydrate, `dom.set_value(b.node, hg.text(hg.get(b.ctx.name)))`))
	expect_true(t, strings.contains(hydrate, `hg.set(_d.ctx.name, _val)`))
	expect_true(t, strings.contains(hydrate, `dom.set_bool_attr(b.node, "checked", hg.get(b.ctx.agree))`))
	expect_true(t, strings.contains(hydrate, `hg.set(_d.ctx.agree, _checked)`))
	ssr := ""
	for f in files {
		if strings.has_suffix(f.name, "_ssr.gen.odin") do ssr = f.content
	}
	expect_true(t, strings.contains(ssr, "Keep an empty text node in SSR output"))

	bad := `<script lang="odin">State :: struct{}</script><template><input bind:foo={ctx.x} /></template>`
	bad_files, bad_err := sfc.compile(bad, SFC_OPTS)
	expect_true(t, len(bad_files) == 0)
	expect_true(t, strings.contains(bad_err, "unsupported bind directive"))
}

@(test)
test_sfc_form_action_codegen :: proc(t: ^testing.T) {
	src := `<script lang="odin">
State :: struct {}
@(form_action)
submit :: proc(req: ^server.Request, res: ^server.Response) -> bool {
	_ = hg.get_env()
	_ = req
	_ = res
	return true
}
</script>
<template><form method="POST"><button>Send</button></form></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	testing.expect_value(t, len(files), 6)
	script, form := "", ""
	for f in files {
		if strings.has_suffix(f.name, "_script.gen.odin") do script = f.content
		if strings.has_suffix(f.name, "_form.gen.odin") do form = f.content
	}
	expect_true(t, len(script) > 0 && len(form) > 0)
	expect_true(t, !strings.contains(script, "@(form_action)"))
	expect_true(t, !strings.contains(script, "submit :: proc"))
	expect_true(t, strings.contains(form, "#+build !js"))
	expect_true(t, strings.contains(form, `import hg "../../../core"`))
	expect_true(t, strings.contains(form, `import server "../../../server"`))
	expect_true(t, strings.contains(form, "submit :: proc(req: ^server.Request, res: ^server.Response) -> bool"))
	expect_true(t, strings.contains(form, "huginn_form_action :: proc(req: ^server.Request, res: ^server.Response) -> bool"))
	expect_true(t, strings.contains(form, "return submit(req, res)"))

	dup := `<script lang="odin">
@(form_action)
a :: proc(req: ^server.Request, res: ^server.Response) -> bool { return false }
@(form_action)
b :: proc(req: ^server.Request, res: ^server.Response) -> bool { return false }
</script><template><div>x</div></template>`
	dup_files, dup_err := sfc.compile(dup, SFC_OPTS)
	expect_true(t, len(dup_files) == 0)
	expect_true(t, strings.contains(dup_err, "at most one @(form_action)"))

	// Structured server.Form_Result return type.
	res_src := `<script lang="odin">
@(form_action)
submit :: proc(req: ^server.Request, res: ^server.Response) -> server.Form_Result {
	_ = req
	_ = res
	return server.Form_Result{status = 400}
}
</script><template><form method="POST"><button>Send</button></form></template>`
	res_files, res_err := sfc.compile(res_src, SFC_OPTS)
	testing.expect_value(t, res_err, "")
	defer free_files(res_files)
	res_form := ""
	for f in res_files {
		if strings.has_suffix(f.name, "_form.gen.odin") do res_form = f.content
	}
	expect_true(t, strings.contains(res_form, `_result := submit(req, res)`))
	expect_true(t, strings.contains(res_form, `return server.apply_form_result(req, res, _result)`))

	bad_ret := `<script lang="odin">
@(form_action)
submit :: proc(req: ^server.Request, res: ^server.Response) -> i32 { _ = req; _ = res; return 0 }
</script><template><form method="POST"><button>Send</button></form></template>`
	br_files, br_err := sfc.compile(bad_ret, SFC_OPTS)
	expect_true(t, len(br_files) == 0)
	expect_true(t, strings.contains(br_err, "form_action must return bool or server.Form_Result"))
}

@(test)
test_sfc_form_value_event_helper :: proc(t: ^testing.T) {
	src := `<script lang="odin">
State :: struct { result: ^hg.Signal(string) }
on_submit :: proc(ctx: ^State, email: string) { _ = ctx; _ = email }
</script>
<template><form @submit.prevent={on_submit(ctx, form_value("email"))}><input name="email" /></form></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	hydrate := ""
	for f in files {
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(hydrate, `import "core:strings"`))
	expect_true(t, strings.contains(hydrate, `_huginn_form_value :: proc(node: dom.DOM_Node, name: string) -> string`))
	expect_true(t, strings.contains(hydrate, `dom.get_form_value(node, name, _buf[:])`))
	expect_true(t, strings.contains(hydrate, `_EvNode_0 :: struct { ctx: ^State, node: dom.DOM_Node }`))
	expect_true(t, strings.contains(hydrate, `on_submit(_d.ctx, _huginn_form_value(_d.node, "email"))`))
	expect_true(t, strings.contains(hydrate, `rawptr(_evd_0), true, false`))
}

@(test)
test_sfc_form_data_and_checked_helpers :: proc(t: ^testing.T) {
	src := `<script lang="odin">
State :: struct {}
on_submit :: proc(ctx: ^State, form: hg.Form_Data, email: string, agreed: bool) { _ = ctx; _ = form; _ = email; _ = agreed }
</script>
<template><form @submit.prevent={on_submit(ctx, form_data, form_value("email"), form_checked("terms"))}><input name="email" /></form></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	hydrate := ""
	for f in files {
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(hydrate, `_huginn_form_data :: proc(node: dom.DOM_Node) -> hg.Form_Data`))
	expect_true(t, strings.contains(hydrate, `dom.get_form_serialized(node, _buf[:])`))
	expect_true(t, strings.contains(hydrate, `_huginn_form_checked :: proc(node: dom.DOM_Node, name: string) -> bool`))
	expect_true(t, strings.contains(hydrate, `dom.get_form_checked(node, name)`))
	expect_true(t, strings.contains(hydrate, `on_submit(_d.ctx, _huginn_form_data(_d.node), _huginn_form_value(_d.node, "email"), _huginn_form_checked(_d.node, "terms"))`))
}

@(test)
test_sfc_server_action_codegen :: proc(t: ^testing.T) {
	src := `<script lang="odin">
State :: struct { count: ^hg.Signal(int) }

@(server_action)
double :: proc(x: i64, factor: i64) -> i64 {
	return x * factor
}

req :: proc(ctx: ^State) {
	double_rpc(i64(hg.get(ctx.count)), 2, rawptr(ctx), done)
}

done :: proc(user: rawptr, res: i64, err: string) {
	_ = user
	_ = res
	_ = err
}
</script>
<template><div><span>{hg.get(ctx.count)}</span><button @click={req}>x2</button></div></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	testing.expect_value(t, len(files), 6)
	script := ""
	actions := ""
	for f in files {
		if strings.has_suffix(f.name, "_script.gen.odin") do script = f.content
		if strings.has_suffix(f.name, "_actions.gen.odin") do actions = f.content
	}
	// action body is moved to the server-only file
	expect_true(t, strings.contains(actions, "double :: proc(x: i64, factor: i64) -> i64"))
	expect_true(t, strings.contains(actions, "huginn_action_fallback :: proc"))
	expect_true(t, strings.contains(actions, `case "double":`))
	expect_true(t, strings.contains(actions, "arg_0: i64"))
	expect_true(t, strings.contains(actions, "arg_1: i64"))
	expect_true(t, strings.contains(actions, "hg.decode_typed(&r, &arg_0, allocator)"))
	expect_true(t, strings.contains(actions, "_result := double(arg_0, arg_1)"))
	expect_true(t, strings.contains(actions, "hg.encode_typed(&w, &_result)"))
	expect_true(t, !strings.contains(script, "return x * factor"))
	// client stub
	expect_true(t, strings.contains(script, "double_rpc :: proc(x: i64, factor: i64, user: rawptr, cb:"))
	expect_true(t, strings.contains(script, `driver_js.rpc_call("double"`))
	expect_true(t, strings.contains(script, "import driver_js"))
}

@(test)
test_sfc_each_item_event_handler_arity :: proc(t: ^testing.T) {
	src := `<script lang="odin">
State :: struct { items: ^hg.Signal([]string) }
remove :: proc(ctx: ^State, item: string) { _ = ctx; _ = item }
</script>
<template><ul>{#each hg.get(ctx.items) as item}<li><span>{item}</span><button @click={remove}>x</button></li>{/each}</ul></template>`
	files, err := sfc.compile(src, SFC_OPTS)
	testing.expect_value(t, err, "")
	defer free_files(files)
	hydrate := ""
	for f in files {
		if strings.has_suffix(f.name, "_hydrate.gen.odin") do hydrate = f.content
	}
	expect_true(t, strings.contains(hydrate, "_EvItem_") && strings.contains(hydrate, "item_0: T_Item_0,"))
	expect_true(t, strings.contains(hydrate, "remove(d.ctx, d.item_0)"))
	expect_true(t, strings.contains(hydrate, "hg.allocator(hg.get_env().current_scope)"))
}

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
