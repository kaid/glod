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

import "core:fmt"
import "core:strings"

write_imports :: proc(sb: ^strings.Builder, need_strings, need_fmt, need_hg, need_dom: bool, opts: Compile_Options) {
	if need_strings do strings.write_string(sb, "import \"core:strings\"\n")
	if need_fmt do strings.write_string(sb, "import \"core:fmt\"\n")
	if need_hg {
		strings.write_string(sb, "import hg ")
		write_odin_string(sb, opts.core_import)
		strings.write_byte(sb, '\n')
	}
	if need_dom {
		strings.write_string(sb, "import dom ")
		write_odin_string(sb, opts.dom_import)
		strings.write_byte(sb, '\n')
	}
}

emit_ssr_child :: proc(sb: ^strings.Builder, node: ^T_Node, id: int) {
	alias := node.child_alias
	pname := fmt.tprintf("_child_props_%d", id)
	w := fmt.tprintf("_child_writer_%d", id)
	ctxv := fmt.tprintf("_child_ctx_%d", id)
	html := fmt.tprintf("_child_html_%d", id)
	enc := fmt.tprintf("_child_enc_%d", id)
	inline_ssr := node.child_inline_ssr
	strings.write_string(sb, "\t{\n\t\t")
	strings.write_string(sb, pname)
	strings.write_string(sb, " := ")
	strings.write_string(sb, alias)
	strings.write_string(sb, ".Props{")
	_first_attr := true
	for a in node.attrs {
		if a.event do continue
		if !_first_attr do strings.write_string(sb, ", ")
		_first_attr = false
		strings.write_string(sb, attr_prop_name(a.name))
		strings.write_string(sb, " = ")
		if a.is_dynamic {
			strings.write_string(sb, a.value)
		} else {
			write_odin_string(sb, a.value)
		}
	}
	strings.write_string(sb, "}\n\t\t")
	if inline_ssr {
		strings.write_string(sb, ctxv)
		strings.write_string(sb, " := new(")
		strings.write_string(sb, alias)
		strings.write_string(sb, ".State, hg.allocator(hg.get_env().current_scope))\n\t\t")
		strings.write_string(sb, alias)
		strings.write_string(sb, ".setup(")
		strings.write_string(sb, ctxv)
		strings.write_string(sb, ", ")
		strings.write_string(sb, pname)
		strings.write_string(sb, ")\n\t\t")
		slots_var := fmt.tprintf("_child_slots_%d", id)
		has_children := len(node.children) > 0
		if has_children {
			for grp, gi in node.slot_groups {
				buf := fmt.tprintf("_child_slot_%d_%d", id, gi)
				strings.write_string(sb, buf)
				strings.write_string(sb, " := strings.builder_make()\n\t\t")
				strings.write_string(sb, "_huginn_slot_")
				strings.write_string(sb, fmt.tprintf("%d", grp.helper_id))
				strings.write_string(sb, "_ssr(&")
				strings.write_string(sb, buf)
				strings.write_string(sb, ", ctx")
				for item in grp.items {
					strings.write_string(sb, ", ")
					strings.write_string(sb, item)
				}
				strings.write_string(sb, ")\n\t\t")
			}
			strings.write_string(sb, slots_var)
			strings.write_string(sb, " := [")
			strings.write_string(sb, fmt.tprintf("%d", len(node.slot_groups)))
			strings.write_string(sb, "]hg.Slot_Content{")
			for grp, gi in node.slot_groups {
				if gi > 0 do strings.write_string(sb, ", ")
				strings.write_string(sb, "{name = ")
				write_odin_string(sb, grp.name)
				strings.write_string(sb, ", html = strings.to_string(")
				strings.write_string(sb, fmt.tprintf("_child_slot_%d_%d", id, gi))
				strings.write_string(sb, ")}")
			}
			strings.write_string(sb, "}\n\t\t")
		}
		strings.write_string(sb, alias)
		strings.write_string(sb, ".ssr_")
		strings.write_string(sb, node.tag)
		strings.write_string(sb, "(sb, ")
		strings.write_string(sb, ctxv)
		if node.child_has_slot {
			if has_children {
				strings.write_string(sb, ", ")
				strings.write_string(sb, slots_var)
				strings.write_string(sb, "[:]")
			} else {
				strings.write_string(sb, ", nil")
			}
		}
		strings.write_string(sb, ")\n")
		if len(node.children) > 0 {
			for grp, gi in node.slot_groups {
				_ = grp
				strings.write_string(sb, "\t\tstrings.builder_destroy(&")
				strings.write_string(sb, fmt.tprintf("_child_slot_%d_%d", id, gi))
				strings.write_string(sb, ")\n")
			}
		}
		strings.write_string(sb, "\t}\n")
		return
	}
	strings.write_string(sb, w)
	strings.write_string(sb, " := hg.writer_init()\n\t\t_ = hg.encode_typed(&")
	strings.write_string(sb, w)
	strings.write_string(sb, ", &")
	strings.write_string(sb, pname)
	strings.write_string(sb, ")\n\t\t")
	strings.write_string(sb, ctxv)
	strings.write_string(sb, " := new(")
	strings.write_string(sb, alias)
	strings.write_string(sb, ".State, hg.allocator(hg.get_env().current_scope))\n\t\t")
	strings.write_string(sb, alias)
	strings.write_string(sb, ".setup(")
	strings.write_string(sb, ctxv)
	strings.write_string(sb, ", ")
	strings.write_string(sb, pname)
	strings.write_string(sb, ")\n\t\t")
	strings.write_string(sb, html)
	strings.write_string(sb, " := strings.builder_make()\n\t\t")
	slots_var := fmt.tprintf("_child_slots_%d", id)
	has_children := len(node.children) > 0
	if has_children {
		for grp, gi in node.slot_groups {
			buf := fmt.tprintf("_child_slot_%d_%d", id, gi)
			strings.write_string(sb, buf)
			strings.write_string(sb, " := strings.builder_make()\n\t\t")
			strings.write_string(sb, "_huginn_slot_")
			strings.write_string(sb, fmt.tprintf("%d", grp.helper_id))
			strings.write_string(sb, "_ssr(&")
			strings.write_string(sb, buf)
			strings.write_string(sb, ", ctx")
			for item in grp.items {
				strings.write_string(sb, ", ")
				strings.write_string(sb, item)
			}
			strings.write_string(sb, ")\n\t\t")
		}
		strings.write_string(sb, slots_var)
		strings.write_string(sb, " := [")
		strings.write_string(sb, fmt.tprintf("%d", len(node.slot_groups)))
		strings.write_string(sb, "]hg.Slot_Content{")
		for grp, gi in node.slot_groups {
			if gi > 0 do strings.write_string(sb, ", ")
			strings.write_string(sb, "{name = ")
			write_odin_string(sb, grp.name)
			strings.write_string(sb, ", html = strings.to_string(")
			strings.write_string(sb, fmt.tprintf("_child_slot_%d_%d", id, gi))
			strings.write_string(sb, ")}")
		}
		strings.write_string(sb, "}\n\t\t")
	}
	strings.write_string(sb, alias)
	strings.write_string(sb, ".ssr_")
	strings.write_string(sb, node.tag)
	strings.write_string(sb, "(&")
	strings.write_string(sb, html)
	strings.write_string(sb, ", ")
	strings.write_string(sb, ctxv)
	if node.child_has_slot {
		if has_children {
			strings.write_string(sb, ", ")
			strings.write_string(sb, slots_var)
			strings.write_string(sb, "[:]")
		} else {
			strings.write_string(sb, ", nil")
		}
	}
	strings.write_string(sb, ")\n\t\t")
	strings.write_string(sb, enc)
	strings.write_string(sb, ", _child_err := base64.encode(hg.writer_bytes(&")
	strings.write_string(sb, w)
	strings.write_string(sb, "), allocator = context.allocator)\n\t\t_ = _child_err\n")
	open := strings.concatenate([]string{"<huginn-island name=\"", node.tag, "\""}, context.temp_allocator)
	if node.hydrate_id > 0 {
		open = strings.concatenate([]string{open, fmt.tprintf(" data-hg-id=\"%d\"", node.hydrate_id)}, context.temp_allocator)
	}
	strings.write_string(sb, "\t\tstrings.write_string(sb, ")
	write_odin_string(sb, open)
	strings.write_string(sb, ")\n\t\tif len(")
	strings.write_string(sb, enc)
	strings.write_string(sb, ") > 0 {\n\t\t\tstrings.write_string(sb, \" data-props=\\\"\")\n\t\t\tstrings.write_string(sb, ")
	strings.write_string(sb, enc)
	strings.write_string(sb, ")\n\t\t\tstrings.write_string(sb, \"\\\"\")\n\t\t}\n")
	strings.write_string(sb, "\t\tstrings.write_string(sb, \">\")\n\t\tstrings.write_string(sb, strings.to_string(")
	strings.write_string(sb, html)
	strings.write_string(sb, "))\n\t\tstrings.write_string(sb, \"</huginn-island>\")\n")
	strings.write_string(sb, "\t\tif len(")
	strings.write_string(sb, enc)
	strings.write_string(sb, ") > 0 do delete(")
	strings.write_string(sb, enc)
	strings.write_string(sb, ")\n\t\tstrings.builder_destroy(&")
	strings.write_string(sb, html)
	strings.write_string(sb, ")\n")
	if len(node.children) > 0 {
		for grp, gi in node.slot_groups {
			_ = grp
			strings.write_string(sb, "\t\tstrings.builder_destroy(&")
			strings.write_string(sb, fmt.tprintf("_child_slot_%d_%d", id, gi))
			strings.write_string(sb, ")\n")
		}
		strings.write_string(sb, "")
	}
	strings.write_string(sb, "\t\thg.writer_destroy(&")
	strings.write_string(sb, w)
	strings.write_string(sb, ")\n\t}\n")
}

emit_ssr_node :: proc(sb: ^strings.Builder, node: ^T_Node, scope_attr: string, child_counter: ^int, wrap_slot: bool, ssr_only: bool = false) {
	if node.is_child {
		id := child_counter^
		child_counter^ += 1
		emit_ssr_child(sb, node, id)
		return
	}
	switch node.kind {
	case .Text:
		strings.write_string(sb, "\tstrings.write_string(sb, ")
		// encode escaped HTML into a temp builder then Odin literal
		esc := strings.builder_make()
		write_html_escaped_static(&esc, node.text)
		write_odin_string(sb, strings.to_string(esc))
		strings.builder_destroy(&esc)
		strings.write_string(sb, ")\n")

	case .Expr:
		if node.hydrate_id > 0 {
			strings.write_string(sb, "\tstrings.write_string(sb, ")
			write_odin_string(sb, fmt.tprintf("<!--hg-t:%d-->", node.hydrate_id))
			strings.write_string(sb, ")\n")
		}
		strings.write_string(sb, "\t_write_val(sb, ")
		strings.write_string(sb, node.text)
		strings.write_string(sb, ")\n")

	case .Slot:
		if wrap_slot {
			if len(node.children) == 0 {
				strings.write_string(sb, "\tstrings.write_string(sb, hg.slot_get(slots, ")
				write_odin_string(sb, node.slot_name)
				strings.write_string(sb, "))\n")
			} else {
				strings.write_string(sb, "\tif len(hg.slot_get(slots, ")
				write_odin_string(sb, node.slot_name)
				strings.write_string(sb, ")) > 0 {\n")
				strings.write_string(sb, "\t\tstrings.write_string(sb, hg.slot_get(slots, ")
				write_odin_string(sb, node.slot_name)
				strings.write_string(sb, "))\n\t} else {\n")
				for c in node.children {
					emit_ssr_node(sb, c, scope_attr, child_counter, false, ssr_only)
				}
				strings.write_string(sb, "\t}\n")
			}
		} else {
			strings.write_string(sb, "\tstrings.write_string(sb, slot_html)\n")
		}

	case .Each:
		if node.hydrate_id > 0 {
			strings.write_string(sb, "\tstrings.write_string(sb, ")
			write_odin_string(sb, fmt.tprintf("<!--hg-each:%d-->", node.hydrate_id))
			strings.write_string(sb, ")\n")
		}
		strings.write_string(sb, "\tfor ")
		strings.write_string(sb, node.item_name)
		strings.write_string(sb, " in ")
		strings.write_string(sb, node.cond)
		strings.write_string(sb, " {\n")
		for c in node.children do emit_ssr_node(sb, c, scope_attr, child_counter, wrap_slot, ssr_only)
		strings.write_string(sb, "\t}\n")
		if node.hydrate_id > 0 {
			strings.write_string(sb, "\tstrings.write_string(sb, ")
			write_odin_string(sb, fmt.tprintf("<!--hg-eeach:%d-->", node.hydrate_id))
			strings.write_string(sb, ")\n")
		}

	case .If:
		if ssr_only || !node.dynamic_if {
			// Static conditional: only the active branch is emitted; no wrapper.
			strings.write_string(sb, "\tif ")
			strings.write_string(sb, node.cond)
			strings.write_string(sb, " {\n")
			for c in node.children do emit_ssr_node(sb, c, scope_attr, child_counter, wrap_slot, ssr_only)
			strings.write_string(sb, "\t}")
			if len(node.else_children) > 0 {
				strings.write_string(sb, " else {\n")
				for c in node.else_children do emit_ssr_node(sb, c, scope_attr, child_counter, wrap_slot, ssr_only)
				strings.write_string(sb, "\t}")
			}
			strings.write_string(sb, "\n")
		} else {
			// Dynamic conditional: comment anchors bracket the active branch;
			// the client lazily renders branches into cached fragments.
			strings.write_string(sb, "\tstrings.write_string(sb, ")
			write_odin_string(sb, fmt.tprintf("<!--hg-if:%d-->", node.if_id))
			strings.write_string(sb, ")\n")
			strings.write_string(sb, "\tif ")
			strings.write_string(sb, node.cond)
			strings.write_string(sb, " {\n")
			for c in node.children do emit_ssr_node(sb, c, scope_attr, child_counter, wrap_slot, ssr_only)
			strings.write_string(sb, "\t}")
			if len(node.else_children) > 0 {
				strings.write_string(sb, " else {\n")
				for c in node.else_children do emit_ssr_node(sb, c, scope_attr, child_counter, wrap_slot, ssr_only)
				strings.write_string(sb, "\t}")
			}
			strings.write_string(sb, "\n")
			strings.write_string(sb, "\tstrings.write_string(sb, ")
			write_odin_string(sb, fmt.tprintf("<!--hg-eif:%d-->", node.if_id))
			strings.write_string(sb, ")\n")
		}

	case .Element:
		if node.tag == "huginn-raw" {
			raw_expr := ""
			for a in node.attrs {
				if a.name == "innerHTML" do raw_expr = a.value
			}
			if node.hydrate_id > 0 {
				strings.write_string(sb, "\tstrings.write_string(sb, ")
				write_odin_string(sb, fmt.tprintf("<!--hg-raw:%d-->", node.raw_id))
				strings.write_string(sb, ")\n")
			}
			strings.write_string(sb, "\tstrings.write_string(sb, hg.text(")
			strings.write_string(sb, raw_expr)
			strings.write_string(sb, "))\n")
			if node.hydrate_id > 0 {
				strings.write_string(sb, "\tstrings.write_string(sb, ")
				write_odin_string(sb, fmt.tprintf("<!--hg-eraw:%d-->", node.raw_id))
				strings.write_string(sb, ")\n")
			}
			return
		}
		chunk := strings.builder_make()
		strings.write_byte(&chunk, '<')
		strings.write_string(&chunk, node.tag)
		if len(scope_attr) > 0 {
			strings.write_byte(&chunk, ' ')
			strings.write_string(&chunk, scope_attr)
		}
		if node.hydrate_id > 0 {
			strings.write_string(&chunk, fmt.tprintf(" data-hg-id=\"%d\"", node.hydrate_id))
		}

		flush_chunk :: proc(sb: ^strings.Builder, chunk: ^strings.Builder) {
			text := strings.to_string(chunk^)
			if len(text) > 0 {
				strings.write_string(sb, "\tstrings.write_string(sb, ")
				write_odin_string(sb, text)
				strings.write_string(sb, ")\n")
				strings.builder_reset(chunk)
			}
		}

		for a in node.attrs {
			if a.event do continue
			if a.is_dynamic {
				flush_chunk(sb, &chunk)
				if is_bool_attr(a.name) {
					strings.write_string(sb, "\t_write_bool_attr(sb, ")
					write_odin_string(sb, a.name)
					strings.write_string(sb, ", ")
					strings.write_string(sb, a.value)
					strings.write_string(sb, ")\n")
				} else if strings.has_prefix(a.name, "data-") {
					strings.write_string(sb, "\t_write_data_attr(sb, ")
					write_odin_string(sb, a.name)
					strings.write_string(sb, ", ")
					strings.write_string(sb, a.value)
					strings.write_string(sb, ")\n")
				} else {
					part := strings.concatenate([]string{" ", a.name, "=\""}, context.temp_allocator)
					strings.write_string(sb, "\tstrings.write_string(sb, ")
					write_odin_string(sb, part)
					strings.write_string(sb, ")\n")
					strings.write_string(sb, "\t_write_attr_val(sb, ")
					strings.write_string(sb, a.value)
					strings.write_string(sb, ")\n")
					strings.write_string(sb, "\tstrings.write_string(sb, \"\\\"\")\n")
				}
			} else {
				strings.write_byte(&chunk, ' ')
				strings.write_string(&chunk, a.name)
				strings.write_string(&chunk, "=\"")
				write_html_escaped_static(&chunk, a.value)
				strings.write_byte(&chunk, '"')
			}
		}
		strings.write_byte(&chunk, '>')
		flush_chunk(sb, &chunk)
		strings.builder_destroy(&chunk)

		if node.tag == "textarea" {
			for a in node.attrs {
				if a.name != "value" || a.event do continue
				if a.is_dynamic {
					strings.write_string(sb, "\t_esc_write(sb, hg.text(")
					strings.write_string(sb, a.value)
					strings.write_string(sb, "))\n")
				} else {
					strings.write_string(sb, "\t_esc_write(sb, ")
					write_odin_string(sb, a.value)
					strings.write_string(sb, ")\n")
				}
				break
			}
		}

		for c in node.children {
			emit_ssr_node(sb, c, scope_attr, child_counter, wrap_slot, ssr_only)
		}

		if !is_void_tag(node.tag) {
			close := strings.concatenate([]string{"</", node.tag, ">"}, context.temp_allocator)
			strings.write_string(sb, "\tstrings.write_string(sb, ")
			write_odin_string(sb, close)
			strings.write_string(sb, ")\n")
		}
	}
}

gen_script_file :: proc(comp: Component, actions: []Action_Decl, opts: Compile_Options) -> string {
	sb := strings.builder_make()
	strings.write_string(&sb, "package ")
	strings.write_string(&sb, opts.package_name)
	strings.write_string(&sb, "\n\n")
	write_imports(&sb,
		need_strings = contains(comp.script, "strings."),
		need_fmt     = contains(comp.script, "fmt."),
		need_hg      = contains(comp.script, "hg.") || len(actions) > 0,
		need_dom     = contains(comp.script, "dom."),
		opts         = opts,
	)
	if len(actions) > 0 {
		strings.write_string(&sb, "import \"core:mem\"\n")
		strings.write_string(&sb, "import driver_js ")
		write_odin_string(&sb, opts.driver_js_import)
		strings.write_byte(&sb, '\n')
	}
	strings.write_byte(&sb, '\n')
	strings.write_string(&sb, comp.script)
	strings.write_byte(&sb, '\n')

	for a in actions {
		p := to_pascal(a.name)
		strings.write_string(&sb, "\n@(private=\"file\")\n")
		strings.write_string(&sb, "_Huginn_Rpc_")
		strings.write_string(&sb, p)
		strings.write_string(&sb, " :: struct {\n\tuser: rawptr,\n\tcb: proc(user: rawptr, result: ")
		strings.write_string(&sb, a.ret_type)
		strings.write_string(&sb, ", err: string),\n\tallocator: mem.Allocator,\n}\n")
		strings.write_string(&sb, "@(private=\"file\")\n_huginn_rpc_done_")
		strings.write_string(&sb, p)
		strings.write_string(&sb, " :: proc(user: rawptr, body: []u8, err: string) {\n\tc := cast(^_Huginn_Rpc_")
		strings.write_string(&sb, p)
		strings.write_string(&sb, ")user\n\tdefer free(c, c.allocator)\n\tgot: ")
		strings.write_string(&sb, a.ret_type)
		strings.write_string(&sb, "\n\tif len(err) > 0 {\n\t\tc.cb(c.user, got, err)\n\t\treturn\n\t}\n")
		strings.write_string(&sb, "\tr := hg.reader_init(body)\n\tif !hg.decode_typed(&r, &got, c.allocator) {\n\t\tc.cb(c.user, got, \"bad response\")\n\t\treturn\n\t}\n\tc.cb(c.user, got, \"\")\n}\n")
		strings.write_string(&sb, a.name)
		strings.write_string(&sb, "_rpc :: proc(")
		for pm, pi in a.params {
			if pi > 0 do strings.write_string(&sb, ", ")
			strings.write_string(&sb, pm.name)
			strings.write_string(&sb, ": ")
			strings.write_string(&sb, pm.typ)
		}
		if len(a.params) > 0 do strings.write_string(&sb, ", ")
		strings.write_string(&sb, "user: rawptr, cb: proc(user: rawptr, result: ")
		strings.write_string(&sb, a.ret_type)
		strings.write_string(&sb, ", err: string)) -> u32 {\n\talloc := context.allocator\n\tc := new(_Huginn_Rpc_")
		strings.write_string(&sb, p)
		strings.write_string(&sb, ", alloc)\n\tc^ = {user = user, cb = cb, allocator = alloc}\n")
		if len(a.params) > 0 {
			strings.write_string(&sb, "\tw := hg.writer_init(alloc)\n\tdefer hg.writer_destroy(&w)\n")
			for pm, pi in a.params {
				strings.write_string(&sb, "\targ_")
				strings.write_string(&sb, fmt.tprintf("%d", pi))
				strings.write_string(&sb, " := ")
				strings.write_string(&sb, pm.name)
				strings.write_string(&sb, "\n\t_ = hg.encode_typed(&w, &arg_")
				strings.write_string(&sb, fmt.tprintf("%d", pi))
				strings.write_string(&sb, ")\n")
			}
			strings.write_string(&sb, "\treturn driver_js.rpc_call(")
		} else {
			strings.write_string(&sb, "\treturn driver_js.rpc_call(")
		}
		write_odin_string(&sb, a.name)
		if len(a.params) > 0 {
			strings.write_string(&sb, ", hg.writer_bytes(&w), rawptr(c), _huginn_rpc_done_")
		} else {
			strings.write_string(&sb, ", nil, rawptr(c), _huginn_rpc_done_")
		}
		strings.write_string(&sb, p)
		strings.write_string(&sb, ")\n}\n")
		delete(p)
	}
	return strings.to_string(sb)
}

gen_actions_file :: proc(actions: []Action_Decl, opts: Compile_Options) -> string {
	sb := strings.builder_make()
	strings.write_string(&sb, "#+build !js\n")
	strings.write_string(&sb, "package ")
	strings.write_string(&sb, opts.package_name)
	strings.write_string(&sb, "\n\n")
	strings.write_string(&sb, "import \"core:mem\"\n")
	strings.write_string(&sb, "import hg ")
	write_odin_string(&sb, opts.core_import)
	strings.write_string(&sb, "\n")
	needs_server := false
	for a in actions {
		if a.has_request || strings.contains(a.decl_text, "server.") do needs_server = true
	}
	if needs_server && !strings.contains(opts.user_imports, "import server") {
		strings.write_string(&sb, "import server ")
		write_odin_string(&sb, server_import_from_core(opts.core_import))
		strings.write_string(&sb, "\n")
	}
	if len(opts.user_imports) > 0 {
		strings.write_string(&sb, opts.user_imports)
	}
	strings.write_string(&sb, "\n")
	for a in actions {
		strings.write_string(&sb, a.decl_text)
		strings.write_string(&sb, "\n\n")
	}
	strings.write_string(&sb, "huginn_action_fallback :: proc(user: rawptr, req: ^server.Request, res: ^server.Response, name: string, body: []u8, allocator: mem.Allocator) -> (resp: []u8, ok: bool, found: bool) {\n")
	strings.write_string(&sb, "\t_ = user\n\t_ = req\n\t_ = res\n\tswitch name {\n")
	for a in actions {
		strings.write_string(&sb, "\tcase ")
		write_odin_string(&sb, a.name)
		strings.write_string(&sb, ":\n")
		if len(a.params) > 0 {
			strings.write_string(&sb, "\t\tr := hg.reader_init(body)\n")
			for pm, pi in a.params {
				strings.write_string(&sb, "\t\targ_")
				strings.write_string(&sb, fmt.tprintf("%d", pi))
				strings.write_string(&sb, ": ")
				strings.write_string(&sb, pm.typ)
				strings.write_string(&sb, "\n\t\tif !hg.decode_typed(&r, &arg_")
				strings.write_string(&sb, fmt.tprintf("%d", pi))
				strings.write_string(&sb, ", allocator) do return nil, false, true\n")
			}
		}
		strings.write_string(&sb, "\t\t_result := ")
		strings.write_string(&sb, a.name)
		strings.write_string(&sb, "(")
		if a.has_request do strings.write_string(&sb, "req")
		for pm, pi in a.params {
			if pi > 0 || a.has_request do strings.write_string(&sb, ", ")
			_ = pm
			strings.write_string(&sb, "arg_")
			strings.write_string(&sb, fmt.tprintf("%d", pi))
		}
		strings.write_string(&sb, ")\n\t\tw := hg.writer_init(allocator)\n\t\tdefer hg.writer_destroy(&w)\n")
		strings.write_string(&sb, "\t\tif !hg.encode_typed(&w, &_result) do return nil, false, true\n\t\tout := make([]u8, len(hg.writer_bytes(&w)), allocator)\n\t\tcopy(out, hg.writer_bytes(&w))\n\t\treturn out, true, true\n")
	}
	strings.write_string(&sb, "\t}\n\treturn nil, false, false\n}\n")
	return strings.to_string(sb)
}

server_import_from_core :: proc(core_import: string) -> string {
	for i in 0..<len(core_import) {
		if core_import[i] == ':' && i > 0 && i + 1 < len(core_import) {
			return strings.concatenate([]string{core_import[:i + 1], "server"}, context.temp_allocator)
		}
	}
	last_slash := -1
	for i := len(core_import) - 1; i >= 0; i -= 1 {
		if core_import[i] == '/' {
			last_slash = i
			break
		}
	}
	if last_slash < 0 do return "server"
	out := strings.concatenate([]string{core_import[:last_slash], "/server"}, context.temp_allocator)
	return out
}

gen_form_file :: proc(form: Form_Action_Decl, opts: Compile_Options) -> string {
	sb := strings.builder_make()
	strings.write_string(&sb, "#+build !js\n")
	strings.write_string(&sb, "package ")
	strings.write_string(&sb, opts.package_name)
	strings.write_string(&sb, "\n\n")
	if strings.contains(form.decl_text, "hg.") {
		strings.write_string(&sb, "import hg ")
		write_odin_string(&sb, opts.core_import)
		strings.write_string(&sb, "\n")
	}
	strings.write_string(&sb, "import server ")
	write_odin_string(&sb, server_import_from_core(opts.core_import))
	strings.write_string(&sb, "\n")
	if len(opts.user_imports) > 0 {
		strings.write_string(&sb, opts.user_imports)
	}
	strings.write_string(&sb, "\n")
	strings.write_string(&sb, form.decl_text)
	strings.write_string(&sb, "\n\n")
	if form.is_result {
		strings.write_string(&sb, "huginn_form_action :: proc(req: ^server.Request, res: ^server.Response) -> bool {\n\t_result := ")
		strings.write_string(&sb, form.name)
		strings.write_string(&sb, "(req, res)\n\treturn server.apply_form_result(req, res, _result)\n}\n")
	} else {
		strings.write_string(&sb, "huginn_form_action :: proc(req: ^server.Request, res: ^server.Response) -> bool {\n\treturn ")
		strings.write_string(&sb, form.name)
		strings.write_string(&sb, "(req, res)\n}\n")
	}
	return strings.to_string(sb)
}

contains_tree_child :: proc(node: ^T_Node, tag: string) -> bool {
	if node.is_child && node.tag == tag do return true
	for c in node.children do if contains_tree_child(c, tag) do return true
	for c in node.else_children do if contains_tree_child(c, tag) do return true
	return false
}

gen_ssr_file :: proc(comp: Component, root: ^T_Node, texts: []Text_Binding, attrs: []Attr_Binding, ifs: []If_Binding, scope_attr: string, opts: Compile_Options) -> string {
	sb := strings.builder_make()
	strings.write_string(&sb, "#+build !js\n")
	strings.write_string(&sb, "package ")
	strings.write_string(&sb, opts.package_name)
	strings.write_string(&sb, "\n\n")

	exprs := strings.builder_make()
	for t in texts {
		strings.write_string(&exprs, t.expr)
		strings.write_byte(&exprs, '\n')
	}
	for a in attrs {
		strings.write_string(&exprs, a.expr)
		strings.write_byte(&exprs, '\n')
	}
	for f in ifs {
		strings.write_string(&exprs, f.cond)
		strings.write_byte(&exprs, '\n')
	}
	need_fmt := tree_needs_fmt(root)
	need_hg := true
	has_bool_attr := tree_has_bool_attr(root)
	has_child := tree_has_child(root)
	has_slot := tree_has_slot(root)
	need_hg = need_hg || has_child || (has_slot && !opts.is_layout)
	write_imports(&sb, need_strings = true, need_fmt = need_fmt, need_hg = need_hg, need_dom = false, opts = opts)
	if has_child {
		if tree_has_encoded_child(root) {
			strings.write_string(&sb, "import base64 \"core:encoding/base64\"\n")
		}
		seen := make([dynamic]string, context.temp_allocator)
		for ch in opts.children {
			if contains_tree_child(root, ch.tag) {
				unique := true
				for s2 in seen do if s2 == ch.alias do unique = false
				if unique {
					append(&seen, ch.alias)
					strings.write_string(&sb, "import ")
					strings.write_string(&sb, ch.alias)
					strings.write_string(&sb, " ")
					write_odin_string(&sb, ch.import_path)
					strings.write_string(&sb, "\n")
				}
			}
		}
	}
	strings.builder_destroy(&exprs)
	strings.write_byte(&sb, '\n')

	if need_fmt {
		strings.write_string(&sb, `@(private="file")
_esc_write :: proc(sb: ^strings.Builder, s: string) {
	for i in 0..<len(s) {
		c := s[i]
		switch c {
		case '&': strings.write_string(sb, "&amp;")
		case '<': strings.write_string(sb, "&lt;")
		case '>': strings.write_string(sb, "&gt;")
		case '"': strings.write_string(sb, "&quot;")
		case:     strings.write_byte(sb, c)
		}
	}
}

_esc_attr_write :: proc(sb: ^strings.Builder, s: string) {
	for i in 0..<len(s) {
		c := s[i]
		switch c {
		case '&': strings.write_string(sb, "&amp;")
		case '<': strings.write_string(sb, "&lt;")
		case '>': strings.write_string(sb, "&gt;")
		case '"': strings.write_string(sb, "&quot;")
		case:     strings.write_byte(sb, c)
		}
	}
}

_write_val :: proc(sb: ^strings.Builder, v: any) {
	s := fmt.tprintf("%v", v)
	if len(s) == 0 {
		// Keep an empty text node in SSR output so hydration paths stay stable.
		strings.write_string(sb, "​")
		return
	}
	_esc_write(sb, s)
}

_write_attr_val :: proc(sb: ^strings.Builder, v: any) {
	_esc_attr_write(sb, fmt.tprintf("%v", v))
}

_write_data_attr :: proc(sb: ^strings.Builder, name: string, v: any) {
	_val := fmt.tprintf("%v", v)
	if _val == "__HUGINN_OMIT__" do return
	strings.write_byte(sb, ' ')
	strings.write_string(sb, name)
	strings.write_string(sb, "=\"")
	_esc_attr_write(sb, _val)
	strings.write_byte(sb, '"')
}

`)
	}

	if has_bool_attr {
		strings.write_string(&sb, `@(private="file")
_write_bool_attr :: proc(sb: ^strings.Builder, name: string, on: bool) {
	if on {
		strings.write_byte(sb, ' ')
		strings.write_string(sb, name)
	}
}

`)
	}

	slot_groups := make([dynamic]^Slot_Group)
	next_helper := 0
	collect_slot_groups(root, &slot_groups, &next_helper)
	defer delete(slot_groups)
	for grp in slot_groups {
		strings.write_string(&sb, "@(private=\"file\")\n_huginn_slot_")
		strings.write_string(&sb, fmt.tprintf("%d", grp.helper_id))
		strings.write_string(&sb, "_ssr :: proc(sb: ^strings.Builder, ctx: ^State")
		for item, ii in grp.items {
			strings.write_string(&sb, ", ")
			strings.write_string(&sb, item)
			strings.write_string(&sb, fmt.tprintf(": $Slot_Item_%d", ii))
		}
		strings.write_string(&sb, ") {\n\t_ = ctx\n")
		for item in grp.items {
			strings.write_string(&sb, "\t_ = ")
			strings.write_string(&sb, item)
			strings.write_string(&sb, "\n")
		}
		slot_cc := 0
		for c in grp.nodes {
			emit_ssr_node(&sb, c, scope_attr, &slot_cc, false, opts.ssr_only)
		}
		strings.write_string(&sb, "}\n\n")
	}

	strings.write_string(&sb, "ssr_")
	strings.write_string(&sb, opts.component_name)
	if has_slot {
		if opts.is_layout {
			strings.write_string(&sb, " :: proc(sb: ^strings.Builder, ctx: ^State, slot_html: string) {\n")
		} else {
			strings.write_string(&sb, " :: proc(sb: ^strings.Builder, ctx: ^State, slots: []hg.Slot_Content) {\n")
		}
	} else {
		strings.write_string(&sb, " :: proc(sb: ^strings.Builder, ctx: ^State) {\n")
	}
	strings.write_string(&sb, "\t_ = ctx\n")
	cc := 0
	emit_ssr_node(&sb, root, scope_attr, &cc, !opts.is_layout, opts.ssr_only)
	strings.write_string(&sb, "}\n")
	return strings.to_string(sb)
}
