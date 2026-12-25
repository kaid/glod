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


copy_path_with :: proc(path: ^[dynamic]int, extra: int = 0, has_extra: bool = false) -> Binding_Path {
	n := len(path^) + (has_extra ? 1 : 0)
	p := make([]int, n)
	for i in 0..<len(path^) do p[i] = path^[i]
	if has_extra do p[n - 1] = extra
	return p
}

slot_name_id :: proc(names: ^[dynamic]string, name: string) -> int {
	for n, i in names^ {
		if n == name do return i
	}
	append(names, name)
	return len(names^) - 1
}

collect_bindings :: proc(
	node: ^T_Node,
	texts: ^[dynamic]Text_Binding,
	events: ^[dynamic]Event_Binding,
	attrs: ^[dynamic]Attr_Binding,
	ifs: ^[dynamic]If_Binding,
	eachs: ^[dynamic]Each_Binding,
	raws: ^[dynamic]Raw_Binding,
) {
	if node.kind == .Expr {
		if node.hydrate_id > 0 && !expr_is_plain_ctx_field(node.text) {
			append(texts, Text_Binding{hydrate_id = node.hydrate_id, expr = node.text})
		}
		return
	}
	if node.is_child {
		for a in node.attrs {
			if a.event {
				append(events, Event_Binding{hydrate_id = node.hydrate_id, event = a.name, handler = a.value, prevent = a.prevent, stop = a.stop})
			}
		}
		for child in node.children do collect_bindings(child, texts, events, attrs, ifs, eachs, raws)
		return
	}
	if node.kind == .Slot {
		for child in node.children do collect_bindings(child, texts, events, attrs, ifs, eachs, raws)
		return
	}
	if node.kind == .Element {
		if node.tag == "huginn-raw" {
			if node.hydrate_id > 0 {
				raw_expr := ""
				for a in node.attrs {
					if a.name == "innerHTML" do raw_expr = a.value
				}
				append(raws, Raw_Binding{raw_id = node.raw_id, expr = raw_expr})
			}
			for child in node.children do collect_bindings(child, texts, events, attrs, ifs, eachs, raws)
			return
		}
		for a in node.attrs {
			if a.event {
				append(events, Event_Binding{hydrate_id = node.hydrate_id, event = a.name, handler = a.value, prevent = a.prevent, stop = a.stop})
			} else if a.is_dynamic && !expr_is_plain_ctx_field(a.value) {
				append(attrs, Attr_Binding{hydrate_id = node.hydrate_id, name = a.name, expr = a.value})
			}
		}
		for child in node.children do collect_bindings(child, texts, events, attrs, ifs, eachs, raws)
		return
	}
	if node.kind == .If {
		if node.dynamic_if {
			append(ifs, If_Binding{hydrate_id = node.if_id, cond = node.cond, node = node})
			return
		}
		for child in node.children do collect_bindings(child, texts, events, attrs, ifs, eachs, raws)
		for child in node.else_children do collect_bindings(child, texts, events, attrs, ifs, eachs, raws)
		return
	}
	if node.kind == .Each {
		if len(node.children) == 1 {
			append(eachs, Each_Binding{
				hydrate_id = node.hydrate_id,
				list_expr  = node.cond,
				item_name  = node.item_name,
				key_expr   = node.key_expr,
				item_root  = node.children[0],
			})
		}
	}
}

// Assign stable per-component IDs used by hydration: hydrate_id for DOM nodes
// looked up by attribute/comment marker, and if_id for every conditional block
// (including nested branch builders generated in client code).
assign_hydrate_ids :: proc(node: ^T_Node, next_hydrate, next_if, next_raw: ^int, global_ok: bool) {
	if node.is_child {
		if global_ok {
			has_event := false
			for a in node.attrs do if a.event do has_event = true
			if has_event {
				next_hydrate^ += 1
				node.hydrate_id = next_hydrate^
			}
		}
		for c in node.children do assign_hydrate_ids(c, next_hydrate, next_if, next_raw, global_ok)
		return
	}
	switch node.kind {
	case .Expr:
		if global_ok && !expr_is_plain_ctx_field(node.text) {
			next_hydrate^ += 1
			node.hydrate_id = next_hydrate^
		}
	case .Element:
		if node.tag == "huginn-raw" {
			next_raw^ += 1
			node.raw_id = next_raw^
		}
		if global_ok {
			need := false
			for a in node.attrs {
				if a.event do need = true
				else if a.is_dynamic && !expr_is_plain_ctx_field(a.value) do need = true
			}
			if need {
				next_hydrate^ += 1
				node.hydrate_id = next_hydrate^
			}
		}
		for c in node.children do assign_hydrate_ids(c, next_hydrate, next_if, next_raw, global_ok)
	case .If:
		next_if^ += 1
		node.if_id = next_if^
		is_dyn := !expr_is_plain_ctx_field(node.cond)
		node.dynamic_if = is_dyn && global_ok
		if is_dyn && global_ok {
			for c in node.children do assign_hydrate_ids(c, next_hydrate, next_if, next_raw, false)
			for c in node.else_children do assign_hydrate_ids(c, next_hydrate, next_if, next_raw, false)
		} else {
			inner_global := global_ok && !is_dyn
			for c in node.children do assign_hydrate_ids(c, next_hydrate, next_if, next_raw, inner_global)
			for c in node.else_children do assign_hydrate_ids(c, next_hydrate, next_if, next_raw, inner_global)
		}
	case .Each:
		if global_ok && len(node.children) == 1 {
			next_hydrate^ += 1
			node.hydrate_id = next_hydrate^
		}
		for c in node.children do assign_hydrate_ids(c, next_hydrate, next_if, next_raw, false)
	case .Slot:
		for c in node.children do assign_hydrate_ids(c, next_hydrate, next_if, next_raw, global_ok)
	case .Text:
	}
}

tree_has_keyed_each :: proc(node: ^T_Node) -> bool {
	if node.kind == .Each && len(node.key_expr) > 0 do return true
	for c in node.children do if tree_has_keyed_each(c) do return true
	for c in node.else_children do if tree_has_keyed_each(c) do return true
	return false
}

tree_has_if :: proc(node: ^T_Node) -> bool {
	if node.kind == .If do return true
	for c in node.children {
		if tree_has_if(c) do return true
	}
	for c in node.else_children {
		if tree_has_if(c) do return true
	}
	return false
}

// --------------------------------------------------------------- codegen -
