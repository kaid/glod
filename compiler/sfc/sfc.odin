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

Compile_Options :: struct {
	component_name: string, // PascalCase, e.g. "Counter"
	file_stem:      string, // lower_snake, e.g. "counter"
	package_name:   string,
	core_import:    string,
	dom_import:     string,
}

Generated_File :: struct {
	name:    string,
	content: string,
}

Node_Kind :: enum { Element, Text, Expr }

Attr :: struct {
	name:    string,
	value:   string,
	event:   bool,
	is_dynamic: bool,
}

T_Node :: struct {
	kind:     Node_Kind,
	tag:      string,
	text:     string,
	attrs:    [dynamic]Attr,
	children: [dynamic]^T_Node,
}

Component :: struct {
	script:   string,
	template: string,
}

Binding_Path :: []int

Text_Binding :: struct {
	path: Binding_Path,
	expr: string,
}

Event_Binding :: struct {
	path:    Binding_Path,
	event:   string,
	handler: string,
}

Attr_Binding :: struct {
	path: Binding_Path,
	name: string,
	expr: string,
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
	return comp, ""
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

parse_nodes :: proc(p: ^TParser, parent: ^T_Node, stop_tag: string) {
	for p.pos < len(p.src) && len(p.err) == 0 {
		c := p.src[p.pos]

		if c == '<' {
			// closing tag?
			if p.pos + 1 < len(p.src) && p.src[p.pos + 1] == '/' {
				p.pos += 2
				start := p.pos
				for p.pos < len(p.src) && p.src[p.pos] != '>' do p.pos += 1
				if p.pos >= len(p.src) {
					fail(p, "unterminated closing tag")
					return
				}
				name := trim_space(p.src[start:p.pos])
				p.pos += 1
				if len(stop_tag) == 0 {
					fail(p, "unexpected closing tag")
					return
				}
				if name != stop_tag {
					fail(p, "mismatched closing tag")
					return
				}
				return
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
				return
			}

			elem := new_node(.Element, tag)
			append(&parent.children, elem)
			self_closing := false

			for {
				skip_ws(p)
				if p.pos >= len(p.src) {
					fail(p, "unterminated opening tag")
					return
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
					return
				}
				skip_ws(p)
				if p.pos >= len(p.src) || p.src[p.pos] != '=' {
					fail(p, "attributes must have values in the SFC MVP")
					return
				}
				p.pos += 1
				skip_ws(p)

				raw_value := ""
				value_is_expr := false
				if p.pos >= len(p.src) {
					fail(p, "missing attribute value")
					return
				}
				ch := p.src[p.pos]
				if ch == '"' || ch == '\'' {
					quote := ch
					p.pos += 1
					vstart := p.pos
					for p.pos < len(p.src) && p.src[p.pos] != quote do p.pos += 1
					if p.pos >= len(p.src) {
						fail(p, "unterminated attribute string")
						return
					}
					raw_value = p.src[vstart:p.pos]
					p.pos += 1
				} else if ch == '{' {
					p.pos += 1
					vstart := p.pos
					for p.pos < len(p.src) && p.src[p.pos] != '}' do p.pos += 1
					if p.pos >= len(p.src) {
						fail(p, "unterminated attribute expression")
						return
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

				if has_prefix(attr_name, "@") {
					event_name := attr_name[1:]
					if !value_is_expr {
						fail(p, "event attributes must use @event={handler}")
						return
					}
					if !is_ident(raw_value) {
						fail(p, "event handler must be an identifier in the SFC MVP")
						return
					}
					if len(event_name) == 0 {
						fail(p, "empty event name")
						return
					}
					append(&elem.attrs, Attr{name = event_name, value = raw_value, event = true})
				} else {
					append(&elem.attrs, Attr{
						name    = attr_name,
						value   = raw_value,
						event   = false,
						is_dynamic = value_is_expr,
					})
				}
			}

			if !self_closing {
				parse_nodes(p, elem, tag)
			}
			continue
		}

		// text / interpolation segment until next '<'
		start := p.pos
		for p.pos < len(p.src) && p.src[p.pos] != '<' do p.pos += 1
		seg := p.src[start:p.pos]
		trimmed := trim_space(seg)
		if len(trimmed) == 0 do continue

		brace := strings.index(trimmed, "{")
		if brace < 0 {
			append(&parent.children, new_node(.Text, "", trimmed))
			continue
		}

		// MVP: allow only a single interpolation with optional surrounding whitespace.
		close_rel := strings.index(trimmed[brace:], "}")
		if close_rel < 0 {
			fail(p, "unterminated template expression")
			return
		}
		close_idx := brace + close_rel
		before := trim_space(trimmed[:brace])
		after := trim_space(trimmed[close_idx + 1:])
		if len(before) > 0 || len(after) > 0 {
			fail(p, "mixed text and interpolation is not supported yet (use one expression per element)")
			return
		}
		expr := trim_space(trimmed[brace + 1:close_idx])
		if len(expr) == 0 {
			fail(p, "empty template expression")
			return
		}
		append(&parent.children, new_node(.Expr, "", expr))
	}

	if len(stop_tag) > 0 && len(p.err) == 0 {
		fail(p, "unclosed element")
	}
}

release_synth :: proc(synth: ^T_Node) {
	delete(synth.children)
	delete(synth.attrs)
	free(synth)
}

parse_template :: proc(template: string) -> (root: ^T_Node, err: string) {
	p := TParser{src = template}
	synth := new_node(.Element, "")
	parse_nodes(&p, synth, "")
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
	free(synth)
	return root, ""
}

destroy_tree :: proc(n: ^T_Node) {
	if n == nil do return
	for c in n.children do destroy_tree(c)
	delete(n.attrs)
	delete(n.children)
	free(n)
}

// ------------------------------------------------------------- bindings -

collect_bindings :: proc(
	node: ^T_Node,
	path: ^[dynamic]int,
	texts: ^[dynamic]Text_Binding,
	events: ^[dynamic]Event_Binding,
	attrs: ^[dynamic]Attr_Binding,
) {
	if node.kind == .Expr {
		p := make([]int, len(path^))
		copy(p, path^[:])
		append(texts, Text_Binding{path = p, expr = node.text})
		return
	}
	if node.kind == .Element {
		for a in node.attrs {
			p := make([]int, len(path^))
			copy(p, path^[:])
			if a.event {
				append(events, Event_Binding{path = p, event = a.name, handler = a.value})
			} else if a.is_dynamic {
				append(attrs, Attr_Binding{path = p, name = a.name, expr = a.value})
			} else {
				delete(p)
			}
		}
		for i in 0..<len(node.children) {
			append(path, i)
			collect_bindings(node.children[i], path, texts, events, attrs)
			pop(path)
		}
	}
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

emit_ssr_node :: proc(sb: ^strings.Builder, node: ^T_Node) {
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
		strings.write_string(sb, "\t_write_val(sb, ")
		strings.write_string(sb, node.text)
		strings.write_string(sb, ")\n")

	case .Element:
		chunk := strings.builder_make()
		strings.write_byte(&chunk, '<')
		strings.write_string(&chunk, node.tag)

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
				part := strings.concatenate([]string{" ", a.name, "=\""}, context.temp_allocator)
				strings.write_string(sb, "\tstrings.write_string(sb, ")
				write_odin_string(sb, part)
				strings.write_string(sb, ")\n")
				strings.write_string(sb, "\t_write_attr_val(sb, ")
				strings.write_string(sb, a.value)
				strings.write_string(sb, ")\n")
				strings.write_string(sb, "\tstrings.write_string(sb, \"\\\"\")\n")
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

		for c in node.children {
			emit_ssr_node(sb, c)
		}

		close := strings.concatenate([]string{"</", node.tag, ">"}, context.temp_allocator)
		strings.write_string(sb, "\tstrings.write_string(sb, ")
		write_odin_string(sb, close)
		strings.write_string(sb, ")\n")
	}
}

gen_script_file :: proc(comp: Component, opts: Compile_Options) -> string {
	sb := strings.builder_make()
	strings.write_string(&sb, "package ")
	strings.write_string(&sb, opts.package_name)
	strings.write_string(&sb, "\n\n")
	write_imports(&sb,
		need_strings = contains(comp.script, "strings."),
		need_fmt     = contains(comp.script, "fmt."),
		need_hg      = contains(comp.script, "hg."),
		need_dom     = contains(comp.script, "dom."),
		opts         = opts,
	)
	strings.write_byte(&sb, '\n')
	strings.write_string(&sb, comp.script)
	strings.write_byte(&sb, '\n')
	return strings.to_string(sb)
}

gen_ssr_file :: proc(comp: Component, root: ^T_Node, texts: []Text_Binding, attrs: []Attr_Binding, opts: Compile_Options) -> string {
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
	need_fmt := len(texts) > 0 || len(attrs) > 0
	need_hg := contains(strings.to_string(exprs), "hg.")
	write_imports(&sb, need_strings = true, need_fmt = need_fmt, need_hg = need_hg, need_dom = false, opts = opts)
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
	_esc_write(sb, fmt.tprintf("%v", v))
}

@(private="file")
_write_attr_val :: proc(sb: ^strings.Builder, v: any) {
	_esc_attr_write(sb, fmt.tprintf("%v", v))
}

`)
	}

	strings.write_string(&sb, "ssr_")
	strings.write_string(&sb, opts.component_name)
	strings.write_string(&sb, " :: proc(sb: ^strings.Builder, ctx: ^State) {\n")
	strings.write_string(&sb, "\t_ = ctx\n")
	emit_ssr_node(&sb, root)
	strings.write_string(&sb, "}\n")
	return strings.to_string(sb)
}

emit_path_walk :: proc(sb: ^strings.Builder, var_name: string, root_name: string, path: []int) {
	strings.write_string(sb, "\t")
	strings.write_string(sb, var_name)
	strings.write_string(sb, " := ")
	strings.write_string(sb, root_name)
	strings.write_string(sb, "\n")
	for idx in path {
		strings.write_string(sb, "\t")
		strings.write_string(sb, var_name)
		strings.write_string(sb, " = dom.child_at(")
		strings.write_string(sb, var_name)
		strings.write_string(sb, ", ")
		strings.write_string(sb, fmt.tprintf("%d", idx)) // compiler-time small int, temp ok
		strings.write_string(sb, ")\n")
	}
}

gen_hydrate_file :: proc(comp: Component, texts: []Text_Binding, events: []Event_Binding, attrs: []Attr_Binding, opts: Compile_Options) -> string {
	sb := strings.builder_make()
	strings.write_string(&sb, "#+build js\n")
	strings.write_string(&sb, "package ")
	strings.write_string(&sb, opts.package_name)
	strings.write_string(&sb, "\n\n")

	all_exprs := strings.builder_make()
	for t in texts {
		strings.write_string(&all_exprs, t.expr)
		strings.write_byte(&all_exprs, '\n')
	}
	for a in attrs {
		strings.write_string(&all_exprs, a.expr)
		strings.write_byte(&all_exprs, '\n')
	}
	need_fmt := len(texts) > 0 || len(attrs) > 0
	need_hg := (len(texts) > 0) || (len(attrs) > 0) || contains(strings.to_string(all_exprs), "hg.")
	write_imports(&sb, need_strings = false, need_fmt = need_fmt, need_hg = need_hg, need_dom = true, opts = opts)
	strings.builder_destroy(&all_exprs)
	strings.write_byte(&sb, '\n')

	for a, i in attrs {
		name := fmt.tprintf("_Attr_%d", i)
		run := fmt.tprintf("_attr_%d_run", i)
		strings.write_string(&sb, "@(private=\"file\")\n")
		strings.write_string(&sb, name)
		strings.write_string(&sb, " :: struct {\n\tctx: ^State,\n\tnode: dom.DOM_Node,\n}\n\n")
		strings.write_string(&sb, "@(private=\"file\")\n")
		strings.write_string(&sb, run)
		strings.write_string(&sb, " :: proc(b: ")
		strings.write_string(&sb, name)
		strings.write_string(&sb, ") {\n\tdom.set_attr(b.node, ")
		write_odin_string(&sb, a.name)
		strings.write_string(&sb, ", fmt.tprintf(\"%v\", ")
		strings.write_string(&sb, replace_ctx(a.expr))
		strings.write_string(&sb, "))\n}\n\n")
	}

	for t, i in texts {
		name := fmt.tprintf("_Bind_%d", i)
		run := fmt.tprintf("_bind_%d_run", i)
		strings.write_string(&sb, "@(private=\"file\")\n")
		strings.write_string(&sb, name)
		strings.write_string(&sb, " :: struct {\n\tctx: ^State,\n\tnode: dom.DOM_Node,\n}\n\n")
		strings.write_string(&sb, "@(private=\"file\")\n")
		strings.write_string(&sb, run)
		strings.write_string(&sb, " :: proc(b: ")
		strings.write_string(&sb, name)
		strings.write_string(&sb, ") {\n\tdom.set_text(b.node, fmt.tprintf(\"%v\", ")
		strings.write_string(&sb, replace_ctx(t.expr))
		strings.write_string(&sb, "))\n}\n\n")
	}

	strings.write_string(&sb, "hydrate_")
	strings.write_string(&sb, opts.component_name)
	strings.write_string(&sb, " :: proc(root: dom.DOM_Node, ctx: ^State) {\n")
	strings.write_string(&sb, "\t_ = ctx\n")

	for t, i in texts {
		node_var := fmt.tprintf("_n%d", i)
		strings.write_byte(&sb, '\t')
		strings.write_string(&sb, "{\n")
		emit_path_walk(&sb, node_var, "root", t.path)
		strings.write_string(&sb, "\t\t_ = hg.create_effect(")
		strings.write_string(&sb, fmt.tprintf("_Bind_%d", i))
		strings.write_string(&sb, "{ctx = ctx, node = ")
		strings.write_string(&sb, node_var)
		strings.write_string(&sb, "}, ")
		strings.write_string(&sb, fmt.tprintf("_bind_%d_run", i))
		strings.write_string(&sb, ")\n")
		strings.write_string(&sb, "\t}\n")
	}

	for a, i in attrs {
		node_var := fmt.tprintf("_a%d", i)
		strings.write_byte(&sb, '\t')
		strings.write_string(&sb, "{\n")
		emit_path_walk(&sb, node_var, "root", a.path)
		strings.write_string(&sb, "\t\t_ = hg.create_effect(")
		strings.write_string(&sb, fmt.tprintf("_Attr_%d", i))
		strings.write_string(&sb, "{ctx = ctx, node = ")
		strings.write_string(&sb, node_var)
		strings.write_string(&sb, "}, ")
		strings.write_string(&sb, fmt.tprintf("_attr_%d_run", i))
		strings.write_string(&sb, ")\n")
		strings.write_string(&sb, "\t}\n")
	}

	for e, i in events {
		node_var := fmt.tprintf("_e%d", i)
		strings.write_byte(&sb, '\t')
		strings.write_string(&sb, "{\n")
		emit_path_walk(&sb, node_var, "root", e.path)
		strings.write_string(&sb, "\t\tdom.on_event(")
		strings.write_string(&sb, node_var)
		strings.write_string(&sb, ", ")
		write_odin_string(&sb, e.event)
		strings.write_string(&sb, ", proc(data: rawptr) { ")
		strings.write_string(&sb, e.handler)
		strings.write_string(&sb, "(cast(^State)data) }, rawptr(ctx))\n")
		strings.write_string(&sb, "\t}\n")
	}

	strings.write_string(&sb, "}\n")
	return strings.to_string(sb)
}

// Compile one SFC source string into generated files. Caller owns `files[i].content`.
compile :: proc(source: string, opts: Compile_Options) -> (files: []Generated_File, err: string) {
	if !is_ident(opts.component_name) do return nil, "invalid component name"
	if !is_ident(opts.file_stem) do return nil, "invalid file stem"
	if !is_ident(opts.package_name) do return nil, "invalid package name"
	if len(opts.core_import) == 0 || len(opts.dom_import) == 0 {
		return nil, "core_import and dom_import are required"
	}

	comp, serr := split_component(source)
	if len(serr) > 0 do return nil, serr

	root, terr := parse_template(comp.template)
	if len(terr) > 0 do return nil, terr
	defer destroy_tree(root)

	texts := make([dynamic]Text_Binding)
	events := make([dynamic]Event_Binding)
	attrs := make([dynamic]Attr_Binding)
	path := make([dynamic]int)
	append(&path, 0) // the template root is the first child of <huginn-island>
	collect_bindings(root, &path, &texts, &events, &attrs)
	delete(path)

	out := make([]Generated_File, 3)
	out[0] = Generated_File{
		name    = strings.concatenate([]string{opts.file_stem, "_script.gen.odin"}),
		content = gen_script_file(comp, opts),
	}
	out[1] = Generated_File{
		name    = strings.concatenate([]string{opts.file_stem, "_ssr.gen.odin"}),
		content = gen_ssr_file(comp, root, texts[:], attrs[:], opts),
	}
	out[2] = Generated_File{
		name    = strings.concatenate([]string{opts.file_stem, "_hydrate.gen.odin"}),
		content = gen_hydrate_file(comp, texts[:], events[:], attrs[:], opts),
	}

	for t in texts do delete(t.path)
	for e in events do delete(e.path)
	for a in attrs do delete(a.path)
	delete(texts)
	delete(events)
	delete(attrs)
	return out, ""
}
