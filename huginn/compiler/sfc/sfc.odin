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
