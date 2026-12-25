// Huginn SFC compiler MVP.
//
// Supported .hg subset:
//   <script lang="odin"> ... State / setup(ctx) / handlers using ctx ... </script>
//   <template> one root element with static attrs, static text, one
//              `{expr}` per element (the element's whole content), and
//              `@event={handler}` where handler is an identifier </template>
//   <style> ignored for now </style>
//
// The script block is copied verbatim into the generated package (no package
// line, no imports needed: the compiler injects `hg`/`dom`/`fmt`/`strings`
// imports when it sees them). Template expressions refer to `ctx.<field>`;
// handlers are procs taking `ctx: ^State`.
//
// Output: three files in a package:
//   <name>_script.gen.odin    user State/setup/handlers
//   <name>_ssr.gen.odin       #+build !js  ssr_<Name>(sb, ctx)
//   <name>_hydrate.gen.odin   #+build js   hydrate_<Name>(root, ctx)
package sfc

import minify "../minify"
import "core:fmt"
import "core:strings"

gen_hydrate_file :: proc(comp: Component, texts: []Text_Binding, events: []Event_Binding, attrs: []Attr_Binding, ifs: []If_Binding, eachs: []Each_Binding, raws: []Raw_Binding, slot_names: []string, root: ^T_Node, scope_attr: string, opts: Compile_Options) -> string {
	hy_texts := make([dynamic]Text_Binding, 0, len(texts))
	defer delete(hy_texts)
	for t in texts {
		if expr_is_plain_ctx_field(t.expr) do continue
		append(&hy_texts, t)
	}
	hy_attrs := make([dynamic]Attr_Binding, 0, len(attrs))
	defer delete(hy_attrs)
	for a in attrs {
		if expr_is_plain_ctx_field(a.expr) do continue
		append(&hy_attrs, a)
	}
	hy_ifs := make([dynamic]If_Binding, 0, len(ifs))
	defer delete(hy_ifs)
	for f in ifs {
		if expr_is_plain_ctx_field(f.cond) do continue
		append(&hy_ifs, f)
	}
	sb := strings.builder_make()
	strings.write_string(&sb, "#+build js\n")
	strings.write_string(&sb, "package ")
	strings.write_string(&sb, opts.package_name)
	strings.write_string(&sb, "\n\n")

	all_exprs := strings.builder_make()
	for t in hy_texts {
		strings.write_string(&all_exprs, t.expr)
		strings.write_byte(&all_exprs, '\n')
	}
	for a in hy_attrs {
		strings.write_string(&all_exprs, a.expr)
		strings.write_byte(&all_exprs, '\n')
	}
	for f in hy_ifs {
		strings.write_string(&all_exprs, f.cond)
		strings.write_byte(&all_exprs, '\n')
	}
	for r in raws {
		strings.write_string(&all_exprs, r.expr)
		strings.write_byte(&all_exprs, '\n')
	}
	event_needs_node := false
	for e in events {
		if !is_ident(e.handler) && event_uses_input_state(e.handler) do event_needs_node = true
	}
	need_form_value := tree_uses_form_value(root)
	need_form_checked := tree_uses_form_checked(root)
	need_form_data := tree_uses_form_data(root)
	need_fmt := false
	need_strings := tree_event_uses_input_value(root) || tree_has_keyed_each(root) || need_form_value
	can_render := !tree_needs_dynamic_child(root, opts.children) && !event_needs_item_builder(comp.script, events)
	need_hg := true
	write_imports(&sb, need_strings = need_strings, need_fmt = need_fmt, need_hg = need_hg, need_dom = true, opts = opts)
	for ch in opts.children {
		if ch.has_render && contains_tree_child(root, ch.tag) {
			strings.write_string(&sb, "import ")
			strings.write_string(&sb, ch.alias)
			strings.write_string(&sb, " ")
			write_odin_string(&sb, ch.import_path)
			strings.write_byte(&sb, '\n')
		}
	}
	strings.builder_destroy(&all_exprs)
	strings.write_byte(&sb, '\n')

	strings.write_string(&sb, `@(private="file")
_Huginn_Root :: struct { ctx: ^State, root: dom.DOM_Node }
_huginn_roots: [dynamic]_Huginn_Root
_huginn_root_set :: proc(ctx: ^State, root: dom.DOM_Node) {
	for &e in _huginn_roots {
		if e.ctx == ctx { e.root = root; return }
	}
	append(&_huginn_roots, _Huginn_Root{ctx = ctx, root = root})
}
_huginn_root_get :: proc(ctx: ^State) -> dom.DOM_Node {
	for e in _huginn_roots {
		if e.ctx == ctx do return e.root
	}
	return dom.DOM_Node(0)
}
_huginn_root_clear :: proc(data: rawptr) {
	ctx := cast(^State)data
	for i := 0; i < len(_huginn_roots); i += 1 {
		if _huginn_roots[i].ctx == ctx {
			ordered_remove(&_huginn_roots, i)
			return
		}
	}
}
emit :: proc(ctx: ^State, name: string, detail: string = "") {
	root := _huginn_root_get(ctx)
	if root != 0 do dom.dispatch_event(root, name, detail)
}
event_detail :: proc() -> string {
	return dom.event_detail()
}

`)
	defs := strings.builder_make()
	if need_form_value {
		strings.write_string(&sb, `@(private="file")
_huginn_form_value :: proc(node: dom.DOM_Node, name: string) -> string {
	_buf: [512]u8
	_raw := dom.get_form_value(node, name, _buf[:])
	return strings.clone(_raw, hg.allocator(hg.get_env().current_scope))
}

`)
	}
	if need_form_checked {
		strings.write_string(&sb, `@(private="file")
_huginn_form_checked :: proc(node: dom.DOM_Node, name: string) -> bool {
	return dom.get_form_checked(node, name)
}

`)
	}
	if need_form_data {
		strings.write_string(&sb, `@(private="file")
_huginn_form_data :: proc(node: dom.DOM_Node) -> hg.Form_Data {
	_buf: [8192]u8
	_raw := dom.get_form_serialized(node, _buf[:])
	return hg.parse_form(transmute([]u8)_raw, hg.allocator(hg.get_env().current_scope))
}

`)
	}
	next_each_id := len(eachs)
	for e, i in eachs {
		emit_each_codegen(&sb, e, i, scope_attr, comp.script, &next_each_id, &defs)
	}


	for a, i in hy_attrs {
		name := fmt.tprintf("_Attr_%d", i)
		run := fmt.tprintf("_attr_%d_run", i)
		strings.write_string(&sb, "@(private=\"file\")\n")
		strings.write_string(&sb, name)
		strings.write_string(&sb, " :: struct {\n\tctx: ^State,\n\tnode: dom.DOM_Node,\n}\n\n")
		strings.write_string(&sb, "@(private=\"file\")\n")
		strings.write_string(&sb, run)
		strings.write_string(&sb, " :: proc(b: ")
		strings.write_string(&sb, name)
		strings.write_string(&sb, ") {\n\t")
		if is_bool_attr(a.name) {
			strings.write_string(&sb, "dom.set_bool_attr(b.node, ")
			write_odin_string(&sb, a.name)
			strings.write_string(&sb, ", ")
			strings.write_string(&sb, replace_ctx(a.expr))
			strings.write_string(&sb, ")\n}\n\n")
		} else if a.name == "value" {
			strings.write_string(&sb, "dom.set_value(b.node, hg.text(")
			strings.write_string(&sb, replace_ctx(a.expr))
			strings.write_string(&sb, "))\n}\n\n")
		} else if a.name == "innerHTML" {
			strings.write_string(&sb, "dom.set_html(b.node, hg.text(")
			strings.write_string(&sb, replace_ctx(a.expr))
			strings.write_string(&sb, "))\n}\n\n")
		} else if strings.has_prefix(a.name, "data-") {
			strings.write_string(&sb, "if _dv := hg.text(")
			strings.write_string(&sb, replace_ctx(a.expr))
			strings.write_string(&sb, "); _dv != \"__HUGINN_OMIT__\" { dom.set_attr(b.node, ")
			write_odin_string(&sb, a.name)
			strings.write_string(&sb, ", _dv) }\n}\n\n")
		} else {
			strings.write_string(&sb, "dom.set_attr(b.node, ")
			write_odin_string(&sb, a.name)
			strings.write_string(&sb, ", hg.text(")
			strings.write_string(&sb, replace_ctx(a.expr))
			strings.write_string(&sb, "))\n}\n\n")
		}
	}

	for t, i in hy_texts {
		name := fmt.tprintf("_Bind_%d", i)
		run := fmt.tprintf("_bind_%d_run", i)
		strings.write_string(&sb, "@(private=\"file\")\n")
		strings.write_string(&sb, name)
		strings.write_string(&sb, " :: struct {\n\tctx: ^State,\n\tnode: dom.DOM_Node,\n}\n\n")
		strings.write_string(&sb, "@(private=\"file\")\n")
		strings.write_string(&sb, run)
		strings.write_string(&sb, " :: proc(b: ")
		strings.write_string(&sb, name)
		strings.write_string(&sb, ") {\n\tdom.set_text(b.node, hg.text(")
		strings.write_string(&sb, replace_ctx(t.expr))
		strings.write_string(&sb, "))\n}\n\n")
	}

	if can_render {
		has_mount := script_defines_proc(comp.script, "on_mount")
		has_destroy := script_defines_proc(comp.script, "on_destroy")
		if has_destroy {
			strings.write_string(&sb, "@(private=\"file\")\n_render_destroy_")
			strings.write_string(&sb, opts.component_name)
			strings.write_string(&sb, " :: proc(data: rawptr) { on_destroy(cast(^State)data) }\n\n")
		}
		strings.write_string(&sb, "render_")
		strings.write_string(&sb, opts.component_name)
		strings.write_string(&sb, " :: proc(parent: dom.DOM_Node, props: Props, _slots: []dom.Slot_Node = nil) -> dom.DOM_Node {\n")
		strings.write_string(&sb, "\tctx := new(State, hg.allocator(hg.get_env().current_scope))\n\tsetup(ctx, props)\n")
		strings.write_string(&sb, "\t_counter := 0\n")
		counter := 0
		emit_build_node(&sb, root, "parent", "_root", nil, &counter, scope_attr, comp.script, &next_each_id, &defs, "_slots")
		strings.write_string(&sb, "\t_huginn_root_set(ctx, _root)\n\t_ = hg.on_cleanup(hg.get_env().current_scope, _huginn_root_clear, rawptr(ctx))\n")
		if has_mount do strings.write_string(&sb, "\ton_mount(ctx)\n")
		if has_destroy {
			strings.write_string(&sb, "\t_ = hg.on_cleanup(hg.get_env().current_scope, _render_destroy_")
			strings.write_string(&sb, opts.component_name)
			strings.write_string(&sb, ", rawptr(ctx))\n")
		}
		strings.write_string(&sb, "\treturn _root\n}\n\n")
	}
	strings.write_string(&sb, "hydrate_")
	strings.write_string(&sb, opts.component_name)
	strings.write_string(&sb, " :: proc(root: dom.DOM_Node, ctx: ^State) {\n")
	strings.write_string(&sb, "\t_ = ctx\n\t_huginn_root_set(ctx, root)\n\t_ = hg.on_cleanup(hg.get_env().current_scope, _huginn_root_clear, rawptr(ctx))\n")

	for t, i in hy_texts {
		node_var := fmt.tprintf("_n%d", i)
		marker := fmt.tprintf("hg-t:%d", t.hydrate_id)
		strings.write_byte(&sb, '\t')
		strings.write_string(&sb, "{\n")
		strings.write_string(&sb, fmt.tprintf("\t\t_t%d := dom.find_comment(root, ", i))
		write_odin_string(&sb, marker)
		strings.write_string(&sb, ")\n")
		strings.write_string(&sb, fmt.tprintf("\t\tif _t%d != 0 ", i))
		strings.write_string(&sb, "{\n")
		strings.write_string(&sb, fmt.tprintf("\t\t\t%s := dom.next_sibling(_t%d)\n", node_var, i))
		strings.write_string(&sb, fmt.tprintf("\t\t\tif %s != 0 ", node_var))
		strings.write_string(&sb, "{\n")
		strings.write_string(&sb, "\t\t\t\t_ = hg.create_effect(")
		strings.write_string(&sb, fmt.tprintf("_Bind_%d", i))
		strings.write_string(&sb, "{ctx = ctx, node = ")
		strings.write_string(&sb, node_var)
		strings.write_string(&sb, "}, ")
		strings.write_string(&sb, fmt.tprintf("_bind_%d_run", i))
		strings.write_string(&sb, ")\n")
		strings.write_string(&sb, "\t\t\t}\n\t\t}\n\t}\n")
	}

	for a, i in hy_attrs {
		node_var := fmt.tprintf("_a%d", i)
		strings.write_byte(&sb, '\t')
		strings.write_string(&sb, "{\n")
		strings.write_string(&sb, fmt.tprintf("\t\t%s := dom.find_attr(root, \"data-hg-id\", ", node_var))
		write_odin_string(&sb, fmt.tprintf("%d", a.hydrate_id))
		strings.write_string(&sb, ")\n")
		strings.write_string(&sb, fmt.tprintf("\t\tif %s != 0 ", node_var))
		strings.write_string(&sb, "{\n")
		strings.write_string(&sb, "\t\t\t_ = hg.create_effect(")
		strings.write_string(&sb, fmt.tprintf("_Attr_%d", i))
		strings.write_string(&sb, "{ctx = ctx, node = ")
		strings.write_string(&sb, node_var)
		strings.write_string(&sb, "}, ")
		strings.write_string(&sb, fmt.tprintf("_attr_%d_run", i))
		strings.write_string(&sb, ")\n")
		strings.write_string(&sb, "\t\t}\n\t}\n")
	}

	for r in raws {
		emit_raw_hydrate(&sb, r)
	}

	for f in hy_ifs {
		emit_if_runtime(&sb, f.node, nil, "", "root", false, scope_attr, comp.script, &next_each_id, &defs, "")
	}

	for e, i in eachs {
		a_var := fmt.tprintf("_each_a%d", i)
		b_var := fmt.tprintf("_each_b%d", i)
		s_var := fmt.tprintf("_each_s%d", i)
		ename := fmt.tprintf("_Each_%d", i)
		strings.write_string(&sb, "\t{\n")
		strings.write_string(&sb, fmt.tprintf("\t\t%s := dom.find_comment(root, ", a_var))
		write_odin_string(&sb, fmt.tprintf("hg-each:%d", e.hydrate_id))
		strings.write_string(&sb, ")\n")
		strings.write_string(&sb, fmt.tprintf("\t\t%s := dom.find_comment(root, ", b_var))
		write_odin_string(&sb, fmt.tprintf("hg-eeach:%d", e.hydrate_id))
		strings.write_string(&sb, ")\n")
		strings.write_string(&sb, fmt.tprintf("\t\tif %s != 0 && %s != 0 ", a_var, b_var))
		strings.write_string(&sb, "{\n")
		strings.write_string(&sb, "\t\t\t")
		strings.write_string(&sb, s_var)
		strings.write_string(&sb, " := new(")
		strings.write_string(&sb, ename)
		strings.write_string(&sb, ", hg.allocator(hg.get_env().current_scope))\n\t\t")
		strings.write_string(&sb, s_var)
		strings.write_string(&sb, "^ = ")
		strings.write_string(&sb, ename)
		if len(e.key_expr) > 0 {
			strings.write_string(&sb, "{ctx = ctx, start = ")
			strings.write_string(&sb, a_var)
			strings.write_string(&sb, ", end = ")
			strings.write_string(&sb, b_var)
			strings.write_string(&sb, ", scope = hg.get_env().current_scope, entries = make([dynamic]")
			strings.write_string(&sb, ename)
			strings.write_string(&sb, "_Entry, context.allocator)}\n\t\t")
			strings.write_string(&sb, "_ = hg.on_cleanup(hg.get_env().current_scope, _each_")
			strings.write_string(&sb, fmt.tprintf("%d", i))
			strings.write_string(&sb, "_cleanup, rawptr(")
			strings.write_string(&sb, s_var)
			strings.write_string(&sb, "))\n\t\t_ = hg.create_effect(")
		} else {
			strings.write_string(&sb, "{ctx = ctx, start = ")
			strings.write_string(&sb, a_var)
			strings.write_string(&sb, ", end = ")
			strings.write_string(&sb, b_var)
			strings.write_string(&sb, ", frag = dom.create_fragment(), child = nil}\n\t\t_ = hg.create_effect(")
		}
		strings.write_string(&sb, s_var)
		strings.write_string(&sb, ", ")
		strings.write_string(&sb, fmt.tprintf("_each_%d_run", i))
		strings.write_string(&sb, ")\n\t\t}\n\t}\n")
	}

	for e, i in events {
		node_var := fmt.tprintf("_e%d", i)
		strings.write_byte(&sb, '\t')
		strings.write_string(&sb, "{\n")
		strings.write_string(&sb, fmt.tprintf("\t\t%s := dom.find_attr(root, \"data-hg-id\", ", node_var))
		write_odin_string(&sb, fmt.tprintf("%d", e.hydrate_id))
		strings.write_string(&sb, ")\n")
		strings.write_string(&sb, fmt.tprintf("\t\tif %s != 0 ", node_var))
		strings.write_string(&sb, "{\n")
		needs_node := !is_ident(e.handler) && event_uses_input_state(e.handler)
		if needs_node {
			ty := fmt.tprintf("_EvNode_%d", i)
			dv := fmt.tprintf("_evd_%d", i)
			strings.write_string(&sb, "\t\t")
			strings.write_string(&sb, ty)
			strings.write_string(&sb, " :: struct { ctx: ^State, node: dom.DOM_Node }\n")
			strings.write_string(&sb, "\t\t")
			strings.write_string(&sb, dv)
			strings.write_string(&sb, " := new(")
			strings.write_string(&sb, ty)
			strings.write_string(&sb, ", hg.allocator(hg.get_env().current_scope))\n\t\t")
			strings.write_string(&sb, dv)
			strings.write_string(&sb, "^ = ")
			strings.write_string(&sb, ty)
			strings.write_string(&sb, "{ctx = ctx, node = ")
			strings.write_string(&sb, node_var)
			strings.write_string(&sb, "}\n")
			strings.write_string(&sb, "\t\tdom.on_event(")
			strings.write_string(&sb, node_var)
			strings.write_string(&sb, ", ")
			write_odin_string(&sb, e.event)
			strings.write_string(&sb, ", proc(data: rawptr) { _d := cast(^")
			strings.write_string(&sb, ty)
			strings.write_string(&sb, ")data; ")
			if uses_input_value(e.handler) {
				strings.write_string(&sb, "_buf: [512]u8; _raw := dom.get_value(_d.node, _buf[:]); _val := strings.clone(_raw, hg.allocator(hg.get_env().current_scope)); ")
			}
			if uses_input_checked(e.handler) {
				strings.write_string(&sb, "_checked := dom.is_checked(_d.node); ")
			}
			strings.write_string(&sb, rewrite_event_expr(e.handler, nil, "_d"))
			strings.write_string(&sb, " }, rawptr(")
			strings.write_string(&sb, dv)
			strings.write_string(&sb, ")")
			append_event_flags(&sb, e.prevent, e.stop)
			strings.write_string(&sb, ")\n")
		} else {
			strings.write_string(&sb, "\t\tdom.on_event(")
			strings.write_string(&sb, node_var)
			strings.write_string(&sb, ", ")
			write_odin_string(&sb, e.event)
			if is_ident(e.handler) {
				strings.write_string(&sb, ", proc(data: rawptr) { ")
				strings.write_string(&sb, e.handler)
				strings.write_string(&sb, "(cast(^State)data) }, rawptr(ctx)")
			} else {
				strings.write_string(&sb, ", proc(data: rawptr) { _c := cast(^State)data; ")
				strings.write_string(&sb, replace_ident(e.handler, "ctx", "_c"))
				strings.write_string(&sb, " }, rawptr(ctx)")
			}
			append_event_flags(&sb, e.prevent, e.stop)
			strings.write_string(&sb, ")\n")
		}
		strings.write_string(&sb, "\t\t}\n\t}\n")
	}

	strings.write_string(&sb, "}\n")
	strings.write_string(&sb, strings.to_string(defs))
	strings.builder_destroy(&defs)
	return strings.to_string(sb)
}


gen_style_file :: proc(comp: Component, scope_attr: string, opts: Compile_Options) -> string {
	sb := strings.builder_make()
	strings.write_string(&sb, "#+build !js\n")
	strings.write_string(&sb, "package ")
	strings.write_string(&sb, opts.package_name)
	strings.write_string(&sb, "\n\n")
	strings.write_string(&sb, "style_")
	strings.write_string(&sb, opts.component_name)
	strings.write_string(&sb, " :: proc() -> string {\n\treturn ")
	scoped_css := scope_css(comp.style, scope_attr)
	mined_css := scoped_css
	if opts.minify {
		mined_css = minify.css(scoped_css)
	}
	write_odin_string(&sb, mined_css)
	if opts.minify do delete(mined_css)
	delete(scoped_css)
	strings.write_string(&sb, "\n}\n")
	return strings.to_string(sb)
}

// Compile one SFC source string into generated files. Caller owns `files[i].content`.
extract_script_imports :: proc(script: string) -> string {
	b := strings.builder_make()
	started := false
	in_block := false
	i := 0
	for i < len(script) {
		line_start := i
		j := i
		for j < len(script) && script[j] != '\n' do j += 1
		line := script[line_start:j]
		trimmed := strings.trim_space(line)
		if in_block {
			strings.write_string(&b, trimmed)
			strings.write_byte(&b, '\n')
			if strings.contains(trimmed, ")") do in_block = false
		} else if strings.has_prefix(trimmed, "import ") || strings.has_prefix(trimmed, "import(") || strings.has_prefix(trimmed, "import (") {
			started = true
			strings.write_string(&b, trimmed)
			strings.write_byte(&b, '\n')
			if strings.contains(trimmed, "(") && !strings.contains(trimmed, ")") do in_block = true
		} else if len(trimmed) == 0 || strings.has_prefix(trimmed, "//") || strings.has_prefix(trimmed, "/*") || strings.has_prefix(trimmed, "*") {
			// skip comments/blanks while looking for imports
		} else if started {
			break
		} else {
			// no leading imports; later imports would still be copied because we only
			// prepend discovered leading import lines
		}
		i = j < len(script) ? j + 1 : j
	}
	return strings.to_string(b)
}

script_defines_proc :: proc(script, name: string) -> bool {
	needle := strings.concatenate([]string{name, " :: proc"}, context.temp_allocator)
	if strings.contains(script, needle) do return true
	needle2 := strings.concatenate([]string{name, "::proc"}, context.temp_allocator)
	return strings.contains(script, needle2)
}

component_has_reactive :: proc(script, template: string) -> bool {
	if strings.contains(script, "Signal") || strings.contains(script, "create_signal") do return true
	if strings.contains(script, "Resource") || strings.contains(script, "create_resource") do return true
	if strings.contains(template, "bind:") do return true
	for i in 0..<len(template) {
		if template[i] != '@' do continue
		if i + 1 < len(template) && template[i + 1] == '(' do continue
		j := i + 1
		for j < len(template) {
			c := template[j]
			ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.' || c == ':'
			if !ok do break
			j += 1
		}
		if j > i + 1 && j + 1 < len(template) && template[j] == '=' && template[j + 1] == '{' do return true
	}
	return false
}

compile :: proc(source: string, opts: Compile_Options) -> (files: []Generated_File, err: string) {
	if !is_ident(opts.component_name) do return nil, "invalid component name"
	if !is_ident(opts.file_stem) do return nil, "invalid file stem"
	if !is_ident(opts.package_name) do return nil, "invalid package name"
	if len(opts.core_import) == 0 || len(opts.dom_import) == 0 {
		return nil, "core_import and dom_import are required"
	}

	comp, serr := split_component(source)
	if len(serr) > 0 do return nil, serr
	opts := opts
	opts.user_imports = extract_script_imports(comp.script)

	remaining, actions, aerr := extract_actions(comp.script)
	if len(aerr) > 0 do return nil, aerr
	form_remaining, form_action, has_form_action, ferr := extract_form_action(remaining)
	if len(ferr) > 0 {
		delete(remaining)
		return nil, ferr
	}
	comp.script = form_remaining
	defer {
		delete(remaining)
		if has_form_action do delete(form_remaining)
	}

	root, terr := parse_template(comp.template)
	if len(terr) > 0 do return nil, terr
	defer destroy_tree(root)

	mark_children(root, opts.children)
	mark_static_children(root, opts.inline_static_children)
	allow_child_in_each := !component_has_reactive(comp.script, comp.template)
	if verr := validate_tree(root, nil, false, false, false, allow_child_in_each); len(verr) > 0 do return nil, verr
	declared_slots := make([dynamic]string)
	defer delete(declared_slots)
	if slot_err := validate_slot_names(root, &declared_slots); len(slot_err) > 0 do return nil, slot_err
	if opts.is_layout {
		if len(declared_slots) > 1 do return nil, "layout supports a single <slot />"
		if len(declared_slots) == 1 && len(declared_slots[0]) > 0 do return nil, "layout does not support named slots yet"
		if slot_has_fallback(root) do return nil, "layout slot fallback is not supported yet"
	}

	scope_attr := fmt.tprintf("data-huginn-%08x", fnv1a(comp.script))

	next_hydrate := 0
	next_if := 0
	next_raw := 0
	assign_hydrate_ids(root, &next_hydrate, &next_if, &next_raw, !opts.ssr_only)

	texts := make([dynamic]Text_Binding)
	events := make([dynamic]Event_Binding)
	attrs := make([dynamic]Attr_Binding)
	ifs := make([dynamic]If_Binding)
	eachs := make([dynamic]Each_Binding)
	raws := make([dynamic]Raw_Binding)
	slot_names := make([dynamic]string)
	defer delete(slot_names)
	append(&slot_names, "") // slot id 0 is the default slot
	collect_bindings(root, &texts, &events, &attrs, &ifs, &eachs, &raws)

	count := 5
	if len(actions) > 0 do count += 1
	if has_form_action do count += 1
	out := make([]Generated_File, count)
	out[0] = Generated_File{
		name    = strings.concatenate([]string{opts.file_stem, "_script.gen.odin"}),
		content = gen_script_file(comp, actions, opts),
	}
	out[1] = Generated_File{
		name    = strings.concatenate([]string{opts.file_stem, "_ssr.gen.odin"}),
		content = gen_ssr_file(comp, root, texts[:], attrs[:], ifs[:], scope_attr, opts),
	}
	out[2] = Generated_File{
		name    = strings.concatenate([]string{opts.file_stem, "_hydrate.gen.odin"}),
		content = gen_hydrate_file(comp, texts[:], events[:], attrs[:], ifs[:], eachs[:], raws[:], slot_names[:], root, scope_attr, opts),
	}
	out[3] = Generated_File{
		name    = strings.concatenate([]string{opts.file_stem, "_style.gen.odin"}),
		content = gen_style_file(comp, scope_attr, opts),
	}
	events_sb := strings.builder_make()
	strings.write_string(&events_sb, "#+build !js\npackage ")
	strings.write_string(&events_sb, opts.package_name)
	strings.write_string(&events_sb, "\n\nemit :: proc(ctx: ^State, name: string, detail: string = \"\") {\n\t_ = ctx\n\t_ = name\n\t_ = detail\n}\n\nevent_detail :: proc() -> string { return \"\" }\n")
	out[4] = Generated_File{
		name    = strings.concatenate([]string{opts.file_stem, "_events.gen.odin"}),
		content = strings.to_string(events_sb),
	}
	file_idx := 5
	if len(actions) > 0 {
		if len(opts.driver_js_import) == 0 {
			for f in out[:3] do delete(f.name)
			for f in out[:3] do delete(f.content)
			delete(out)
			delete(actions)
			return nil, "driver_js_import is required when using @(server_action)"
		}
		out[file_idx] = Generated_File{
			name    = strings.concatenate([]string{opts.file_stem, "_actions.gen.odin"}),
			content = gen_actions_file(actions, opts),
		}
		file_idx += 1
	}
	if has_form_action {
		out[file_idx] = Generated_File{
			name    = strings.concatenate([]string{opts.file_stem, "_form.gen.odin"}),
			content = gen_form_file(form_action, opts),
		}
	}
	for a in actions {
		if len(a.params) > 0 do delete(a.params)
	}
	delete(actions)

	delete(texts)
	delete(events)
	delete(attrs)
	delete(ifs)
	delete(eachs)
	return out, ""
}
