package tests

import "core:strings"
import "core:testing"
import sfc "../compiler/sfc"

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

