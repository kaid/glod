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

emit_path_walk :: proc(sb: ^strings.Builder, var_name: string, root_name: string, path: []int, slot_names: []string) {
	strings.write_string(sb, "\t")
	strings.write_string(sb, var_name)
	strings.write_string(sb, " := ")
	strings.write_string(sb, root_name)
	strings.write_string(sb, "\n")
	for idx in path {
		strings.write_string(sb, "\t")
		strings.write_string(sb, var_name)
		if idx < 0 {
			strings.write_string(sb, " = dom.find_slot(")
			strings.write_string(sb, var_name)
			strings.write_string(sb, ", ")
			sid := -idx - 1
			name := sid >= 0 && sid < len(slot_names) ? slot_names[sid] : ""
			write_odin_string(sb, name)
			strings.write_string(sb, ")\n")
		} else {
			strings.write_string(sb, " = dom.child_at(")
			strings.write_string(sb, var_name)
			strings.write_string(sb, ", ")
			strings.write_string(sb, fmt.tprintf("%d", idx)) // compiler-time small int, temp ok
			strings.write_string(sb, ")\n")
		}
	}
}

Item_Binding :: struct {
	name: string,
}

rewrite_items_expr :: proc(expr: string, items: []Item_Binding, target: string) -> string {
	s := replace_ident(expr, "ctx", strings.concatenate([]string{target, ".ctx"}, context.temp_allocator))
	for it, i in items {
		repl := fmt.tprintf("%s.item_%d", target, i)
		s = replace_ident(s, it.name, repl)
	}
	return s
}

uses_ident :: proc(expr, ident: string) -> bool {
	i := 0
	for i < len(expr) {
		if expr[i] == ident[0] && i + len(ident) <= len(expr) && expr[i:i + len(ident)] == ident {
			left_ok := i == 0 || !is_ident_char(expr[i - 1])
			right_ok := i + len(ident) == len(expr) || !is_ident_char(expr[i + len(ident)])
			if left_ok && right_ok do return true
		}
		i += 1
	}
	return false
}

rewrite_form_value_call :: proc(expr, node_expr: string) -> (out: string, changed: bool) {
	needle := "form_value("
	if !strings.contains(expr, needle) do return expr, false
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(expr) {
		idx := strings.index(expr[i:], needle)
		if idx < 0 {
			strings.write_string(&b, expr[i:])
			break
		}
		abs := i + idx
		if abs > 0 && is_ident_char(expr[abs - 1]) {
			strings.write_string(&b, expr[i:abs + len(needle)])
			i = abs + len(needle)
			continue
		}
		strings.write_string(&b, expr[i:abs])
		j := abs + len(needle)
		for j < len(expr) && (expr[j] == ' ' || expr[j] == '\t') do j += 1
		ok := false
		if j < len(expr) && (expr[j] == '"' || expr[j] == '\'') {
			quote := expr[j]
			j += 1
			start := j
			for j < len(expr) && expr[j] != quote do j += 1
			if j < len(expr) {
				field := expr[start:j]
				j += 1
				for j < len(expr) && (expr[j] == ' ' || expr[j] == '\t') do j += 1
				if j < len(expr) && expr[j] == ')' {
					strings.write_string(&b, "_huginn_form_value(")
					strings.write_string(&b, node_expr)
					strings.write_string(&b, ", ")
					write_odin_string(&b, field)
					strings.write_string(&b, ")")
					i = j + 1
					changed = true
					ok = true
				}
			}
		}
		if !ok {
			strings.write_string(&b, needle)
			i = abs + len(needle)
		}
	}
	return strings.to_string(b), changed
}

rewrite_form_checked_call :: proc(expr, node_expr: string) -> (out: string, changed: bool) {
	needle := "form_checked("
	if !strings.contains(expr, needle) do return expr, false
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(expr) {
		idx := strings.index(expr[i:], needle)
		if idx < 0 {
			strings.write_string(&b, expr[i:])
			break
		}
		abs := i + idx
		if abs > 0 && is_ident_char(expr[abs - 1]) {
			strings.write_string(&b, expr[i:abs + len(needle)])
			i = abs + len(needle)
			continue
		}
		strings.write_string(&b, expr[i:abs])
		j := abs + len(needle)
		for j < len(expr) && (expr[j] == ' ' || expr[j] == '\t') do j += 1
		ok := false
		if j < len(expr) && (expr[j] == '"' || expr[j] == '\'') {
			quote := expr[j]
			j += 1
			start := j
			for j < len(expr) && expr[j] != quote do j += 1
			if j < len(expr) {
				field := expr[start:j]
				j += 1
				for j < len(expr) && (expr[j] == ' ' || expr[j] == '\t') do j += 1
				if j < len(expr) && expr[j] == ')' {
					strings.write_string(&b, "_huginn_form_checked(")
					strings.write_string(&b, node_expr)
					strings.write_string(&b, ", ")
					write_odin_string(&b, field)
					strings.write_string(&b, ")")
					i = j + 1
					changed = true
					ok = true
				}
			}
		}
		if !ok {
			strings.write_string(&b, needle)
			i = abs + len(needle)
		}
	}
	return strings.to_string(b), changed
}

rewrite_event_expr :: proc(expr: string, items: []Item_Binding, target: string) -> string {
	s := rewrite_items_expr(expr, items, target)
	s = replace_ident(s, "input_value", "_val")
	s = replace_ident(s, "input_checked", "_checked")
	if uses_form_data(s) {
		repl := strings.concatenate([]string{"_huginn_form_data(", target, ".node)"}, context.temp_allocator)
		s = replace_ident(s, "form_data", repl)
	}
	if strings.contains(s, "form_value(") {
		if out, changed := rewrite_form_value_call(s, strings.concatenate([]string{target, ".node"}, context.temp_allocator)); changed {
			s = out
		}
	}
	if strings.contains(s, "form_checked(") {
		if out, changed := rewrite_form_checked_call(s, strings.concatenate([]string{target, ".node"}, context.temp_allocator)); changed {
			s = out
		}
	}
	return s
}

uses_form_value :: proc(expr: string) -> bool {
	return strings.contains(expr, "form_value(")
}

uses_form_checked :: proc(expr: string) -> bool {
	return strings.contains(expr, "form_checked(")
}

uses_form_data :: proc(expr: string) -> bool {
	return uses_ident(expr, "form_data")
}

tree_uses_form_value :: proc(node: ^T_Node) -> bool {
	for a in node.attrs {
		if a.event && uses_form_value(a.value) do return true
	}
	for c in node.children {
		if tree_uses_form_value(c) do return true
	}
	for c in node.else_children {
		if tree_uses_form_value(c) do return true
	}
	return false
}

tree_uses_form_checked :: proc(node: ^T_Node) -> bool {
	for a in node.attrs {
		if a.event && uses_form_checked(a.value) do return true
	}
	for c in node.children {
		if tree_uses_form_checked(c) do return true
	}
	for c in node.else_children {
		if tree_uses_form_checked(c) do return true
	}
	return false
}

tree_uses_form_data :: proc(node: ^T_Node) -> bool {
	for a in node.attrs {
		if a.event && uses_form_data(a.value) do return true
	}
	for c in node.children {
		if tree_uses_form_data(c) do return true
	}
	for c in node.else_children {
		if tree_uses_form_data(c) do return true
	}
	return false
}

uses_input_value :: proc(expr: string) -> bool {
	return uses_ident(expr, "input_value")
}

uses_input_checked :: proc(expr: string) -> bool {
	return uses_ident(expr, "input_checked")
}

event_uses_input_state :: proc(expr: string) -> bool {
	return uses_input_value(expr) || uses_input_checked(expr) || uses_form_value(expr) || uses_form_checked(expr) || uses_form_data(expr)
}

is_bool_attr :: proc(name: string) -> bool {
	switch name {
	case "checked", "disabled", "hidden", "selected", "readonly", "required", "multiple", "open", "autofocus":
		return true
	}
	return false
}

is_void_tag :: proc(tag: string) -> bool {
	switch tag {
	case "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr":
		return true
	}
	return false
}

emit_items_struct_fields :: proc(sb: ^strings.Builder, items: []Item_Binding) {
	strings.write_string(sb, "ctx: ^State, ")
	for _, i in items {
		strings.write_string(sb, fmt.tprintf("item_%d: T_Item_%d, ", i, i))
	}
}

emit_items_init_fields :: proc(sb: ^strings.Builder, items: []Item_Binding) {
	strings.write_string(sb, "ctx = ctx, ")
	for it, i in items {
		strings.write_string(sb, fmt.tprintf("item_%d = %s, ", i, it.name))
	}
}

emit_items_proc_params :: proc(sb: ^strings.Builder, items: []Item_Binding) {
	for it, i in items {
		if i > 0 do strings.write_string(sb, ", ")
		strings.write_string(sb, it.name)
		strings.write_string(sb, ": $")
		strings.write_string(sb, fmt.tprintf("T_Item_%d", i))
	}
}

append_event_flags :: proc(sb: ^strings.Builder, prevent, stop: bool) {
	if !prevent && !stop do return
	strings.write_string(sb, ", ")
	strings.write_string(sb, prevent ? "true" : "false")
	strings.write_string(sb, ", ")
	strings.write_string(sb, stop ? "true" : "false")
}

emit_items_call_args :: proc(sb: ^strings.Builder, items: []Item_Binding, target: string) {
	for _, i in items {
		if i > 0 do strings.write_string(sb, ", ")
		strings.write_string(sb, fmt.tprintf("%s.item_%d", target, i))
	}
}

emit_if_builder_defs :: proc(
	out_defs: ^strings.Builder,
	node: ^T_Node,
	items: []Item_Binding,
	scope_attr, script: string,
	next_each_id: ^int,
	defs: ^strings.Builder,
	slots_var: string,
) {
	if node.builders_emitted do return
	node.builders_emitted = true
	id := node.if_id
	for bi in 0..<2 {
		body := strings.builder_make()
		bc := 0
		children: []^T_Node
		if bi == 0 {
			children = node.children[:]
		} else {
			children = node.else_children[:]
		}
		for child in children {
			cvar := fmt.tprintf("_n%d", bc)
			bc += 1
			emit_build_node(&body, child, "parent", cvar, items, &bc, scope_attr, script, next_each_id, defs, slots_var)
		}
		suffix := bi == 0 ? "t" : "e"
		strings.write_string(out_defs, "@(private=\"file\")\n")
		strings.write_string(out_defs, fmt.tprintf("_if_%d_build_%s :: proc(ctx: ^State, parent: dom.DOM_Node", id, suffix))
		for it, i in items {
			strings.write_string(out_defs, ", ")
			strings.write_string(out_defs, it.name)
			strings.write_string(out_defs, ": $")
			strings.write_string(out_defs, fmt.tprintf("T_Item_%d", i))
		}
		strings.write_string(out_defs, ") {\n")
		strings.write_string(out_defs, strings.to_string(body))
		strings.write_string(out_defs, "}\n\n")
		strings.builder_destroy(&body)
	}
}

emit_if_call :: proc(sb: ^strings.Builder, id: int, suffix, fragment, ctx_expr: string, items: []Item_Binding) {
	strings.write_string(sb, fmt.tprintf("_if_%d_build_%s(", id, suffix))
	strings.write_string(sb, ctx_expr)
	strings.write_string(sb, ", ")
	strings.write_string(sb, fragment)
	for _, i in items {
		strings.write_string(sb, fmt.tprintf(", b.item_%d", i))
	}
	strings.write_string(sb, ")")
}

emit_if_runtime :: proc(
	sb: ^strings.Builder,
	node: ^T_Node,
	items: []Item_Binding,
	parent_var, root_var: string,
	create_anchors: bool,
	scope_attr, script: string,
	next_each_id: ^int,
	defs: ^strings.Builder,
	slots_var: string,
) {
	id := node.if_id
	id_str := fmt.tprintf("%d", id)
	emit_if_builder_defs(defs, node, items, scope_attr, script, next_each_id, defs, slots_var)
	strings.write_string(sb, "\t{\n")
	if create_anchors {
		strings.write_string(sb, fmt.tprintf("\t_if_s%s := dom.create_comment(", id_str))
		write_odin_string(sb, fmt.tprintf("hg-if:%s", id_str))
		strings.write_string(sb, ")\n")
		strings.write_string(sb, fmt.tprintf("\t_if_e%s := dom.create_comment(", id_str))
		write_odin_string(sb, fmt.tprintf("hg-eif:%s", id_str))
		strings.write_string(sb, ")\n")
		strings.write_string(sb, "\tdom.append_child(")
		strings.write_string(sb, parent_var)
		strings.write_string(sb, ", _if_s")
		strings.write_string(sb, id_str)
		strings.write_string(sb, ")\n")
		strings.write_string(sb, "\tdom.append_child(")
		strings.write_string(sb, parent_var)
		strings.write_string(sb, ", _if_e")
		strings.write_string(sb, id_str)
		strings.write_string(sb, ")\n")
	} else {
		strings.write_string(sb, fmt.tprintf("\t_if_s%s := dom.find_comment(", id_str))
		strings.write_string(sb, root_var)
		strings.write_string(sb, ", ")
		write_odin_string(sb, fmt.tprintf("hg-if:%s", id_str))
		strings.write_string(sb, ")\n")
		strings.write_string(sb, fmt.tprintf("\t_if_e%s := dom.find_comment(", id_str))
		strings.write_string(sb, root_var)
		strings.write_string(sb, ", ")
		write_odin_string(sb, fmt.tprintf("hg-eif:%s", id_str))
		strings.write_string(sb, ")\n")
		strings.write_string(sb, "\tif _if_s")
		strings.write_string(sb, id_str)
		strings.write_string(sb, " != 0 && _if_e")
		strings.write_string(sb, id_str)
		strings.write_string(sb, " != 0 {\n")
		strings.write_string(sb, "\t\tdom.branch_clear(_if_s")
		strings.write_string(sb, id_str)
		strings.write_string(sb, ", _if_e")
		strings.write_string(sb, id_str)
		strings.write_string(sb, ")\n")
	}
	indent := create_anchors ? "\t" : "\t\t"
	strings.write_string(sb, indent)
	strings.write_string(sb, "_if_tf")
	strings.write_string(sb, id_str)
	strings.write_string(sb, " := dom.create_fragment()\n")
	strings.write_string(sb, indent)
	strings.write_string(sb, "_if_ef")
	strings.write_string(sb, id_str)
	strings.write_string(sb, " := dom.create_fragment()\n")
	strings.write_string(sb, indent)
	strings.write_string(sb, "_IfState_")
	strings.write_string(sb, id_str)
	strings.write_string(sb, " :: struct { ")
	emit_items_struct_fields(sb, items)
	strings.write_string(sb, "start: dom.DOM_Node, end: dom.DOM_Node, tf: dom.DOM_Node, ef: dom.DOM_Node, ready: bool, shown: bool, tb: bool, eb: bool }\n")
	// effect run procedure
	strings.write_string(sb, indent)
	strings.write_string(sb, "_if_run_")
	strings.write_string(sb, id_str)
	strings.write_string(sb, " :: proc(b: ^_IfState_")
	strings.write_string(sb, id_str)
	strings.write_string(sb, ") {\n")
	strings.write_string(sb, indent)
	strings.write_string(sb, "\t_cond := ")
	strings.write_string(sb, rewrite_items_expr(node.cond, items, "b"))
	strings.write_string(sb, "\n")
	// helper closures generated inline as plain lines
	write_if_line := proc(sb: ^strings.Builder, indent: string, text: string) {
		strings.write_string(sb, indent)
		strings.write_string(sb, "\t")
		strings.write_string(sb, text)
		strings.write_string(sb, "\n")
	}
	write_if_line(sb, indent, "if !b.ready {")
	write_if_line(sb, indent, "\tb.ready = true")
	write_if_line(sb, indent, "\tb.shown = _cond")
	write_if_line(sb, indent, "\tif _cond {")
	write_if_line(sb, indent, "\t\tb.tb = true")
	strings.write_string(sb, indent)
	strings.write_string(sb, "\t\t")
	emit_if_call(sb, id, "t", "b.tf", "b.ctx", items)
	strings.write_string(sb, "\n")
	write_if_line(sb, indent, "\t\tdom.branch_restore(b.start, b.end, b.tf)")
	write_if_line(sb, indent, "\t} else {")
	write_if_line(sb, indent, "\t\tb.eb = true")
	strings.write_string(sb, indent)
	strings.write_string(sb, "\t\t")
	emit_if_call(sb, id, "e", "b.ef", "b.ctx", items)
	strings.write_string(sb, "\n")
	write_if_line(sb, indent, "\t\tdom.branch_restore(b.start, b.end, b.ef)")
	write_if_line(sb, indent, "\t}")
	write_if_line(sb, indent, "\treturn")
	write_if_line(sb, indent, "}")
	write_if_line(sb, indent, "if _cond == b.shown do return")
	write_if_line(sb, indent, "if b.shown {")
	write_if_line(sb, indent, "\tdom.branch_capture(b.start, b.end, b.tf)")
	write_if_line(sb, indent, "} else {")
	write_if_line(sb, indent, "\tdom.branch_capture(b.start, b.end, b.ef)")
	write_if_line(sb, indent, "}")
	write_if_line(sb, indent, "if _cond {")
	write_if_line(sb, indent, "\tif !b.tb {")
	write_if_line(sb, indent, "\t\tb.tb = true")
	strings.write_string(sb, indent)
	strings.write_string(sb, "\t\t")
	emit_if_call(sb, id, "t", "b.tf", "b.ctx", items)
	strings.write_string(sb, "\n")
	write_if_line(sb, indent, "\t}")
	write_if_line(sb, indent, "\tdom.branch_restore(b.start, b.end, b.tf)")
	write_if_line(sb, indent, "} else {")
	write_if_line(sb, indent, "\tif !b.eb {")
	write_if_line(sb, indent, "\t\tb.eb = true")
	strings.write_string(sb, indent)
	strings.write_string(sb, "\t\t")
	emit_if_call(sb, id, "e", "b.ef", "b.ctx", items)
	strings.write_string(sb, "\n")
	write_if_line(sb, indent, "\t}")
	write_if_line(sb, indent, "\tdom.branch_restore(b.start, b.end, b.ef)")
	write_if_line(sb, indent, "}")
	write_if_line(sb, indent, "b.shown = _cond")
	strings.write_string(sb, indent)
	strings.write_string(sb, "}\n")
	// state + effect
	strings.write_string(sb, indent)
	strings.write_string(sb, "_if_st")
	strings.write_string(sb, id_str)
	strings.write_string(sb, " := new(_IfState_")
	strings.write_string(sb, id_str)
	strings.write_string(sb, ", hg.allocator(hg.get_env().current_scope))\n")
	strings.write_string(sb, indent)
	strings.write_string(sb, "_if_st")
	strings.write_string(sb, id_str)
	strings.write_string(sb, "^ = _IfState_")
	strings.write_string(sb, id_str)
	strings.write_string(sb, "{")
	emit_items_init_fields(sb, items)
	strings.write_string(sb, "start = _if_s")
	strings.write_string(sb, id_str)
	strings.write_string(sb, ", end = _if_e")
	strings.write_string(sb, id_str)
	strings.write_string(sb, ", tf = _if_tf")
	strings.write_string(sb, id_str)
	strings.write_string(sb, ", ef = _if_ef")
	strings.write_string(sb, id_str)
	strings.write_string(sb, "}\n")
	strings.write_string(sb, indent)
	strings.write_string(sb, "_ = hg.create_effect(_if_st")
	strings.write_string(sb, id_str)
	strings.write_string(sb, ", _if_run_")
	strings.write_string(sb, id_str)
	strings.write_string(sb, ")\n")
	if !create_anchors {
		strings.write_string(sb, "\t}\n")
	}
	strings.write_string(sb, "\t}\n")
}

emit_raw_hydrate :: proc(sb: ^strings.Builder, raw: Raw_Binding) {
	id := fmt.tprintf("%d", raw.raw_id)
	cs := fmt.tprintf("_raw_cs%s", id)
	ce := fmt.tprintf("_raw_ce%s", id)
	st := fmt.tprintf("_raw_st%s", id)
	ty := fmt.tprintf("_RawState_%s", id)
	run := fmt.tprintf("_raw_run_%s", id)
	strings.write_string(sb, "\t{\n")
	strings.write_string(sb, "\t\t")
	strings.write_string(sb, cs)
	strings.write_string(sb, " := dom.find_comment(root, ")
	write_odin_string(sb, fmt.tprintf("hg-raw:%s", id))
	strings.write_string(sb, ")\n\t\t")
	strings.write_string(sb, ce)
	strings.write_string(sb, " := dom.find_comment(root, ")
	write_odin_string(sb, fmt.tprintf("hg-eraw:%s", id))
	strings.write_string(sb, ")\n\t\tif ")
	strings.write_string(sb, cs)
	strings.write_string(sb, " != 0 && ")
	strings.write_string(sb, ce)
	strings.write_string(sb, " != 0 {\n\t\t\t")
	strings.write_string(sb, ty)
	strings.write_string(sb, " :: struct { ctx: ^State, start: dom.DOM_Node, end: dom.DOM_Node }\n\t\t\t")
	strings.write_string(sb, run)
	strings.write_string(sb, " :: proc(b: ^")
	strings.write_string(sb, ty)
	strings.write_string(sb, ") { dom.range_set_html(b.start, b.end, hg.text(")
	strings.write_string(sb, replace_ctx(raw.expr))
	strings.write_string(sb, ")) }\n\t\t\t")
	strings.write_string(sb, st)
	strings.write_string(sb, " := new(")
	strings.write_string(sb, ty)
	strings.write_string(sb, ", hg.allocator(hg.get_env().current_scope))\n\t\t\t")
	strings.write_string(sb, st)
	strings.write_string(sb, "^ = ")
	strings.write_string(sb, ty)
	strings.write_string(sb, "{ctx = ctx, start = ")
	strings.write_string(sb, cs)
	strings.write_string(sb, ", end = ")
	strings.write_string(sb, ce)
	strings.write_string(sb, "}\n\t\t\t_ = hg.create_effect(")
	strings.write_string(sb, st)
	strings.write_string(sb, ", ")
	strings.write_string(sb, run)
	strings.write_string(sb, ")\n\t\t}\n\t}\n")
}
