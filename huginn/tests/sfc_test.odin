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

