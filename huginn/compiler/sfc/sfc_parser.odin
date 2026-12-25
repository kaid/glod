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
