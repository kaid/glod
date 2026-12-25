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

emit_build_node :: proc(
	sb: ^strings.Builder,
	node: ^T_Node,
	parent_var: string,
	result_var: string,
	items: []Item_Binding,
	counter: ^int,
	scope_attr: string,
	script: string,
	next_each_id: ^int,
	defs: ^strings.Builder,
	slots_var: string = "",
) {
	if node.kind == .Slot && len(slots_var) == 0 do return
	if node.is_child {
		if !node.child_has_render do return
		cid := counter^
		counter^ += 1
		child_var := fmt.tprintf("_child_%d", cid)
		slots_arr := ""
		if len(node.children) > 0 {
			slot_names_local := make([dynamic]string, context.temp_allocator)
			for c in node.children {
				found := false
				for nm in slot_names_local do if nm == c.slot_name do found = true
				if !found do append(&slot_names_local, c.slot_name)
			}
			slot_vars := make([dynamic]string, 0, len(slot_names_local), context.temp_allocator)
			for nm in slot_names_local {
				wid := counter^
				counter^ += 1
				wrap_var := fmt.tprintf("_slot_wrap_%d", wid)
				append(&slot_vars, wrap_var)
				strings.write_string(sb, "\t")
				strings.write_string(sb, wrap_var)
				strings.write_string(sb, " := dom.create_fragment()\n")
				for c in node.children {
					if c.slot_name != nm do continue
					ccid := counter^
					counter^ += 1
					cvar := fmt.tprintf("_slot_child_%d", ccid)
					emit_build_node(sb, c, wrap_var, cvar, items, counter, scope_attr, script, next_each_id, defs, slots_var)
				}
			}
			slots_arr = fmt.tprintf("_child_slots_%d", cid)
			strings.write_string(sb, "\t")
			strings.write_string(sb, slots_arr)
			strings.write_string(sb, " := []dom.Slot_Node{")
			for nm, ni in slot_names_local {
				if ni > 0 do strings.write_string(sb, ", ")
				strings.write_string(sb, "{name = ")
				write_odin_string(sb, nm)
				strings.write_string(sb, ", node = ")
				strings.write_string(sb, slot_vars[ni])
				strings.write_string(sb, "}")
			}
			strings.write_string(sb, "}\n")
		}
		strings.write_string(sb, "\t")
		strings.write_string(sb, child_var)
		strings.write_string(sb, " := ")
		strings.write_string(sb, node.child_alias)
		strings.write_string(sb, ".render_")
		strings.write_string(sb, node.tag)
		strings.write_string(sb, "(")
		if len(parent_var) > 0 {
			strings.write_string(sb, parent_var)
		} else {
			strings.write_string(sb, "dom.DOM_Node(0)")
		}
		strings.write_string(sb, ", ")
		strings.write_string(sb, node.child_alias)
		strings.write_string(sb, ".Props{")
		first_prop := true
		for a in node.attrs {
			if a.event do continue
			if !first_prop do strings.write_string(sb, ", ")
			first_prop = false
			strings.write_string(sb, attr_prop_name(a.name))
			strings.write_string(sb, " = ")
			if a.is_dynamic {
				strings.write_string(sb, a.value)
			} else {
				write_odin_string(sb, a.value)
			}
		}
		strings.write_string(sb, "}, ")
		if len(slots_arr) > 0 {
			strings.write_string(sb, slots_arr)
		} else {
			strings.write_string(sb, "nil")
		}
		strings.write_string(sb, ")\n")
		for a in node.attrs {
			if !a.event do continue
			ev_is_ident := is_ident(a.value)
			arity := ev_is_ident ? handler_param_count(script, a.value) : 0
			if ev_is_ident && arity < 2 {
				strings.write_string(sb, "\tdom.on_event(")
				strings.write_string(sb, child_var)
				strings.write_string(sb, ", ")
				write_odin_string(sb, a.name)
				strings.write_string(sb, ", proc(data: rawptr) { ")
				strings.write_string(sb, a.value)
				strings.write_string(sb, "(cast(^State)data) }, rawptr(ctx)")
				append_event_flags(sb, a.prevent, a.stop)
				strings.write_string(sb, ")\n")
			} else {
				id := counter^
				counter^ += 1
				tyname := fmt.tprintf("_EvChildItem_%d", id)
				cbname := fmt.tprintf("_evchilditem_%d_cb", id)
				dname := fmt.tprintf("_evchildd_%d", id)
				strings.write_string(sb, "\t")
				strings.write_string(sb, tyname)
				strings.write_string(sb, " :: struct { ")
				emit_items_struct_fields(sb, items)
				strings.write_string(sb, "node: dom.DOM_Node }\n\t")
				strings.write_string(sb, cbname)
				strings.write_string(sb, " :: proc(data: rawptr) { d := cast(^")
				strings.write_string(sb, tyname)
				strings.write_string(sb, ")data; ")
				if uses_input_value(a.value) {
					strings.write_string(sb, "_buf: [512]u8; _raw := dom.get_value(d.node, _buf[:]); _val := strings.clone(_raw, hg.allocator(hg.get_env().current_scope)); ")
				}
				if uses_input_checked(a.value) {
					strings.write_string(sb, "_checked := dom.is_checked(d.node); ")
				}
				strings.write_string(sb, rewrite_event_expr(a.value, items, "d"))
				strings.write_string(sb, " }\n\t")
				strings.write_string(sb, dname)
				strings.write_string(sb, " := new(")
				strings.write_string(sb, tyname)
				strings.write_string(sb, ", hg.allocator(hg.get_env().current_scope))\n\t")
				strings.write_string(sb, dname)
				strings.write_string(sb, "^ = {")
				emit_items_init_fields(sb, items)
				strings.write_string(sb, "node = ")
				strings.write_string(sb, child_var)
				strings.write_string(sb, "}\n\tdom.on_event(")
				strings.write_string(sb, child_var)
				strings.write_string(sb, ", ")
				write_odin_string(sb, a.name)
				strings.write_string(sb, ", ")
				strings.write_string(sb, cbname)
				strings.write_string(sb, ", rawptr(")
				strings.write_string(sb, dname)
				strings.write_string(sb, ")")
				append_event_flags(sb, a.prevent, a.stop)
				strings.write_string(sb, ")\n")
			}
		}
		return
	}
	switch node.kind {
	case .Slot:
		if len(slots_var) == 0 || len(parent_var) == 0 do return
		id := counter^
		counter^ += 1
		hit := fmt.tprintf("_slot_hit_%d", id)
		slot_iter := fmt.tprintf("_slot_%d", id)
		strings.write_string(sb, "\t")
		strings.write_string(sb, hit)
		strings.write_string(sb, " := false\n\tfor ")
		strings.write_string(sb, slot_iter)
		strings.write_string(sb, " in ")
		strings.write_string(sb, slots_var)
		strings.write_string(sb, " {\n\t\tif ")
		strings.write_string(sb, slot_iter)
		strings.write_string(sb, ".name == ")
		write_odin_string(sb, node.slot_name)
		strings.write_string(sb, " {\n\t\t\tdom.move_children(")
		strings.write_string(sb, parent_var)
		strings.write_string(sb, ", ")
		strings.write_string(sb, slot_iter)
		strings.write_string(sb, ".node)\n\t\t\t")
		strings.write_string(sb, hit)
		strings.write_string(sb, " = true\n\t\t\tbreak\n\t\t}\n\t}\n\tif !")
		strings.write_string(sb, hit)
		strings.write_string(sb, " {\n")
		for c in node.children {
			child_var := fmt.tprintf("_n%d", counter^)
			counter^ += 1
			emit_build_node(sb, c, parent_var, child_var, items, counter, scope_attr, script, next_each_id, defs, slots_var)
		}
		strings.write_string(sb, "\t}\n")
		return
	case .Text:
		strings.write_string(sb, "\t")
		strings.write_string(sb, result_var)
		strings.write_string(sb, " := dom.create_text(")
		write_odin_string(sb, node.text)
		strings.write_string(sb, ")\n")
		if len(parent_var) > 0 {
			strings.write_string(sb, "\tdom.append_child(")
			strings.write_string(sb, parent_var)
			strings.write_string(sb, ", ")
			strings.write_string(sb, result_var)
			strings.write_string(sb, ")\n")
		}

	case .Expr:
		strings.write_string(sb, "\t")
		strings.write_string(sb, result_var)
		strings.write_string(sb, " := dom.create_text(\"\")\n")
		if len(parent_var) > 0 {
			strings.write_string(sb, "\tdom.append_child(")
			strings.write_string(sb, parent_var)
			strings.write_string(sb, ", ")
			strings.write_string(sb, result_var)
			strings.write_string(sb, ")\n")
		}
		id := counter^
		counter^ += 1
		bname := fmt.tprintf("_BItem_%d", id)
		rname := fmt.tprintf("_bitem_%d_run", id)
		strings.write_string(sb, "\t")
		strings.write_string(sb, bname)
		strings.write_string(sb, " :: struct { ")
		emit_items_struct_fields(sb, items)
		strings.write_string(sb, "node: dom.DOM_Node }\n")
		strings.write_string(sb, "\t")
		strings.write_string(sb, rname)
		strings.write_string(sb, " :: proc(b: ")
		strings.write_string(sb, bname)
		strings.write_string(sb, ") { dom.set_text(b.node, hg.text(")
		strings.write_string(sb, rewrite_items_expr(node.text, items, "b"))
		strings.write_string(sb, ")) }\n")
		strings.write_string(sb, "\t_ = hg.create_effect(")
		strings.write_string(sb, bname)
		strings.write_string(sb, "{")
		emit_items_init_fields(sb, items)
		strings.write_string(sb, "node = ")
		strings.write_string(sb, result_var)
		strings.write_string(sb, "}, ")
		strings.write_string(sb, rname)
		strings.write_string(sb, ")\n")

	case .Element:
		if node.tag == "huginn-raw" {
			raw_expr := ""
			for a in node.attrs {
				if a.name == "innerHTML" do raw_expr = a.value
			}
			id := counter^
			counter^ += 1
			ra := fmt.tprintf("_raw_a%d", id)
			rb := fmt.tprintf("_raw_b%d", id)
			st := fmt.tprintf("_raw_st%d", id)
			ty := fmt.tprintf("_RawItem_%d", id)
			run := fmt.tprintf("_raw_run_%d", id)
			strings.write_string(sb, "\t")
			strings.write_string(sb, ra)
			strings.write_string(sb, " := dom.create_comment(")
			write_odin_string(sb, fmt.tprintf("hg-raw:%d", node.raw_id))
			strings.write_string(sb, ")\n\t")
			strings.write_string(sb, rb)
			strings.write_string(sb, " := dom.create_comment(")
			write_odin_string(sb, fmt.tprintf("hg-eraw:%d", node.raw_id))
			strings.write_string(sb, ")\n")
			if len(parent_var) > 0 {
				strings.write_string(sb, "\tdom.append_child(")
				strings.write_string(sb, parent_var)
				strings.write_string(sb, ", ")
				strings.write_string(sb, ra)
				strings.write_string(sb, ")\n\tdom.append_child(")
				strings.write_string(sb, parent_var)
				strings.write_string(sb, ", ")
				strings.write_string(sb, rb)
				strings.write_string(sb, ")\n")
			}
			strings.write_string(sb, "\t")
			strings.write_string(sb, ty)
			strings.write_string(sb, " :: struct { ")
			emit_items_struct_fields(sb, items)
			strings.write_string(sb, "start: dom.DOM_Node, end: dom.DOM_Node }\n\t")
			strings.write_string(sb, run)
			strings.write_string(sb, " :: proc(b: ^")
			strings.write_string(sb, ty)
			strings.write_string(sb, ") { dom.range_set_html(b.start, b.end, hg.text(")
			strings.write_string(sb, rewrite_items_expr(raw_expr, items, "b"))
			strings.write_string(sb, ")) }\n\t")
			strings.write_string(sb, st)
			strings.write_string(sb, " := new(")
			strings.write_string(sb, ty)
			strings.write_string(sb, ", hg.allocator(hg.get_env().current_scope))\n\t")
			strings.write_string(sb, st)
			strings.write_string(sb, "^ = ")
			strings.write_string(sb, ty)
			strings.write_string(sb, "{")
			emit_items_init_fields(sb, items)
			strings.write_string(sb, "start = ")
			strings.write_string(sb, ra)
			strings.write_string(sb, ", end = ")
			strings.write_string(sb, rb)
			strings.write_string(sb, "}\n\t_ = hg.create_effect(")
			strings.write_string(sb, st)
			strings.write_string(sb, ", ")
			strings.write_string(sb, run)
			strings.write_string(sb, ")\n")
			return
		}
		strings.write_string(sb, "\t")
		strings.write_string(sb, result_var)
		strings.write_string(sb, " := dom.create_element(")
		write_odin_string(sb, node.tag)
		strings.write_string(sb, ")\n")
		if len(scope_attr) > 0 {
			strings.write_string(sb, "\tdom.set_attr(")
			strings.write_string(sb, result_var)
			strings.write_string(sb, ", ")
			write_odin_string(sb, scope_attr)
			strings.write_string(sb, ", \"\")\n")
		}
		if len(parent_var) > 0 {
			strings.write_string(sb, "\tdom.append_child(")
			strings.write_string(sb, parent_var)
			strings.write_string(sb, ", ")
			strings.write_string(sb, result_var)
			strings.write_string(sb, ")\n")
		}
		for a in node.attrs {
			if a.event {
				ev_is_ident := is_ident(a.value)
				arity := ev_is_ident ? handler_param_count(script, a.value) : 0
				if !ev_is_ident || arity >= 2 {
					id := counter^
					counter^ += 1
					tyname := fmt.tprintf("_EvItem_%d", id)
					cbname := fmt.tprintf("_evitem_%d_cb", id)
					dname := fmt.tprintf("_evd_%d", id)
					strings.write_string(sb, "\t")
					strings.write_string(sb, tyname)
					strings.write_string(sb, " :: struct { ")
					emit_items_struct_fields(sb, items)
					strings.write_string(sb, "node: dom.DOM_Node }\n")
					strings.write_string(sb, "\t")
					strings.write_string(sb, cbname)
					strings.write_string(sb, " :: proc(data: rawptr) { d := cast(^")
					strings.write_string(sb, tyname)
					strings.write_string(sb, ")data; ")
					if ev_is_ident {
						strings.write_string(sb, a.value)
						strings.write_string(sb, "(d.ctx, d.item_")
						strings.write_string(sb, fmt.tprintf("%d", len(items) - 1))
						strings.write_string(sb, ")")
					} else {
						if uses_input_value(a.value) {
							strings.write_string(sb, "_buf: [512]u8; _raw := dom.get_value(d.node, _buf[:]); _val := strings.clone(_raw, hg.allocator(hg.get_env().current_scope)); ")
						}
						if uses_input_checked(a.value) {
							strings.write_string(sb, "_checked := dom.is_checked(d.node); ")
						}
						strings.write_string(sb, rewrite_event_expr(a.value, items, "d"))
					}
					strings.write_string(sb, " }\n")
					strings.write_string(sb, "\t")
					strings.write_string(sb, dname)
					strings.write_string(sb, " := new(")
					strings.write_string(sb, tyname)
					strings.write_string(sb, ", hg.allocator(hg.get_env().current_scope))\n\t")
					strings.write_string(sb, dname)
					strings.write_string(sb, "^ = {")
					emit_items_init_fields(sb, items)
					strings.write_string(sb, "node = ")
					strings.write_string(sb, result_var)
					strings.write_string(sb, "}\n")
					strings.write_string(sb, "\tdom.on_event(")
					strings.write_string(sb, result_var)
					strings.write_string(sb, ", ")
					write_odin_string(sb, a.name)
					strings.write_string(sb, ", ")
					strings.write_string(sb, cbname)
					strings.write_string(sb, ", rawptr(")
					strings.write_string(sb, dname)
					strings.write_string(sb, ")")
					append_event_flags(sb, a.prevent, a.stop)
					strings.write_string(sb, ")\n")
				} else {
					strings.write_string(sb, "\tdom.on_event(")
					strings.write_string(sb, result_var)
					strings.write_string(sb, ", ")
					write_odin_string(sb, a.name)
					strings.write_string(sb, ", proc(data: rawptr) { ")
					strings.write_string(sb, a.value)
					strings.write_string(sb, "(cast(^State)data) }, rawptr(ctx)")
					append_event_flags(sb, a.prevent, a.stop)
					strings.write_string(sb, ")\n")
				}
			} else if a.is_dynamic {
				id := counter^
				counter^ += 1
				aname := fmt.tprintf("_AItem_%d", id)
				rname := fmt.tprintf("_aitem_%d_run", id)
				strings.write_string(sb, "\t")
				strings.write_string(sb, aname)
				strings.write_string(sb, " :: struct { ")
				emit_items_struct_fields(sb, items)
				strings.write_string(sb, "node: dom.DOM_Node }\n")
				strings.write_string(sb, "\t")
				strings.write_string(sb, rname)
				strings.write_string(sb, " :: proc(b: ")
				strings.write_string(sb, aname)
				strings.write_string(sb, ") { ")
				if is_bool_attr(a.name) {
					strings.write_string(sb, "dom.set_bool_attr(b.node, ")
					write_odin_string(sb, a.name)
					strings.write_string(sb, ", ")
					strings.write_string(sb, rewrite_items_expr(a.value, items, "b"))
					strings.write_string(sb, ") }\n")
				} else if a.name == "value" {
					strings.write_string(sb, "dom.set_value(b.node, hg.text(")
					strings.write_string(sb, rewrite_items_expr(a.value, items, "b"))
					strings.write_string(sb, ")) }\n")
				} else if a.name == "innerHTML" {
					strings.write_string(sb, "dom.set_html(b.node, hg.text(")
					strings.write_string(sb, rewrite_items_expr(a.value, items, "b"))
					strings.write_string(sb, ")) }\n")
				} else {
					strings.write_string(sb, "dom.set_attr(b.node, ")
					write_odin_string(sb, a.name)
					strings.write_string(sb, ", hg.text(")
					strings.write_string(sb, rewrite_items_expr(a.value, items, "b"))
					strings.write_string(sb, ")) }\n")
				}
				strings.write_string(sb, "\t_ = hg.create_effect(")
				strings.write_string(sb, aname)
				strings.write_string(sb, "{")
				emit_items_init_fields(sb, items)
				strings.write_string(sb, "node = ")
				strings.write_string(sb, result_var)
				strings.write_string(sb, "}, ")
				strings.write_string(sb, rname)
				strings.write_string(sb, ")\n")
			} else {
				strings.write_string(sb, "\tdom.set_attr(")
				strings.write_string(sb, result_var)
				strings.write_string(sb, ", ")
				write_odin_string(sb, a.name)
				strings.write_string(sb, ", ")
				write_odin_string(sb, a.value)
				strings.write_string(sb, ")\n")
			}
		}
		for c in node.children {
			child_var := fmt.tprintf("_n%d", counter^)
			counter^ += 1
			emit_build_node(sb, c, result_var, child_var, items, counter, scope_attr, script, next_each_id, defs, slots_var)
		}

	case .If:
		emit_if_runtime(sb, node, items, parent_var, "", true, scope_attr, script, next_each_id, defs, slots_var)

	case .Each:
		if len(node.children) != 1 do return
		id := next_each_id^
		next_each_id^ += 1
		own_items := make([dynamic]Item_Binding, len(items) + 1)
		for it, i in items do own_items[i] = it
		own_items[len(items)] = Item_Binding{name = node.item_name}
		defer delete(own_items)

		ea := fmt.tprintf("_each_a%d", id)
		eb := fmt.tprintf("_each_b%d", id)
		es := fmt.tprintf("_each_s%d", id)

		strings.write_string(sb, "\t")
		strings.write_string(sb, ea)
		strings.write_string(sb, " := dom.create_comment(")
		write_odin_string(sb, fmt.tprintf("hg-each:%d", id))
		strings.write_string(sb, ")\n\t")
		strings.write_string(sb, eb)
		strings.write_string(sb, " := dom.create_comment(")
		write_odin_string(sb, fmt.tprintf("hg-eeach:%d", id))
		strings.write_string(sb, ")\n")
		if len(parent_var) > 0 {
			strings.write_string(sb, "\tdom.append_child(")
			strings.write_string(sb, parent_var)
			strings.write_string(sb, ", ")
			strings.write_string(sb, ea)
			strings.write_string(sb, ")\n\tdom.append_child(")
			strings.write_string(sb, parent_var)
			strings.write_string(sb, ", ")
			strings.write_string(sb, eb)
			strings.write_string(sb, ")\n")
		}

		if len(node.key_expr) > 0 {
			emit_keyed_each_defs(
				defs, defs, id, node.children[0], node.item_name, scope_attr, script,
				items, own_items[:], next_each_id,
				rewrite_items_expr(node.cond, items, "b"),
				rewrite_items_expr(node.key_expr, items, "b"),
			)
			name := fmt.tprintf("_Each_%d", id)
			entry := fmt.tprintf("_Each_%d_Entry", id)
			cleanup := fmt.tprintf("_each_%d_cleanup", id)
			run_fn := fmt.tprintf("_each_%d_run", id)
			strings.write_string(sb, "\t")
			strings.write_string(sb, es)
			strings.write_string(sb, " := new(")
			strings.write_string(sb, name)
			strings.write_string(sb, ", hg.allocator(hg.get_env().current_scope))\n\t")
			strings.write_string(sb, es)
			strings.write_string(sb, "^ = ")
			strings.write_string(sb, name)
			strings.write_string(sb, "{ctx = ctx, start = ")
			strings.write_string(sb, ea)
			strings.write_string(sb, ", end = ")
			strings.write_string(sb, eb)
			strings.write_string(sb, ", scope = hg.get_env().current_scope, entries = make([dynamic]")
			strings.write_string(sb, entry)
			strings.write_string(sb, ", context.allocator)")
			for it, i in items {
				strings.write_string(sb, fmt.tprintf(", item_%d = %s", i, it.name))
			}
			strings.write_string(sb, "}\n\t_ = hg.on_cleanup(hg.get_env().current_scope, ")
			strings.write_string(sb, cleanup)
			strings.write_string(sb, ", rawptr(")
			strings.write_string(sb, es)
			strings.write_string(sb, "))\n\t_ = hg.create_effect(")
			strings.write_string(sb, es)
			strings.write_string(sb, ", ")
			strings.write_string(sb, run_fn)
			strings.write_string(sb, ")\n")
		} else {
			emit_nested_each_build_def(defs, node.children[0], node.cond, node.item_name, id, scope_attr, script, own_items[:], next_each_id)
			run_ty := fmt.tprintf("_EachRun_%d", id)
			run_fn := fmt.tprintf("_each_run_%d", id)

			// Local state/run for this nested list (captures ancestor items).
			strings.write_string(sb, "\t")
			strings.write_string(sb, run_ty)
			strings.write_string(sb, " :: struct { ctx: ^State, ")
			for _, i in items {
				strings.write_string(sb, fmt.tprintf("item_%d: T_Item_%d, ", i, i))
			}
			strings.write_string(sb, "start: dom.DOM_Node, end: dom.DOM_Node, frag: dom.DOM_Node, child: ^hg.Scope }\n")
			strings.write_string(sb, "\t")
			strings.write_string(sb, run_fn)
			strings.write_string(sb, " :: proc(b: ^")
			strings.write_string(sb, run_ty)
			strings.write_string(sb, ") {\n")
			strings.write_string(sb, "\t\tif b.child != nil do hg.destroy_scope(b.child)\n")
			strings.write_string(sb, "\t\t_env := hg.get_env()\n\t\t_prev := _env.current_scope\n")
			strings.write_string(sb, "\t\tb.child = hg.create_scope(nil, context.allocator)\n\t\t_env.current_scope = b.child\n")
			strings.write_string(sb, "\t\tdom.branch_clear(b.start, b.end)\n\t\tfor ")
			strings.write_string(sb, node.item_name)
			strings.write_string(sb, " in ")
			strings.write_string(sb, rewrite_items_expr(node.cond, items, "b"))
			strings.write_string(sb, " {\n\t\t\t_node := ")
			strings.write_string(sb, fmt.tprintf("_each_%d_build", id))
			strings.write_string(sb, "(b.ctx")
			for _, i in items {
				strings.write_string(sb, fmt.tprintf(", b.item_%d", i))
			}
			strings.write_string(sb, ", ")
			strings.write_string(sb, node.item_name)
			strings.write_string(sb, ")\n\t\t\tdom.append_child(b.frag, _node)\n\t\t}\n")
			strings.write_string(sb, "\t\tdom.branch_restore(b.start, b.end, b.frag)\n")
			strings.write_string(sb, "\t\t_env.current_scope = _prev\n\t}\n")

			strings.write_string(sb, "\t")
			strings.write_string(sb, es)
			strings.write_string(sb, " := new(")
			strings.write_string(sb, run_ty)
			strings.write_string(sb, ", hg.allocator(hg.get_env().current_scope))\n\t")
			strings.write_string(sb, es)
			strings.write_string(sb, "^ = ")
			strings.write_string(sb, run_ty)
			strings.write_string(sb, "{ctx = ctx, ")
			for _, i in items {
				strings.write_string(sb, fmt.tprintf("item_%d = %s, ", i, items[i].name))
			}
			strings.write_string(sb, "start = ")
			strings.write_string(sb, ea)
			strings.write_string(sb, ", end = ")
			strings.write_string(sb, eb)
			strings.write_string(sb, ", frag = dom.create_fragment(), child = nil}\n\t_ = hg.create_effect(")
			strings.write_string(sb, es)
			strings.write_string(sb, ", ")
			strings.write_string(sb, run_fn)
			strings.write_string(sb, ")\n")
		}
	}
}

emit_each_build_def :: proc(
	sb: ^strings.Builder,
	item_root: ^T_Node,
	item_name: string,
	id: int,
	scope_attr: string,
	script: string,
	items: []Item_Binding,
	next_each_id: ^int,
	defs: ^strings.Builder,
) {
	build := fmt.tprintf("_each_%d_build", id)
	strings.write_string(sb, "@(private=\"file\")\n")
	strings.write_string(sb, build)
	strings.write_string(sb, " :: proc(ctx: ^State")
	for it, i in items {
		strings.write_string(sb, ", ")
		strings.write_string(sb, it.name)
		strings.write_string(sb, ": $")
		strings.write_string(sb, fmt.tprintf("T_Item_%d", i))
	}
	strings.write_string(sb, ") -> dom.DOM_Node {\n")
	counter := 0
	emit_build_node(sb, item_root, "", "_root", items, &counter, scope_attr, script, next_each_id, defs, "")
	strings.write_string(sb, "\treturn _root\n}\n\n")
}

emit_nested_each_build_def :: proc(
	defs: ^strings.Builder,
	item_root: ^T_Node,
	list_expr: string,
	item_name: string,
	id: int,
	scope_attr: string,
	script: string,
	items: []Item_Binding,
	next_each_id: ^int,
) {
	_ = list_expr
	emit_each_build_def(defs, item_root, item_name, id, scope_attr, script, items, next_each_id, defs)
}

emit_keyed_each_defs :: proc(
	out: ^strings.Builder,
	nested_defs: ^strings.Builder,
	id: int,
	item_root: ^T_Node,
	item_name: string,
	scope_attr: string,
	script: string,
	ancestor_items: []Item_Binding,
	build_params: []Item_Binding,
	next_each_id: ^int,
	list_expr_rewritten: string,
	key_expr_rewritten: string,
) {
	name := fmt.tprintf("_Each_%d", id)
	entry := fmt.tprintf("_Each_%d_Entry", id)
	run := fmt.tprintf("_each_%d_run", id)
	cleanup := fmt.tprintf("_each_%d_cleanup", id)
	build := fmt.tprintf("_each_%d_build", id)

	strings.write_string(out, "@(private=\"file\")\n")
	strings.write_string(out, entry)
	strings.write_string(out, " :: struct {\n\tkey: string,\n\tsig: string,\n\tnode: dom.DOM_Node,\n\tchild: ^hg.Scope,\n}\n\n")
	strings.write_string(out, "@(private=\"file\")\n")
	strings.write_string(out, name)
	strings.write_string(out, " :: struct {\n\tctx: ^State,\n\tstart: dom.DOM_Node,\n\tend: dom.DOM_Node,\n\tscope: ^hg.Scope,\n\tentries: [dynamic]")
	strings.write_string(out, entry)
	strings.write_string(out, ",\n\tinitialized: bool,\n")
	for _, i in ancestor_items {
		strings.write_string(out, fmt.tprintf("\titem_%d: T_Item_%d,\n", i, i))
	}
	strings.write_string(out, "}\n\n")
	strings.write_string(out, "@(private=\"file\")\n")
	strings.write_string(out, cleanup)
	strings.write_string(out, " :: proc(p: rawptr) {\n\tb := cast(^")
	strings.write_string(out, name)
	strings.write_string(out, ")p\n\tif b != nil do delete(b.entries)\n}\n\n")

	strings.write_string(out, "@(private=\"file\")\n")
	strings.write_string(out, run)
	strings.write_string(out, " :: proc(b: ^")
	strings.write_string(out, name)
	strings.write_string(out, ") {\n")
	strings.write_string(out, "\tif !b.initialized {\n\t\tdom.branch_clear(b.start, b.end)\n\t\tb.initialized = true\n\t}\n")
	strings.write_string(out, "\t_env := hg.get_env()\n\t_prev := _env.current_scope\n\t_next := make([dynamic]")
	strings.write_string(out, entry)
	strings.write_string(out, ", context.allocator)\n\tfor ")
	strings.write_string(out, item_name)
	strings.write_string(out, " in ")
	strings.write_string(out, list_expr_rewritten)
	strings.write_string(out, " {\n\t\t_key := hg.text(")
	strings.write_string(out, key_expr_rewritten)
	strings.write_string(out, ")\n\t\t_sig := hg.text(")
	strings.write_string(out, item_name)
	strings.write_string(out, ")\n\t\t_found := -1\n\t\tfor _old, _oi in b.entries {\n\t\t\tif _old.key == _key {\n\t\t\t\t_used := false\n\t\t\t\tfor _ne in _next {\n\t\t\t\t\tif _ne.node == _old.node {\n\t\t\t\t\t\t_used = true\n\t\t\t\t\t\tbreak\n\t\t\t\t\t}\n\t\t\t\t}\n\t\t\t\tif !_used {\n\t\t\t\t\t_found = _oi\n\t\t\t\t\tbreak\n\t\t\t\t}\n\t\t\t}\n\t\t}\n\t\tif _found >= 0 && b.entries[_found].sig == _sig {\n\t\t\tappend(&_next, b.entries[_found])\n\t\t} else {\n\t\t\t_sc := hg.create_scope(b.scope, context.allocator)\n\t\t\t_env.current_scope = _sc\n\t\t\t_node := ")
	strings.write_string(out, build)
	strings.write_string(out, "(b.ctx")
	for _, i in ancestor_items {
		strings.write_string(out, fmt.tprintf(", b.item_%d", i))
	}
	strings.write_string(out, ", ")
	strings.write_string(out, item_name)
	strings.write_string(out, ")\n\t\t\t_env.current_scope = _prev\n\t\t\tdom.insert_before(b.end, _node)\n\t\t\tappend(&_next, ")
	strings.write_string(out, entry)
	strings.write_string(out, "{key = strings.clone(_key, hg.allocator(_sc)), sig = strings.clone(_sig, hg.allocator(_sc)), node = _node, child = _sc})\n\t\t}\n\t}\n")
	strings.write_string(out, "\tfor _old in b.entries {\n\t\t_kept := false\n\t\tfor _ne in _next {\n\t\t\tif _ne.node == _old.node {\n\t\t\t\t_kept = true\n\t\t\t\tbreak\n\t\t\t}\n\t\t}\n\t\tif !_kept {\n\t\t\tdom.detach(_old.node)\n\t\t\thg.destroy_scope(_old.child)\n\t\t}\n\t}\n")
	strings.write_string(out, "\t_ids := make([dynamic]u32, context.allocator)\n\tdefer delete(_ids)\n\tfor _ne in _next do append(&_ids, u32(_ne.node))\n\tdom.reorder_between(b.start, b.end, _ids[:])\n")
	strings.write_string(out, "\tdelete(b.entries)\n\tb.entries = _next\n}\n\n")

	emit_each_build_def(out, item_root, item_name, id, scope_attr, script, build_params, next_each_id, nested_defs)
}

emit_each_defs :: proc(
	sb: ^strings.Builder,
	list_expr: string,
	item_name: string,
	item_root: ^T_Node,
	idx: int,
	scope_attr: string,
	script: string,
	key_expr: string,
	next_each_id: ^int,
	nested_defs: ^strings.Builder,
) {
	if len(key_expr) > 0 {
		items := [1]Item_Binding{{name = item_name}}
		emit_keyed_each_defs(
			sb, nested_defs, idx, item_root, item_name, scope_attr, script,
			nil, items[:], next_each_id,
			replace_ctx(list_expr), replace_ctx(key_expr),
		)
		return
	}
	name := fmt.tprintf("_Each_%d", idx)
	run := fmt.tprintf("_each_%d_run", idx)
	build := fmt.tprintf("_each_%d_build", idx)

	strings.write_string(sb, "@(private=\"file\")\n")
	strings.write_string(sb, name)
	strings.write_string(sb, " :: struct { ctx: ^State, start: dom.DOM_Node, end: dom.DOM_Node, frag: dom.DOM_Node, child: ^hg.Scope }\n\n")
	strings.write_string(sb, "@(private=\"file\")\n")
	strings.write_string(sb, run)
	strings.write_string(sb, " :: proc(b: ^")
	strings.write_string(sb, name)
	strings.write_string(sb, ") {\n")
	strings.write_string(sb, "\tif b.child != nil do hg.destroy_scope(b.child)\n")
	strings.write_string(sb, "\t_env := hg.get_env()\n\t_prev := _env.current_scope\n")
	strings.write_string(sb, "\tb.child = hg.create_scope(nil, context.allocator)\n\t_env.current_scope = b.child\n")
	strings.write_string(sb, "\tdom.branch_clear(b.start, b.end)\n\tfor ")
	strings.write_string(sb, item_name)
	strings.write_string(sb, " in ")
	strings.write_string(sb, replace_ctx(list_expr))
	strings.write_string(sb, " {\n\t\t_node := ")
	strings.write_string(sb, build)
	strings.write_string(sb, "(b.ctx, ")
	strings.write_string(sb, item_name)
	strings.write_string(sb, ")\n\t\tdom.append_child(b.frag, _node)\n\t}\n")
	strings.write_string(sb, "\tdom.branch_restore(b.start, b.end, b.frag)\n")
	strings.write_string(sb, "\t_env.current_scope = _prev\n}\n\n")

	items := [1]Item_Binding{{name = item_name}}
	emit_each_build_def(sb, item_root, item_name, idx, scope_attr, script, items[:], next_each_id, nested_defs)
}

emit_each_codegen :: proc(sb: ^strings.Builder, each: Each_Binding, idx: int, scope_attr: string, script: string, next_each_id: ^int, defs: ^strings.Builder) {
	emit_each_defs(sb, each.list_expr, each.item_name, each.item_root, idx, scope_attr, script, each.key_expr, next_each_id, defs)
}

tree_needs_dynamic_child :: proc(node: ^T_Node, children: []Child_Descriptor) -> bool {
	_ = children
	if node == nil do return false
	if node.is_child {
		if !node.child_has_render do return true
		for c in node.children do if tree_needs_dynamic_child(c, children) do return true
		return false
	}
	if node.kind == .Each do return true
	if node.kind == .Slot do return false
	for c in node.children do if tree_needs_dynamic_child(c, children) do return true
	for c in node.else_children do if tree_needs_dynamic_child(c, children) do return true
	return false
}

event_needs_item_builder :: proc(script: string, events: []Event_Binding) -> bool {
	for e in events {
		if is_ident(e.handler) && handler_param_count(script, e.handler) >= 2 do return true
	}
	return false
}


// A plain `ctx.field` reference cannot be reactive by itself: mutations do not
// notify effects. SSR already rendered its value, so hydrate can skip a one-shot
// effect for it (attributes/text/boolean conditionals).
expr_is_plain_ctx_field :: proc(expr: string) -> bool {
	// A plain `ctx.field` (or a boolean combination of plain fields such as
	// `ctx.a && !ctx.b`) cannot be reactive by itself: mutating plain fields does
	// not notify effects. SSR already rendered its value, so hydration can skip
	// one-shot effects for these expressions.
	s := strings.trim_space(expr)
	if len(s) == 0 do return false
	saw_field := false
	i := 0
	for i < len(s) {
		c := s[i]
		if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
			i += 1
			continue
		}
		if c == '!' || c == '(' || c == ')' {
			i += 1
			continue
		}
		if c == '&' && i + 1 < len(s) && s[i + 1] == '&' {
			i += 2
			continue
		}
		if c == '|' && i + 1 < len(s) && s[i + 1] == '|' {
			i += 2
			continue
		}
		if strings.has_prefix(s[i:], "true") && (i + 4 == len(s) || !is_ident_char(s[i + 4])) {
			i += 4
			continue
		}
		if strings.has_prefix(s[i:], "false") && (i + 5 == len(s) || !is_ident_char(s[i + 5])) {
			i += 5
			continue
		}
		if strings.has_prefix(s[i:], "ctx.") {
			j := i + 4
			for j < len(s) {
				ch := s[j]
				ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_'
				if !ok do break
				j += 1
			}
			if j == i + 4 do return false
			saw_field = true
			i = j
			continue
		}
		return false
	}
	return saw_field
}
