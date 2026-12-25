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

Child_Descriptor :: struct {
	tag:         string, // PascalCase tag, e.g. "Counter"
	alias:       string, // Odin import alias, e.g. "counter"
	import_path: string, // relative import from the parent generated subpackage
	has_slot:    bool,   // child template contains <slot />
	has_render:  bool,   // child has a generated client render function
	interactive: bool,   // child needs wasm hydration
}

Compile_Options :: struct {
	component_name: string, // PascalCase, e.g. "Counter"
	file_stem:      string, // lower_snake, e.g. "counter"
	package_name:   string,
	core_import:     string,
	dom_import:      string,
	driver_js_import: string,
	children:         []Child_Descriptor,
	is_layout:        bool,
	user_imports:     string,
	minify:           bool, // minify scoped CSS in style_*.gen.odin
	// When the parent component is SSR-only, non-interactive child components
	// can be emitted directly into the parent HTML instead of wrapped in a
	// <huginn-island> with base64-encoded props.
	inline_static_children: bool,
	// When the component never enters client hydration (no signals, events or
	// bindings), SSR can render only the active {#if} branch with plain Odin
	// conditionals and plain {#each} loops, omitting comment anchors, wrappers
	// and hidden branch markup.
	ssr_only: bool,
}

Generated_File :: struct {
	name:    string,
	content: string,
}

Node_Kind :: enum { Element, Text, Expr, If, Each, Slot }

Attr :: struct {
	name:    string,
	value:   string,
	event:   bool,
	prevent: bool,
	stop:    bool,
	is_dynamic: bool,
}

Slot_Group :: struct {
	name:      string,
	nodes:     [dynamic]^T_Node,
	items:     [dynamic]string,
	helper_id: int,
}

T_Node :: struct {
	kind:          Node_Kind,
	tag:           string,
	text:          string,
	cond:          string,
	item_name:     string,
	key_expr:      string,
	attrs:         [dynamic]Attr,
	children:      [dynamic]^T_Node,
	else_children: [dynamic]^T_Node,
	is_child:       bool,
	child_alias:    string,
	child_import:   string,
	child_has_slot: bool,
	child_has_render: bool,
	child_is_interactive: bool,
	child_inline_ssr: bool,
	slot_id:        int,
	slot_name:      string,
	slot_groups:    [dynamic]Slot_Group,
	hydrate_id:     int,
	raw_id:         int,
	if_id:          int,
	dynamic_if:     bool,
	builders_emitted: bool,
}

Component :: struct {
	script:   string,
	template: string,
	style:    string,
}

Action_Param :: struct {
	name: string,
	typ:  string,
}

Action_Decl :: struct {
	name:        string,
	params:      []Action_Param,
	ret_type:    string,
	decl_text:   string,
	has_request: bool,
}

Form_Action_Decl :: struct {
	name:      string,
	decl_text: string,
	is_result: bool,
}

Binding_Path :: []int

Text_Binding :: struct {
	hydrate_id: int,
	expr:       string,
}

Event_Binding :: struct {
	hydrate_id: int,
	event:      string,
	handler:    string,
	prevent:    bool,
	stop:       bool,
}

Attr_Binding :: struct {
	hydrate_id: int,
	name:       string,
	expr:       string,
}

If_Binding :: struct {
	hydrate_id: int,
	cond:       string,
	node:       ^T_Node,
}

Each_Binding :: struct {
	hydrate_id: int,
	list_expr:  string,
	item_name:  string,
	key_expr:   string,
	item_root:  ^T_Node,
}

Raw_Binding :: struct {
	raw_id: int,
	expr:   string,
}

Stop_Kind :: enum { None, Close_Tag, Else, Else_If, End_Block, Await_Then, Await_Catch }
Stop_Result :: struct {
	kind: Stop_Kind,
	name: string,
	cond: string,
}

// ------------------------------------------------------------- utilities -

trim_space :: proc(s: string) -> string {
	lo := 0
	hi := len(s)
	for lo < hi && (s[lo] == ' ' || s[lo] == '\t' || s[lo] == '\r' || s[lo] == '\n') do lo += 1
	for hi > lo && (s[hi - 1] == ' ' || s[hi - 1] == '\t' || s[hi - 1] == '\r' || s[hi - 1] == '\n') do hi -= 1
	return s[lo:hi]
}

has_prefix :: proc(s, prefix: string) -> bool {
	return len(s) >= len(prefix) && s[:len(prefix)] == prefix
}

contains :: proc(s, needle: string) -> bool {
	return strings.index(s, needle) >= 0
}

is_ident :: proc(s: string) -> bool {
	if len(s) == 0 do return false
	for i in 0..<len(s) {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || (i > 0 && c >= '0' && c <= '9')
		if !ok do return false
	}
	return true
}

write_odin_string :: proc(buf: ^strings.Builder, s: string) {
	strings.write_byte(buf, '"')
	for i in 0..<len(s) {
		c := s[i]
		switch c {
		case '\\': strings.write_string(buf, "\\\\")
		case '"':  strings.write_string(buf, "\\\"")
		case '\n': strings.write_string(buf, "\\n")
		case '\r': strings.write_string(buf, "\\r")
		case '\t': strings.write_string(buf, "\\t")
		case:     strings.write_byte(buf, c)
		}
	}
	strings.write_byte(buf, '"')
}

write_html_escaped_static :: proc(buf: ^strings.Builder, s: string) {
	for i in 0..<len(s) {
		c := s[i]
		switch c {
		case '&': strings.write_string(buf, "&amp;")
		case '<': strings.write_string(buf, "&lt;")
		case '>': strings.write_string(buf, "&gt;")
		case '"': strings.write_string(buf, "&quot;")
		case:     strings.write_byte(buf, c)
		}
	}
}

replace_ctx :: proc(expr: string) -> string {
	// Template expressions use `ctx.field`; inside a generated effect the
	// context pointer is named `b.ctx`.
	out, _ := strings.replace_all(expr, "ctx.", "b.ctx.", context.temp_allocator)
	return out
}

is_ident_char :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

replace_ident :: proc(expr, ident, repl: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(expr) {
		if expr[i] == ident[0] && i + len(ident) <= len(expr) && expr[i:i + len(ident)] == ident {
			left_ok := i == 0 || !is_ident_char(expr[i - 1])
			right_ok := i + len(ident) == len(expr) || !is_ident_char(expr[i + len(ident)])
			if left_ok && right_ok {
				strings.write_string(&b, repl)
				i += len(ident)
				continue
			}
		}
		strings.write_byte(&b, expr[i])
		i += 1
	}
	return strings.to_string(b)
}

replace_binding_ident :: proc(expr, ident, repl: string) -> string {
	if len(ident) == 0 do return expr
	b := strings.builder_make(context.temp_allocator)
	in_str := u8(0)
	i := 0
	for i < len(expr) {
		c := expr[i]
		if in_str != 0 {
			strings.write_byte(&b, c)
			if c == in_str do in_str = 0
			i += 1
			continue
		}
		if c == '"' || c == '\'' {
			in_str = c
			strings.write_byte(&b, c)
			i += 1
			continue
		}
		if c == ident[0] && i + len(ident) <= len(expr) && expr[i:i + len(ident)] == ident {
			prev_ok := i == 0 || (!is_ident_char(expr[i - 1]) && expr[i - 1] != '.')
			next_ok := i + len(ident) == len(expr) || !is_ident_char(expr[i + len(ident)])
			if prev_ok && next_ok {
				strings.write_string(&b, repl)
				i += len(ident)
				continue
			}
		}
		strings.write_byte(&b, c)
		i += 1
	}
	return strings.to_string(b)
}

rewrite_await_tree :: proc(node: ^T_Node, ident, repl: string) {
	if node == nil do return
	switch node.kind {
	case .Expr:
		node.text = replace_binding_ident(node.text, ident, repl)
	case .If, .Each:
		node.cond = replace_binding_ident(node.cond, ident, repl)
	case .Element, .Text, .Slot:
	}
	if len(node.key_expr) > 0 do node.key_expr = replace_binding_ident(node.key_expr, ident, repl)
	for &a in node.attrs {
		if a.event || a.is_dynamic {
			a.value = replace_binding_ident(a.value, ident, repl)
		}
	}
	for c in node.children do rewrite_await_tree(c, ident, repl)
	for c in node.else_children do rewrite_await_tree(c, ident, repl)
}

rewrite_item_expr :: proc(expr, item_name: string) -> string {
	s := replace_ident(expr, item_name, strings.concatenate([]string{"b.", item_name}, context.temp_allocator))
	s, _ = strings.replace_all(s, "ctx.", "b.ctx.", context.temp_allocator)
	return s
}

tree_needs_fmt :: proc(node: ^T_Node) -> bool {
	if node.is_child && len(node.children) == 0 do return false
	if !node.is_child && node.kind == .Expr do return true
	for a in node.attrs {
		if !a.event && a.is_dynamic && !is_bool_attr(a.name) do return true
	}
	for c in node.children {
		if tree_needs_fmt(c) do return true
	}
	for c in node.else_children {
		if tree_needs_fmt(c) do return true
	}
	return false
}

tree_uses_hg :: proc(node: ^T_Node) -> bool {
	if contains(node.cond, "hg.") || contains(node.text, "hg.") do return true
	for a in node.attrs {
		if contains(a.value, "hg.") do return true
	}
	for c in node.children {
		if tree_uses_hg(c) do return true
	}
	for c in node.else_children {
		if tree_uses_hg(c) do return true
	}
	return false
}

mark_children :: proc(node: ^T_Node, children: []Child_Descriptor) {
	if node.kind == .Element { if len(children) > 0 {
			for ch in children {
				if node.tag == ch.tag {
					node.is_child = true
					node.child_alias = ch.alias
					node.child_import = ch.import_path
					node.child_has_slot = ch.has_slot
					node.child_has_render = ch.has_render
					node.child_is_interactive = ch.interactive
					break
				}
			}
		}
	}
	for c in node.children do mark_children(c, children)
	for c in node.else_children do mark_children(c, children)
}

mark_static_children :: proc(node: ^T_Node, enabled: bool) {
	if node.is_child do node.child_inline_ssr = enabled && !node.child_is_interactive
	for c in node.children do mark_static_children(c, enabled)
	for c in node.else_children do mark_static_children(c, enabled)
}

// Props identifiers in Odin cannot contain '-', so component attrs such as
// data-dialog-open / aria-label map to data_dialog_open / aria_label.
attr_prop_name :: proc(name: string) -> string {
	if strings.index_byte(name, '-') < 0 do return name
	b := strings.builder_make()
	for i in 0..<len(name) {
		ch := name[i]
		if ch == '-' do strings.write_byte(&b, '_')
		else do strings.write_byte(&b, ch)
	}
	return strings.to_string(b)
}

validate_tree :: proc(node: ^T_Node, ancestors: []string, in_each: bool = false, in_slot: bool = false, allow_slot_attr: bool = false, allow_child_in_each: bool = false) -> string {
	if node.kind != .Slot && len(node.slot_name) > 0 && !allow_slot_attr {
		return "slot=\"...\" is only allowed on direct children of a child component"
	}
	if node.kind == .Slot {
		if in_each do return "<slot /> inside {#each} is not supported yet"
		if in_slot do return "<slot /> inside child component content is not supported yet"
		for c in node.children {
			if e := validate_tree(c, ancestors, in_each, true, false, allow_child_in_each); len(e) > 0 do return e
		}
		return ""
	}
	if node.is_child {
		if in_each && !allow_child_in_each {
			if !node.child_has_render {
				return "child components inside reactive {#each} require a client-renderable component"
			}
		}
		for a in node.attrs {
			if a.event do continue
			if !is_ident(attr_prop_name(a.name)) do return "invalid child component prop name"
		}
		if len(node.children) > 0 {
			if !node.child_has_slot do return "child component has children but no <slot />"
			for c in node.children {
				if e := validate_tree(c, ancestors, in_each, true, true, allow_child_in_each); len(e) > 0 do return e
			}
		}
		return ""
	}
	if node.kind == .Each {
		if len(node.children) != 1 || node.children[0].kind != .Element {
			return "{#each} body must have exactly one root element"
		}
		for a in ancestors {
			if a == node.item_name {
				return "nested {#each} item name shadows an outer item"
			}
		}
		next_anc := make([]string, len(ancestors) + 1, context.temp_allocator)
		for a, i in ancestors do next_anc[i] = a
		next_anc[len(ancestors)] = node.item_name
		return validate_tree(node.children[0], next_anc, true, in_slot, false, allow_child_in_each)
	}
	for c in node.children {
		if e := validate_tree(c, ancestors, in_each, in_slot, false, allow_child_in_each); len(e) > 0 do return e
	}
	for c in node.else_children {
		if e := validate_tree(c, ancestors, in_each, in_slot, false, allow_child_in_each); len(e) > 0 do return e
	}
	return ""
}

validate_slot_names :: proc(node: ^T_Node, names: ^[dynamic]string) -> string {
	if node.kind == .Slot {
		for n in names^ {
			if n == node.slot_name do return "duplicate <slot /> name"
		}
		append(names, node.slot_name)
	}
	for c in node.children {
		if e := validate_slot_names(c, names); len(e) > 0 do return e
	}
	for c in node.else_children {
		if e := validate_slot_names(c, names); len(e) > 0 do return e
	}
	return ""
}

count_slots :: proc(node: ^T_Node) -> int {
	n := node.kind == .Slot ? 1 : 0
	for c in node.children do n += count_slots(c)
	for c in node.else_children do n += count_slots(c)
	return n
}

slot_has_fallback :: proc(node: ^T_Node) -> bool {
	if node.kind == .Slot && len(node.children) > 0 do return true
	for c in node.children do if slot_has_fallback(c) do return true
	for c in node.else_children do if slot_has_fallback(c) do return true
	return false
}

collect_slot_groups :: proc(node: ^T_Node, out: ^[dynamic]^Slot_Group, next_id: ^int, ancestors: []string = nil) {
	if node.is_child && len(node.children) > 0 {
		for child in node.children {
			name := child.slot_name
			seen := false
			for g in node.slot_groups {
				if g.name == name {
					seen = true
					break
				}
			}
			if !seen {
				g := Slot_Group{name = name, helper_id = next_id^}
				next_id^ += 1
				for a in ancestors do append(&g.items, strings.clone(a, context.allocator))
				for c2 in node.children {
					if c2.slot_name == name do append(&g.nodes, c2)
				}
				append(&node.slot_groups, g)
			}
		}
		for i in 0..<len(node.slot_groups) {
			append(out, &node.slot_groups[i])
		}
	}
	if node.kind == .Each {
		next_anc := make([]string, len(ancestors) + 1, context.temp_allocator)
		for a, i in ancestors do next_anc[i] = a
		next_anc[len(ancestors)] = node.item_name
		for c in node.children do collect_slot_groups(c, out, next_id, next_anc)
		for c in node.else_children do collect_slot_groups(c, out, next_id, next_anc)
		return
	}
	for c in node.children do collect_slot_groups(c, out, next_id, ancestors)
	for c in node.else_children do collect_slot_groups(c, out, next_id, ancestors)
}

handler_param_count :: proc(script, name: string) -> int {
	needle := strings.concatenate([]string{name, " :: proc("}, context.temp_allocator)
	idx := strings.index(script, needle)
	if idx < 0 do return 1
	start := idx + len(needle)
	depth := 1
	i := start
	for i < len(script) && depth > 0 {
		c := script[i]
		if c == '(' do depth += 1
		else if c == ')' do depth -= 1
		i += 1
	}
	if depth != 0 do return 1
	params := trim_space(script[start:i - 1])
	if len(params) == 0 do return 0
	count := 1
	adepth := 0
	for j in 0..<len(params) {
		c := params[j]
		if c == '(' || c == '[' || c == '{' {
			adepth += 1
		} else if c == ')' || c == ']' || c == '}' {
			adepth -= 1
		} else if c == ',' && adepth == 0 {
			count += 1
		}
	}
	return count
}

tree_event_uses_input_value :: proc(node: ^T_Node) -> bool {
	for a in node.attrs {
		if a.event && uses_input_value(a.value) do return true
	}
	for c in node.children {
		if tree_event_uses_input_value(c) do return true
	}
	for c in node.else_children {
		if tree_event_uses_input_value(c) do return true
	}
	return false
}

tree_event_needs_node :: proc(node: ^T_Node) -> bool {
	for a in node.attrs {
		if a.event && event_uses_input_state(a.value) do return true
	}
	for c in node.children {
		if tree_event_needs_node(c) do return true
	}
	for c in node.else_children {
		if tree_event_needs_node(c) do return true
	}
	return false
}

tree_has_slot :: proc(node: ^T_Node) -> bool {
	if node.kind == .Slot do return true
	for c in node.children do if tree_has_slot(c) do return true
	for c in node.else_children do if tree_has_slot(c) do return true
	return false
}

tree_has_encoded_child :: proc(node: ^T_Node) -> bool {
	if node.is_child && !node.child_inline_ssr do return true
	for c in node.children {
		if tree_has_encoded_child(c) do return true
	}
	for c in node.else_children {
		if tree_has_encoded_child(c) do return true
	}
	return false
}

tree_has_child :: proc(node: ^T_Node) -> bool {
	if node.is_child do return true
	for c in node.children {
		if tree_has_child(c) do return true
	}
	for c in node.else_children {
		if tree_has_child(c) do return true
	}
	return false
}

tree_has_bool_attr :: proc(node: ^T_Node) -> bool {
	for a in node.attrs {
		if !a.event && a.is_dynamic && is_bool_attr(a.name) do return true
	}
	for c in node.children {
		if tree_has_bool_attr(c) do return true
	}
	for c in node.else_children {
		if tree_has_bool_attr(c) do return true
	}
	return false
}

node_has_each :: proc(node: ^T_Node) -> bool {
	if node.kind == .Each do return true
	for c in node.children {
		if node_has_each(c) do return true
	}
	for c in node.else_children {
		if node_has_each(c) do return true
	}
	return false
}

to_pascal :: proc(name: string) -> string {
	b := strings.builder_make()
	upper := true
	for i in 0..<len(name) {
		c := name[i]
		if c == '_' {
			upper = true
			continue
		}
		if upper && c >= 'a' && c <= 'z' do c = c - 'a' + 'A'
		upper = false
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

find_matching_brace :: proc(src: string, open: int) -> int {
	depth := 0
	i := open
	for i < len(src) {
		c := src[i]
		switch c {
		case '"', '\'', '`':
			quote := c
			i += 1
			for i < len(src) && src[i] != quote {
				if quote != '`' && src[i] == '\\' do i += 1
				i += 1
			}
		case '/':
			if i + 1 < len(src) && src[i + 1] == '/' {
				for i < len(src) && src[i] != '\n' do i += 1
				continue
			}
			if i + 1 < len(src) && src[i + 1] == '*' {
				i += 2
				for i + 1 < len(src) && !(src[i] == '*' && src[i + 1] == '/') do i += 1
				i += 1
			}
		case '{':
			depth += 1
		case '}':
			depth -= 1
			if depth == 0 do return i
		}
		i += 1
	}
	return -1
}

extract_actions :: proc(script: string) -> (remaining: string, actions: []Action_Decl, err: string) {
	out := strings.builder_make()
	acts := make([dynamic]Action_Decl)
	i := 0
	for {
		idx := strings.index(script[i:], "@(server_action)")
		if idx < 0 {
			strings.write_string(&out, script[i:])
			break
		}
		attr_pos := i + idx
		strings.write_string(&out, script[i:attr_pos])
		p := attr_pos + len("@(server_action)")
		for p < len(script) && (script[p] == ' ' || script[p] == '\t' || script[p] == '\r' || script[p] == '\n') do p += 1
		decl_start := p
		proc_rel := strings.index(script[p:], ":: proc(")
		if proc_rel < 0 do return "", nil, "server_action must precede a proc declaration"
		proc_pos := p + proc_rel
		name := trim_space(script[p:proc_pos])
		if !is_ident(name) do return "", nil, "invalid server_action name"
		paren_start := proc_pos + len(":: proc(")
		paren_rel := strings.index(script[paren_start:], ")")
		if paren_rel < 0 do return "", nil, "unterminated server_action parameter list"
		paren_end := paren_start + paren_rel
		params_text := trim_space(script[paren_start:paren_end])
		params_list := make([dynamic]Action_Param)
		has_request := false
		if len(params_text) > 0 {
			part_start := 0
			depth := 0
			for idx2 in 0..=len(params_text) {
				at_end := idx2 == len(params_text)
				if !at_end {
					c := params_text[idx2]
					if c == '(' || c == '[' || c == '{' {
						depth += 1
					} else if c == ')' || c == ']' || c == '}' {
						depth -= 1
					}
				}
				if at_end || (params_text[idx2] == ',' && depth == 0) {
					part := trim_space(params_text[part_start:idx2])
					part_start = idx2 + 1
					if len(part) == 0 do continue
					colon := strings.index(part, ":")
					if colon <= 0 do return "", nil, "invalid server_action parameter"
					pname := trim_space(part[:colon])
					ptype := trim_space(part[colon + 1:])
					if !is_ident(pname) || len(ptype) == 0 do return "", nil, "invalid server_action parameter"
					if ptype == "^server.Request" {
						if len(params_list) > 0 || has_request do return "", nil, "server_action request context must be the first parameter"
						has_request = true
					} else {
						if strings.contains(ptype, "server.Request") do return "", nil, "server_action request context must be the first parameter"
						append(&params_list, Action_Param{name = pname, typ = ptype})
					}
				}
			}
		}
		q := paren_end + 1
		for q < len(script) && (script[q] == ' ' || script[q] == '\t' || script[q] == '\r' || script[q] == '\n') do q += 1
		if !has_prefix(script[q:], "->") do return "", nil, "server_action must declare a return type"
		q += 2
		for q < len(script) && (script[q] == ' ' || script[q] == '\t' || script[q] == '\r' || script[q] == '\n') do q += 1
		ret_start := q
		for q < len(script) && script[q] != '{' do q += 1
		if q >= len(script) do return "", nil, "server_action body must use braces"
		ret_type := trim_space(script[ret_start:q])
		if len(ret_type) == 0 do return "", nil, "missing server_action return type"
		brace_end := find_matching_brace(script, q)
		if brace_end < 0 do return "", nil, "unterminated server_action body"
		decl_end := brace_end + 1
		decl_text := script[decl_start:decl_end]
		append(&acts, Action_Decl{
			name        = name,
			params      = params_list[:],
			ret_type    = ret_type,
			decl_text   = decl_text,
			has_request = has_request,
		})
		// preserve a newline so generated line numbers stay roughly aligned
		strings.write_byte(&out, '\n')
		i = decl_end
	}
	return strings.to_string(out), acts[:], ""
}

extract_form_action :: proc(script: string) -> (remaining: string, form: Form_Action_Decl, found: bool, err: string) {
	idx := strings.index(script, "@(form_action)")
	if idx < 0 do return script, {}, false, ""
	out := strings.builder_make()
	strings.write_string(&out, script[:idx])
	p := idx + len("@(form_action)")
	for p < len(script) && (script[p] == ' ' || script[p] == '\t' || script[p] == '\r' || script[p] == '\n') do p += 1
	decl_start := p
	proc_rel := strings.index(script[p:], ":: proc(")
	if proc_rel < 0 do return "", {}, false, "form_action must precede a proc declaration"
	proc_pos := p + proc_rel
	name := trim_space(script[p:proc_pos])
	if !is_ident(name) do return "", {}, false, "invalid form_action name"
	brace_rel := strings.index(script[proc_pos:], "{")
	if brace_rel < 0 do return "", {}, false, "unterminated form_action declaration"
	brace_pos := proc_pos + brace_rel
	brace_end := find_matching_brace(script, brace_pos)
	if brace_end < 0 do return "", {}, false, "unterminated form_action body"
	decl_text := script[decl_start:brace_end + 1]
	header := script[proc_pos:brace_pos]
	arrow := -1
	for i in 0..<len(header) {
		if i + 1 < len(header) && header[i] == '-' && header[i + 1] == '>' do arrow = i
	}
	ret_type := arrow >= 0 ? trim_space(header[arrow + 2:]) : ""
	is_result := ret_type == "server.Form_Result"
	if !is_result && ret_type != "bool" {
		return "", {}, false, "form_action must return bool or server.Form_Result"
	}
	rest := script[brace_end + 1:]
	if strings.contains(rest, "@(form_action)") {
		return "", {}, false, "at most one @(form_action) is allowed per component"
	}
	strings.write_byte(&out, '\n')
	strings.write_string(&out, rest)
	return strings.to_string(out), Form_Action_Decl{name = name, decl_text = decl_text, is_result = is_result}, true, ""
}

// --------------------------------------------------------------- parsing -

find_section :: proc(src: string, tag: string) -> (body: string, ok: bool) {
	open := strings.concatenate([]string{"<", tag}, context.temp_allocator)
	close := strings.concatenate([]string{"</", tag, ">"}, context.temp_allocator)
	i := strings.index(src, open)
	if i < 0 do return "", false
	gt := strings.index(src[i:], ">")
	if gt < 0 do return "", false
	start := i + gt + 1
	end_rel := strings.index(src[start:], close)
	if end_rel < 0 do return "", false
	return src[start:start + end_rel], true
}

split_component :: proc(src: string) -> (comp: Component, err: string) {
	script, sok := find_section(src, "script")
	if !sok do return {}, "missing <script> block"
	template, tok := find_section(src, "template")
	if !tok do return {}, "missing <template> block"
	comp.script = trim_space(script)
	comp.template = template
	if len(comp.script) == 0 do return {}, "empty <script> block"
	if style, stok := find_section(src, "style"); stok {
		comp.style = trim_space(style)
	}
	return comp, ""
}

fnv1a :: proc(s: string) -> u32 {
	h := u32(2166136261)
	for i in 0..<len(s) {
		h ~= u32(s[i])
		h *= 16777619
	}
	return h
}

// Insert the scope attribute before pseudo-classes on each selector of a
// comma-separated selector list.
scope_selector :: proc(sel: string, attr: string) -> string {
	b := strings.builder_make()
	part_start := 0
	for i := 0; i <= len(sel); i += 1 {
		if i < len(sel) && sel[i] != ',' do continue
		part := trim_space(sel[part_start:i])
		if len(part) > 0 {
			if has_prefix(part, "@") {
				strings.write_string(&b, part)
			} else {
				colon := strings.index(part, ":")
				if colon < 0 {
					strings.write_string(&b, part)
					strings.write_string(&b, "[")
					strings.write_string(&b, attr)
					strings.write_string(&b, "]")
				} else {
					strings.write_string(&b, part[:colon])
					strings.write_string(&b, "[")
					strings.write_string(&b, attr)
					strings.write_string(&b, "]")
					strings.write_string(&b, part[colon:])
				}
			}
		}
		if i < len(sel) {
			strings.write_string(&b, ", ")
			part_start = i + 1
		}
	}
	return strings.to_string(b)
}

scope_css :: proc(css: string, attr: string) -> string {
	out := strings.builder_make()
	i := 0
	for i < len(css) {
		brace_rel := strings.index(css[i:], "{")
		if brace_rel < 0 {
			strings.write_string(&out, css[i:])
			break
		}
		brace := i + brace_rel
		sel_part := css[i:brace]
		trimmed := trim_space(sel_part)
		if strings.has_prefix(trimmed, "@") {
			end := find_matching_brace(css, brace)
			if end < 0 {
				strings.write_string(&out, css[i:])
				break
			}
			if strings.has_prefix(trimmed, "@media") || strings.has_prefix(trimmed, "@supports") || strings.has_prefix(trimmed, "@layer") || strings.has_prefix(trimmed, "@container") {
				strings.write_string(&out, sel_part)
				strings.write_byte(&out, '{')
				inner := scope_css(css[brace + 1:end], attr)
				strings.write_string(&out, inner)
				delete(inner)
				strings.write_byte(&out, '}')
			} else {
				strings.write_string(&out, css[i:end + 1])
			}
			i = end + 1
		} else {
			close_rel := strings.index(css[brace:], "}")
			if close_rel < 0 {
				strings.write_string(&out, css[i:])
				break
			}
			close_idx := brace + close_rel
			scoped_sel := scope_selector(sel_part, attr)
			strings.write_string(&out, scoped_sel)
			delete(scoped_sel)
			strings.write_string(&out, css[brace:close_idx + 1])
			i = close_idx + 1
		}
	}
	return strings.to_string(out)
}

TParser :: struct {
	src: string,
	pos: int,
	err: string,
}

skip_ws :: proc(p: ^TParser) {
	for p.pos < len(p.src) {
		c := p.src[p.pos]
		if c == ' ' || c == '\t' || c == '\r' || c == '\n' do p.pos += 1
		else do break
	}
}

fail :: proc(p: ^TParser, msg: string) {
	if len(p.err) == 0 do p.err = msg
}

new_node :: proc(kind: Node_Kind, tag: string = "", text: string = "") -> ^T_Node {
	n := new(T_Node)
	n.kind = kind
	n.tag = tag
	n.text = text
	return n
}

parse_nodes :: proc(p: ^TParser, out: ^[dynamic]^T_Node, stop_tag: string, stop_block: string) -> Stop_Result {
	for p.pos < len(p.src) && len(p.err) == 0 {
		c := p.src[p.pos]

		// Template control tags: {#if ...}, {:else}, {/if}
		if c == '{' && p.pos + 1 < len(p.src) {
			d := p.src[p.pos + 1]
			if d == '#' || d == ':' || d == '/' {
				start := p.pos + 2
				close_rel := strings.index(p.src[start:], "}")
				if close_rel < 0 {
					fail(p, "unterminated template directive")
					return {}
				}
				content := trim_space(p.src[start:start + close_rel])
				p.pos = start + close_rel + 1

				if d == '#' {
					if len(content) > 2 && content[:2] == "if" && (content[2] == ' ' || content[2] == '\t') {
						cond := trim_space(content[2:])
						if len(cond) == 0 {
							fail(p, "empty {#if} condition")
							return {}
						}
						node := new_node(.If)
						node.cond = cond
						append(out, node)

						stop := parse_nodes(p, &node.children, "", "if")
						if len(p.err) > 0 do return {}
						cur_if := node
						for stop.kind == .Else_If || stop.kind == .Else {
							if stop.kind == .Else_If {
								nested := new_node(.If)
								nested.cond = stop.cond
								append(&cur_if.else_children, nested)
								stop = parse_nodes(p, &nested.children, "", "if")
								if len(p.err) > 0 do return {}
								cur_if = nested
								continue
							}
							// plain else: parse remaining else branch
							stop = parse_nodes(p, &cur_if.else_children, "", "if")
							if len(p.err) > 0 do return {}
							if stop.kind != .End_Block || stop.name != "if" {
								fail(p, "expected {/if} after {:else}")
								return {}
							}
							stop = Stop_Result{kind = .End_Block, name = "if"}
							break
						}
						if stop.kind != .End_Block || stop.name != "if" {
							fail(p, "expected {/if}")
							return {}
						}
						continue
					}
					if len(content) > 4 && content[:4] == "each" && (content[4] == ' ' || content[4] == '\t') {
						rest := trim_space(content[4:])
						as_idx := strings.index(rest, " as ")
						if as_idx < 0 {
							fail(p, "{#each} must use `{#each list as item}`")
							return {}
						}
						list_expr := trim_space(rest[:as_idx])
						item_part := trim_space(rest[as_idx + 4:])
						key_expr := ""
						item_name := item_part
						if len(item_part) > 0 && item_part[len(item_part) - 1] == ')' {
							depth := 0
							open := -1
							for i := len(item_part) - 1; i >= 0; i -= 1 {
								if item_part[i] == ')' {
									depth += 1
								} else if item_part[i] == '(' {
									depth -= 1
									if depth == 0 {
										open = i
										break
									}
								}
							}
							if open <= 0 {
								fail(p, "invalid {#each} key expression")
								return {}
							}
							key_expr = trim_space(item_part[open + 1:len(item_part) - 1])
							item_name = trim_space(item_part[:open])
							if len(key_expr) == 0 {
								fail(p, "empty {#each} key expression")
								return {}
							}
						}
						if len(list_expr) == 0 || !is_ident(item_name) {
							fail(p, "invalid {#each} expression or item name")
							return {}
						}
						node := new_node(.Each)
						node.cond = list_expr
						node.item_name = item_name
						node.key_expr = key_expr
						append(out, node)

						stop := parse_nodes(p, &node.children, "", "each")
						if len(p.err) > 0 do return {}
						if stop.kind != .End_Block || stop.name != "each" {
							fail(p, "expected {/each}")
							return {}
						}
						continue
					}
					if len(content) > 6 && content[:6] == "await " {
						res_expr := trim_space(content[6:])
						if len(res_expr) == 0 {
							fail(p, "empty {#await} expression")
							return {}
						}
						pending_nodes := make([dynamic]^T_Node)
						then_nodes := make([dynamic]^T_Node)
						catch_nodes := make([dynamic]^T_Node)
						then_name := "value"
						catch_name := "err"
						seen_then := false
						seen_catch := false
						stop := parse_nodes(p, &pending_nodes, "", "await")
						if len(p.err) > 0 do return {}
						for stop.kind == .Await_Then || stop.kind == .Await_Catch {
							if stop.kind == .Await_Then {
								if seen_then {
									fail(p, "duplicate {:then} block")
									return {}
								}
								seen_then = true
								if len(stop.name) > 0 do then_name = stop.name
								stop = parse_nodes(p, &then_nodes, "", "await")
							} else {
								if seen_catch {
									fail(p, "duplicate {:catch} block")
									return {}
								}
								seen_catch = true
								if len(stop.name) > 0 do catch_name = stop.name
								stop = parse_nodes(p, &catch_nodes, "", "await")
							}
							if len(p.err) > 0 do return {}
						}
						if stop.kind != .End_Block || stop.name != "await" {
							fail(p, "expected {/await}")
							return {}
						}
						data_expr := strings.concatenate([]string{"hg.get((", res_expr, ").data)"}, context.temp_allocator)
						err_expr := strings.concatenate([]string{"hg.get((", res_expr, ").error)"}, context.temp_allocator)
						for c in then_nodes do rewrite_await_tree(c, then_name, data_expr)
						for c in catch_nodes do rewrite_await_tree(c, catch_name, err_expr)
						inner := new_node(.If)
						inner.cond = strings.concatenate([]string{"len(", err_expr, ") > 0"}, context.temp_allocator)
						inner.children = catch_nodes
						inner.else_children = then_nodes
						// Fetch high, block low: pending branch is only for the initial
						// load; when stale data exists, keep rendering {:then} while pending.
						outer := new_node(.If)
						outer.cond = strings.concatenate([]string{"hg.get((", res_expr, ").loading) && !hg.get((", res_expr, ").has_data)"}, context.temp_allocator)
						outer.children = pending_nodes
						append(&outer.else_children, inner)
						append(out, outer)
						continue
					}
					fail(p, "unsupported template block (supported: {#if}, {#each}, {#await})")
					return {}
				}
				if d == ':' {
					if stop_block == "if" && content == "else" {
						return Stop_Result{kind = .Else}
					}
					if stop_block == "if" && len(content) > 5 && content[:5] == "else " {
						rest := trim_space(content[5:])
						if len(rest) > 2 && rest[:2] == "if" && (len(rest) == 2 || rest[2] == ' ' || rest[2] == '\t') {
							cond2 := trim_space(rest[2:])
							if len(cond2) == 0 {
								fail(p, "empty {:else if} condition")
								return {}
							}
							return Stop_Result{kind = .Else_If, cond = cond2}
						}
					}
					if stop_block == "await" {
						if content == "then" {
							return Stop_Result{kind = .Await_Then}
						}
						if len(content) > 5 && content[:5] == "then " {
							name := trim_space(content[5:])
							if !is_ident(name) {
								fail(p, "invalid {:then} binding name")
								return {}
							}
							return Stop_Result{kind = .Await_Then, name = name}
						}
						if content == "catch" {
							return Stop_Result{kind = .Await_Catch}
						}
						if len(content) > 6 && content[:6] == "catch " {
							name := trim_space(content[6:])
							if !is_ident(name) {
								fail(p, "invalid {:catch} binding name")
								return {}
							}
							return Stop_Result{kind = .Await_Catch, name = name}
						}
						fail(p, "expected {:then} or {:catch} in {#await}")
						return {}
					}
					fail(p, "unexpected {:else}")
					return {}
				}
				// d == '/'
				if len(stop_block) > 0 && content == stop_block {
					return Stop_Result{kind = .End_Block, name = stop_block}
				}
				fail(p, "unexpected block closing tag")
				return {}
			}
		}

		if c == '<' {
			// closing tag?
			if p.pos + 1 < len(p.src) && p.src[p.pos + 1] == '/' {
				p.pos += 2
				start := p.pos
				for p.pos < len(p.src) && p.src[p.pos] != '>' do p.pos += 1
				if p.pos >= len(p.src) {
					fail(p, "unterminated closing tag")
					return {}
				}
				name := trim_space(p.src[start:p.pos])
				p.pos += 1
				if len(stop_tag) == 0 {
					fail(p, "unexpected closing tag")
					return {}
				}
				if name != stop_tag {
					fail(p, "mismatched closing tag")
					return {}
				}
				return Stop_Result{kind = .Close_Tag, name = name}
			}

			// opening tag
			p.pos += 1 // skip '<'
			start := p.pos
			for p.pos < len(p.src) {
				ch := p.src[p.pos]
				if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '>' || ch == '/' do break
				p.pos += 1
			}
			tag := p.src[start:p.pos]
			if len(tag) == 0 {
				fail(p, "empty tag name")
				return {}
			}

			if tag == "slot" {
				skip_ws(p)
				slot_name := ""
				closed := false
				self_closed := false
				for p.pos < len(p.src) {
					if p.src[p.pos] == '/' && p.pos + 1 < len(p.src) && p.src[p.pos + 1] == '>' {
						p.pos += 2
						self_closed = true
						break
					}
					if p.src[p.pos] == '>' {
						p.pos += 1
						closed = true
						break
					}
					name_start := p.pos
					for p.pos < len(p.src) {
						ch := p.src[p.pos]
						if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '=' || ch == '>' || ch == '/' do break
						p.pos += 1
					}
					an := p.src[name_start:p.pos]
					if len(an) == 0 {
						fail(p, "invalid <slot> attribute")
						return {}
					}
					skip_ws(p)
					if p.pos >= len(p.src) || p.src[p.pos] != '=' {
						fail(p, "<slot> attributes must have values")
						return {}
					}
					p.pos += 1
					skip_ws(p)
					if p.pos >= len(p.src) || (p.src[p.pos] != '"' && p.src[p.pos] != '\'') {
						fail(p, "<slot> attribute values must be quoted strings")
						return {}
					}
					quote := p.src[p.pos]
					p.pos += 1
					vstart := p.pos
					for p.pos < len(p.src) && p.src[p.pos] != quote do p.pos += 1
					if p.pos >= len(p.src) {
						fail(p, "unterminated <slot> attribute string")
						return {}
					}
					val := p.src[vstart:p.pos]
					p.pos += 1
					if an != "name" {
						fail(p, "<slot> only supports the name attribute")
						return {}
					}
					if len(slot_name) > 0 {
						fail(p, "duplicate <slot> name attribute")
						return {}
					}
					slot_name = val
					skip_ws(p)
				}
				if !closed && !self_closed {
					fail(p, "unterminated <slot> tag")
					return {}
				}
				node := new_node(.Slot)
				node.slot_name = slot_name
				append(out, node)
				if !self_closed {
					stop := parse_nodes(p, &node.children, "slot", "")
					if len(p.err) > 0 do return {}
					if stop.kind != .Close_Tag || stop.name != "slot" {
						fail(p, "expected </slot>")
						return {}
					}
				}
				continue
			}

			elem := new_node(.Element, tag)
			append(out, elem)
			self_closing := false

			for {
				skip_ws(p)
				if p.pos >= len(p.src) {
					fail(p, "unterminated opening tag")
					return {}
				}
				if p.src[p.pos] == '>' {
					p.pos += 1
					break
				}
				if p.src[p.pos] == '/' && p.pos + 1 < len(p.src) && p.src[p.pos + 1] == '>' {
					self_closing = true
					p.pos += 2
					break
				}

				name_start := p.pos
				for p.pos < len(p.src) {
					ch := p.src[p.pos]
					if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '=' || ch == '>' || ch == '/' do break
					p.pos += 1
				}
				attr_name := p.src[name_start:p.pos]
				if len(attr_name) == 0 {
					fail(p, "invalid attribute name")
					return {}
				}
				skip_ws(p)
				if p.pos >= len(p.src) || p.src[p.pos] != '=' {
					fail(p, "attributes must have values in the SFC MVP")
					return {}
				}
				p.pos += 1
				skip_ws(p)

				raw_value := ""
				value_is_expr := false
				if p.pos >= len(p.src) {
					fail(p, "missing attribute value")
					return {}
				}
				ch := p.src[p.pos]
				if ch == '"' || ch == '\'' {
					quote := ch
					p.pos += 1
					vstart := p.pos
					for p.pos < len(p.src) && p.src[p.pos] != quote do p.pos += 1
					if p.pos >= len(p.src) {
						fail(p, "unterminated attribute string")
						return {}
					}
					raw_value = p.src[vstart:p.pos]
					p.pos += 1
				} else if ch == '{' {
					p.pos += 1
					vstart := p.pos
					for p.pos < len(p.src) && p.src[p.pos] != '}' do p.pos += 1
					if p.pos >= len(p.src) {
						fail(p, "unterminated attribute expression")
						return {}
					}
					raw_value = trim_space(p.src[vstart:p.pos])
					value_is_expr = true
					p.pos += 1
				} else {
					vstart := p.pos
					for p.pos < len(p.src) {
						vc := p.src[p.pos]
						if vc == ' ' || vc == '\t' || vc == '\r' || vc == '\n' || vc == '>' || vc == '/' do break
						p.pos += 1
					}
					raw_value = p.src[vstart:p.pos]
				}

				if attr_name == "slot" {
					if value_is_expr || len(raw_value) == 0 {
						fail(p, "slot attribute must be a static non-empty name")
						return {}
					}
					elem.slot_name = raw_value
				} else if has_prefix(attr_name, "@") {
					event_name := attr_name[1:]
					if !value_is_expr {
						fail(p, "event attributes must use @event={handler}")
						return {}
					}
					if len(raw_value) == 0 {
						fail(p, "empty event handler")
						return {}
					}
					prevent := false
					stop := false
					for len(event_name) > 0 {
						if strings.has_suffix(event_name, ".prevent") {
							prevent = true
							event_name = event_name[:len(event_name) - len(".prevent")]
						} else if strings.has_suffix(event_name, ".stop") {
							stop = true
							event_name = event_name[:len(event_name) - len(".stop")]
						} else {
							break
						}
					}
					if len(event_name) == 0 {
						fail(p, "empty event name")
						return {}
					}
					append(&elem.attrs, Attr{name = event_name, value = raw_value, event = true, prevent = prevent, stop = stop})
				} else if has_prefix(attr_name, "bind:") {
					bind_name := attr_name[5:]
					if !value_is_expr {
						fail(p, "bind directives must use bind:name={signal}")
						return {}
					}
					if len(raw_value) == 0 {
						fail(p, "empty bind expression")
						return {}
					}
					if bind_name == "value" {
						get_expr := strings.concatenate([]string{"hg.get(", raw_value, ")"}, context.allocator)
						set_expr := strings.concatenate([]string{"hg.set(", raw_value, ", input_value)"}, context.allocator)
						append(&elem.attrs, Attr{name = "value", value = get_expr, is_dynamic = true})
						append(&elem.attrs, Attr{name = "input", value = set_expr, event = true})
					} else if bind_name == "checked" {
						get_expr := strings.concatenate([]string{"hg.get(", raw_value, ")"}, context.allocator)
						set_expr := strings.concatenate([]string{"hg.set(", raw_value, ", input_checked)"}, context.allocator)
						append(&elem.attrs, Attr{name = "checked", value = get_expr, is_dynamic = true})
						append(&elem.attrs, Attr{name = "change", value = set_expr, event = true})
					} else {
						fail(p, "unsupported bind directive (supported: value, checked)")
						return {}
					}
				} else {
					append(&elem.attrs, Attr{
						name       = attr_name,
						value      = raw_value,
						event      = false,
						is_dynamic = value_is_expr,
					})
				}
			}

			if !self_closing {
				res := parse_nodes(p, &elem.children, tag, "")
				if len(p.err) > 0 do return {}
				if res.kind != .Close_Tag || res.name != tag {
					fail(p, "unclosed element")
					return {}
				}
			}
			continue
		}

		// text / interpolation segment until next '<' or control directive
		start := p.pos
		for p.pos < len(p.src) && p.src[p.pos] != '<' {
			if p.src[p.pos] == '{' && p.pos + 1 < len(p.src) {
				d := p.src[p.pos + 1]
				if d == '#' || d == ':' || d == '/' do break
			}
			p.pos += 1
		}
		seg := p.src[start:p.pos]
		trimmed := trim_space(seg)
		if len(trimmed) == 0 do continue

		brace := strings.index(trimmed, "{")
		if brace < 0 {
			append(out, new_node(.Text, "", trimmed))
			continue
		}

		// MVP: allow only a single interpolation with optional surrounding whitespace.
		close_rel := strings.index(trimmed[brace:], "}")
		if close_rel < 0 {
			fail(p, "unterminated template expression")
			return {}
		}
		close_idx := brace + close_rel
		before := trim_space(trimmed[:brace])
		after := trim_space(trimmed[close_idx + 1:])
		if len(before) > 0 || len(after) > 0 {
			fail(p, "mixed text and interpolation is not supported yet (use one expression per element)")
			return {}
		}
		expr := trim_space(trimmed[brace + 1:close_idx])
		if len(expr) == 0 {
			fail(p, "empty template expression")
			return {}
		}
		if strings.has_prefix(expr, "@html ") {
			raw := strings.trim_space(expr[len("@html "):])
			if len(raw) == 0 {
				fail(p, "empty @html expression")
				return {}
			}
			raw_node := new_node(.Element, "huginn-raw")
			append(&raw_node.attrs, Attr{name = "innerHTML", value = raw, is_dynamic = true})
			append(out, raw_node)
			continue
		}
		append(out, new_node(.Expr, "", expr))
	}

	if len(p.err) == 0 {
		if len(stop_tag) > 0 do fail(p, "unclosed element")
		else if len(stop_block) > 0 do fail(p, "unclosed template block")
	}
	return {}
}

parse_template :: proc(template: string) -> (root: ^T_Node, err: string) {
	p := TParser{src = template}
	synth := new_node(.Element, "")
	parse_nodes(&p, &synth.children, "", "")
	if len(p.err) > 0 {
		destroy_tree(synth)
		return nil, p.err
	}
	if len(synth.children) != 1 {
		destroy_tree(synth)
		return nil, "template must have exactly one root element"
	}
	root = synth.children[0]
	if root.kind != .Element {
		destroy_tree(synth)
		return nil, "template root must be an element"
	}
	// Detach the real root before releasing the synthetic container.
	delete(synth.children)
	delete(synth.attrs)
	delete(synth.else_children)
	free(synth)
	return root, ""
}

destroy_tree :: proc(n: ^T_Node) {
	if n == nil do return
	for c in n.children do destroy_tree(c)
	for c in n.else_children do destroy_tree(c)
	for g in n.slot_groups {
		delete(g.nodes)
		delete(g.items)
	}
	delete(n.slot_groups)
	delete(n.attrs)
	delete(n.children)
	delete(n.else_children)
	free(n)
}

// ------------------------------------------------------------- bindings -

dom_node_count :: proc(node: ^T_Node) -> int {
	if node.kind == .If do return 2
	return 1
}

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

@(private="file")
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

@(private="file")
_write_val :: proc(sb: ^strings.Builder, v: any) {
	s := fmt.tprintf("%v", v)
	if len(s) == 0 {
		// Keep an empty text node in SSR output so hydration paths stay stable.
		strings.write_string(sb, "​")
		return
	}
	_esc_write(sb, s)
}

@(private="file")
_write_attr_val :: proc(sb: ^strings.Builder, v: any) {
	_esc_attr_write(sb, fmt.tprintf("%v", v))
}

@(private="file")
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
