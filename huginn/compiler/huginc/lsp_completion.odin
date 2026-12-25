package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import sfc "../sfc"

Component_Info :: struct {
	tag:   string,
	props: []string,
	slots: []string,
}

component_tag_name :: proc(stem: string) -> string {
	clean := strings.trim_left(stem, "_")
	if len(clean) == 0 do return ""
	b := strings.builder_make()
	upper_next := true
	for i in 0..<len(clean) {
		c := clean[i]
		if c == '_' || c == '-' {
			upper_next = true
			continue
		}
		if upper_next && c >= 'a' && c <= 'z' do c = c - 'a' + 'A'
		upper_next = false
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

collect_slot_names :: proc(source: string) -> []string {
	out := make([dynamic]string, 0, 4)
	i := 0
	for i < len(source) {
		rel := strings.index(source[i:], "<slot")
		if rel < 0 do break
		pos := i + rel
		after := pos + len("<slot")
		if after < len(source) {
			c := source[after]
			if !(c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '>' || c == '/') {
				i = after
				continue
			}
		}
		gt_rel := strings.index(source[after:], ">")
		if gt_rel < 0 do break
		tag := source[pos:after + gt_rel]
		if nidx := strings.index(tag, "name="); nidx >= 0 {
			q := nidx + len("name=")
			for q < len(tag) && (tag[q] == ' ' || tag[q] == '\t') do q += 1
			if q < len(tag) && (tag[q] == '"' || tag[q] == '\'') {
				quote := tag[q]
				vstart := q + 1
				vend := vstart
				for vend < len(tag) && tag[vend] != quote do vend += 1
				name := tag[vstart:vend]
				if len(name) > 0 {
					dup := false
					for x in out do if x == name { dup = true; break }
					if !dup do append(&out, name)
				}
			}
		}
		i = after + gt_rel + 1
	}
	return out[:]
}

collect_component_dir :: proc(dir: string, out: ^map[string]^Component_Info) {
	if len(dir) == 0 || !os.exists(dir) do return
	entries, derr := os.read_all_directory_by_path(dir, context.allocator)
	if derr != nil do return
	defer os.file_info_slice_delete(entries, context.allocator)
	for e in entries {
		if e.type == .Directory {
			sub := strings.concatenate([]string{dir, "/", e.name}, context.allocator)
			collect_component_dir(sub, out)
			delete(sub)
			continue
		}
		if !strings.has_suffix(e.name, ".hg") do continue
		stem := e.name[:len(e.name) - 3]
		if stem == "layout" || stem == "error" || stem == "index" do continue
		tag := component_tag_name(stem)
		if len(tag) == 0 do continue
		full := strings.concatenate([]string{dir, "/", e.name}, context.allocator)
		data, rerr := os.read_entire_file(full, context.allocator)
		delete(full)
		if rerr != nil do continue
		source := string(data)
		info := new(Component_Info)
		info.tag = tag
		info.props = props_field_names(source)
		info.slots = collect_slot_names(source)
		out^[tag] = info
	}
}

lsp_ensure_components :: proc(state: ^LSP_State) {
	if state.components_loaded do return
	state.components_loaded = true
	if state.components == nil do state.components = make(map[string]^Component_Info)
	if len(state.cfg.src) > 0 do collect_component_dir(path_under(state.cfg.dir, state.cfg.src), &state.components)
	if len(state.cfg.component_paths) > 0 {
		for rel in strings.split(state.cfg.component_paths, ",", context.temp_allocator) {
			r := strings.trim_space(rel)
			if len(r) == 0 do continue
			collect_component_dir(path_under(state.cfg.dir, r), &state.components)
		}
	}
}

lsp_component_info :: proc(state: ^LSP_State, tag: string) -> ^Component_Info {
	lsp_ensure_components(state)
	return state.components[tag]
}

enclosing_component_tag :: proc(state: ^LSP_State, source: string, offset: int) -> ^Component_Info {
	lsp_ensure_components(state)
	if len(state.components) == 0 do return nil
	start := strings.index(source, "<template")
	if start < 0 do start = 0
	limit := offset
	if limit > len(source) do limit = len(source)
	stack: [dynamic]string
	i := start
	for i < limit {
		rel := strings.index(source[i:limit], "<")
		if rel < 0 do break
		pos := i + rel
		gt_rel := strings.index(source[pos:limit], ">")
		if gt_rel < 0 do break
		end := pos + gt_rel
		region := source[pos + 1:end]
		trimmed := strings.trim_space(region)
		if len(trimmed) == 0 || trimmed[0] == '!' {
			i = end + 1
			continue
		}
		if trimmed[0] == '/' {
			name_end := 1
			for name_end < len(trimmed) && (is_ident_byte(trimmed[name_end]) || trimmed[name_end] == '-') do name_end += 1
			name := trimmed[1:name_end]
			for len(stack) > 0 {
				top := stack[len(stack) - 1]
				resize(&stack, len(stack) - 1)
				if top == name do break
			}
			i = end + 1
			continue
		}
		name_end := 0
		for name_end < len(trimmed) && (is_ident_byte(trimmed[name_end]) || trimmed[name_end] == '-' || trimmed[name_end] == ':' || trimmed[name_end] == '.') do name_end += 1
		name := trimmed[:name_end]
		self_closing := len(trimmed) > 0 && trimmed[len(trimmed) - 1] == '/'
		if len(name) > 0 && !self_closing do append(&stack, name)
		i = end + 1
	}
	for idx := len(stack) - 1; idx >= 0; idx -= 1 {
		if info := state.components[stack[idx]]; info != nil do return info
	}
	return nil
}

slot_value_prefix :: proc(prefix: string, last_lt: int) -> (typed: string, col_start: int, ok: bool) {
	if last_lt < 0 || last_lt >= len(prefix) do return "", 0, false
	tag_body := prefix[last_lt + 1:]
	rel := last_index_substring(tag_body, "slot=")
	if rel < 0 do return "", 0, false
	qpos := rel + len("slot=")
	for qpos < len(tag_body) && (tag_body[qpos] == ' ' || tag_body[qpos] == '\t') do qpos += 1
	if qpos >= len(tag_body) || (tag_body[qpos] != '"' && tag_body[qpos] != '\'') do return "", 0, false
	quote := tag_body[qpos]
	val_start := qpos + 1
	val := tag_body[val_start:]
	for i in 0..<len(val) {
		if val[i] == quote do return "", 0, false
	}
	abs_start := last_lt + 1 + val_start
	_ = quote
	return val, abs_start, true
}

script_prefix_fields :: proc(doc: ^LSP_Doc, line, character: int, prefix: string) -> (fields: []string, prefix_text: string, start_col: int, ok: bool) {
	last_props := last_index_substring(prefix, "props.")
	last_ctx := last_index_substring(prefix, "ctx.")
	use_props := last_props >= 0
	pos := last_props
	plen := len("props.")
	type_name := "Props"
	if last_ctx > last_props {
		use_props = false
		pos = last_ctx
		plen = len("ctx.")
		type_name = "State"
	}
	_ = use_props
	if pos < 0 do return nil, "", 0, false
	typed := prefix[pos + plen:]
	for i in 0..<len(typed) {
		if !is_ident_byte(typed[i]) do return nil, "", 0, false
	}
	fields = struct_field_names(doc.source, type_name)
	prefix_text = prefix[pos:pos + plen]
	return fields, prefix_text, pos, true
}

script_completions :: proc(doc: ^LSP_Doc, line, character: int) -> (items: [dynamic]json.Value, handled: bool) {
	items = make([dynamic]json.Value, 0, 8)
	if doc == nil do return items, false
	prefix, _ := doc_line_prefix(doc.source, line, character)
	fields, prefix_text, start_col, ok := script_prefix_fields(doc, line, character, prefix)
	if !ok do return items, false
	typed := prefix[start_col + len(prefix_text):]
	for field in fields {
		if len(typed) > 0 && !strings.has_prefix(field, typed) do continue
		label := strings.concatenate([]string{prefix_text, field})
		detail := prefix_text == "props." ? "Props field" : "State field"
		append(&items, lsp_completion_item_edit(label, 5, detail, label, line, start_col, character))
	}
	return items, true
}

collect_project_tags :: proc(state: ^LSP_State) -> []string {
	out := make([dynamic]string, 0, 12)
	add_dir :: proc(dir: string, out: ^[dynamic]string) {
		if len(dir) == 0 || !os.exists(dir) do return
		entries, derr := os.read_all_directory_by_path(dir, context.allocator)
		if derr != nil do return
		defer os.file_info_slice_delete(entries, context.allocator)
		for e in entries {
			if e.type == .Directory {
				sub := strings.concatenate([]string{dir, "/", e.name}, context.allocator)
				add_dir(sub, out)
				delete(sub)
				continue
			}
			if !strings.has_suffix(e.name, ".hg") do continue
			name := e.name[:len(e.name) - 3]
			if name == "layout" || name == "error" || name == "index" do continue
			clean := strings.trim_left(name, "_")
			if len(clean) == 0 do continue
			cc := strings.builder_make()
			upper_next := true
			for i in 0..<len(clean) {
				c := clean[i]
				if c == '_' || c == '-' || c == '/' {
					upper_next = true
					continue
				}
				if upper_next && c >= 'a' && c <= 'z' do c = c - 'a' + 'A'
				upper_next = false
				strings.write_byte(&cc, c)
			}
			tag := strings.to_string(cc)
			dup := false
			for x in out^ do if x == tag { dup = true; break }
			if !dup do append(out, tag)
		}
	}
	add_dir(path_under(state.cfg.dir, state.cfg.src), &out)
	if len(state.cfg.component_paths) > 0 {
		for rel in strings.split(state.cfg.component_paths, ",", context.temp_allocator) {
			r := strings.trim_space(rel)
			if len(r) == 0 do continue
			add_dir(path_under(state.cfg.dir, r), &out)
		}
	}
	return out[:]
}

html_tag_names := []string{
	"div", "span", "p", "h1", "h2", "h3", "h4", "a", "img", "button", "form", "input",
	"textarea", "select", "label", "section", "article", "header", "footer", "main",
	"nav", "aside", "ul", "ol", "li", "strong", "em", "code", "pre", "blockquote",
	"figure", "figcaption", "hr", "br", "table", "thead", "tbody", "tr", "td", "th",
	"slot", "huginn-raw", "video", "audio", "source",
}

template_completions :: proc(state: ^LSP_State, doc: ^LSP_Doc, line, character: int) -> [dynamic]json.Value {
	items := make([dynamic]json.Value, 0, 32)
	if doc == nil do return items
	prefix, line_start := doc_line_prefix(doc.source, line, character)
	if len(prefix) == 0 {
		append(&items, lsp_completion_item("{#if}", 14, "if block", "{#if cond}"))
		append(&items, lsp_completion_item("{#each}", 14, "each block", "{#each items as item}"))
		return items
	}
	// Determine the current token and context on this line.
	last_lt := strings.last_index_byte(prefix, '<')
	last_gt := strings.last_index_byte(prefix, '>')
	last_lbrace := strings.last_index_byte(prefix, '{')
	last_rbrace := strings.last_index_byte(prefix, '}')
	last_quote := strings.last_index_byte(prefix, '"')
	token_start := 0
	for i := len(prefix) - 1; i >= 0; i -= 1 {
		c := prefix[i]
		if c == ' ' || c == '\t' || c == '<' || c == '>' || c == '{' || c == '}' || c == '"' || c == '=' || c == ':' || c == '/' || c == '@' || c == '(' || c == ',' {
			token_start = i + 1
			break
		}
	}
	token := prefix[token_start:]
	tok_lower := strings.to_lower(token, context.temp_allocator)
	matches_token :: proc(label, tok_lower: string) -> bool {
		if len(tok_lower) == 0 do return true
		return strings.contains(strings.to_lower(label, context.temp_allocator), tok_lower)
	}
	// Inside an unclosed { ... } expression or directive.
	if last_lbrace >= 0 && last_lbrace > last_rbrace && last_lbrace > last_gt {
		brace_part := prefix[last_lbrace+1:]
		_ = brace_part
		if strings.has_prefix(prefix[last_lbrace:], "{/") {
			closers := [4]string{"if}", "each}", "await}", "slot}"}
			for d in closers {
				lbl := fmt.aprintf("{/%s", d)
				if matches_token(lbl, tok_lower) do append(&items, lsp_completion_item(lbl, 14))
			}
			return items
		}
		if strings.has_prefix(prefix[last_lbrace:], "{:") {
			branches := [4]string{":else}", ":else if cond}", ":then}", ":catch err}"}
			for d in branches {
				lbl := fmt.aprintf("{%s", d)
				if matches_token(lbl, tok_lower) do append(&items, lsp_completion_item(lbl, 14))
			}
			return items
		}
		if strings.has_prefix(prefix[last_lbrace:], "{@") {
			if matches_token("{@html}", tok_lower) do append(&items, lsp_completion_item("{@html}", 14, "raw HTML", "{@html expr}"))
			return items
		}
		if strings.has_prefix(prefix[last_lbrace:], "{#") {
			def_labels := [3]string{"{#if}", "{#each}", "{#await}"}
			def_inserts := [3]string{"{#if cond}", "{#each items as item}", "{#await promise}"}
			for i in 0..<3 {
				if matches_token(def_labels[i], tok_lower) do append(&items, lsp_completion_item(def_labels[i], 14, "directive", def_inserts[i]))
			}
			return items
		}
		// ctx expression completions.
		for field in state_field_names(doc.source) {
			lbl := fmt.aprintf("ctx.%s", field)
			if matches_token(lbl, tok_lower) do append(&items, lsp_completion_item(lbl, 5, "state field"))
		}
		if matches_token("{#if}", tok_lower) do append(&items, lsp_completion_item("{#if}", 14, "directive", "{#if cond}"))
		if matches_token("{#each}", tok_lower) do append(&items, lsp_completion_item("{#each}", 14, "directive", "{#each items as item}"))
		if matches_token("{@html}", tok_lower) do append(&items, lsp_completion_item("{@html}", 14, "raw html", "{@html expr}"))
		return items
	}
	// Inside an HTML tag (after < but before >).
	if last_lt > last_gt {
		tag_body := prefix[last_lt+1:]
		// Closing tag or just '<'
		if strings.has_prefix(tag_body, "/") {
			return items
		}
		has_space := false
		for i in 0..<len(tag_body) do if tag_body[i] == ' ' || tag_body[i] == '\t' || tag_body[i] == '\n' do has_space = true
		if !has_space {
			// Tag name completion (prefix token includes after <)
			for tag in html_tag_names {
				if matches_token(tag, tok_lower) do append(&items, lsp_completion_item(tag, 7, "HTML tag"))
			}
			for tag in collect_project_tags(state) {
				if matches_token(tag, tok_lower) do append(&items, lsp_completion_item(tag, 7, "component"))
			}
			// Also allow directives right after <
			return items
		}
		tag_end := 0
		for tag_end < len(tag_body) && tag_body[tag_end] != ' ' && tag_body[tag_end] != '\t' && tag_body[tag_end] != '\n' && tag_body[tag_end] != '\r' && tag_body[tag_end] != '/' do tag_end += 1
		open_tag := tag_body[:tag_end]
		// Named slot values: `slot="..."` inside the body of a child component.
		if slot_typed, slot_start, slot_ok := slot_value_prefix(prefix, last_lt); slot_ok {
			offset := line_start + character
			if comp := enclosing_component_tag(state, doc.source, offset); comp != nil {
				slot_tok := strings.to_lower(slot_typed, context.temp_allocator)
				for slot in comp.slots {
					if len(slot_tok) == 0 || strings.has_prefix(strings.to_lower(slot, context.temp_allocator), slot_tok) {
						append(&items, lsp_completion_item_edit(slot, 12, "slot", slot, line, slot_start, character))
					}
				}
			}
			return items
		}
		// Component props: suggest Props fields declared by the referenced child.
		comp_info := lsp_component_info(state, open_tag)
		added_props := make([dynamic]string, 0, 8)
		if comp_info != nil {
			for prop in comp_info.props {
				if matches_token(prop, tok_lower) {
					append(&items, lsp_completion_item(prop, 10, "component prop"))
					append(&added_props, prop)
				}
			}
		}
		// Attribute completion. Detect a `bind:` attribute token (including the
		// colon, which the generic token scan above treats as a delimiter) and
		// offer only the supported binding targets with a text edit replacing the
		// whole token so editors never duplicate the `bind:` prefix.
		attr_start := len(prefix)
		for attr_start > last_lt + 1 {
			c := prefix[attr_start - 1]
			if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '<' || c == '>' || c == '{' || c == '}' do break
			attr_start -= 1
		}
		attr_text := prefix[attr_start:]
		attr_lower := strings.to_lower(attr_text, context.temp_allocator)
		if strings.has_prefix(attr_lower, "bind:") {
			typed := attr_lower[5:]
			bindings := [2]string{"value", "checked"}
			for b in bindings {
				if len(typed) == 0 || strings.has_prefix(b, typed) {
					label := strings.concatenate([]string{"bind:", b}, context.temp_allocator)
					append(&items, lsp_completion_item_edit(label, 10, "two-way binding", label, line, attr_start, len(prefix)))
				}
			}
			return items
		}
		attrs := []string{"class", "id", "href", "src", "alt", "title", "name", "value", "placeholder", "type", "disabled", "checked", "required", "aria-label", "data-", "bind:value", "bind:checked", "@click", "@input", "@submit", "@change", "slot"}
		for a in attrs {
			dup := false
			for p in added_props do if p == a { dup = true; break }
			if dup do continue
			if matches_token(a, tok_lower) do append(&items, lsp_completion_item(a, 10, "attribute"))
		}
		return items
	}
	// Outside tag/braces: suggestions for starting an expression or tag.
	if matches_token("<", tok_lower) do append(&items, lsp_completion_item("<", 14, "element", "<"))
	append(&items, lsp_completion_item("{#if}", 14, "if block", "{#if cond}"))
	append(&items, lsp_completion_item("{#each}", 14, "each block", "{#each items as item}"))
	append(&items, lsp_completion_item("{#await}", 14, "await block", "{#await promise}"))
	return items
}


collect_template_diagnostics :: proc(doc: ^LSP_Doc) -> [dynamic]json.Value {
	diags := make([dynamic]json.Value)
	if doc == nil do return diags
	// Template tag/directive parse diagnostics via SFC parser.
	comp, serr := sfc.split_component(doc.source)
	if len(serr) > 0 do return diags
	root, terr := sfc.parse_template(comp.template)
	if root != nil do sfc.destroy_tree(root)
	if len(terr) > 0 {
		line := 0
		if idx := strings.index(doc.source, "<template"); idx >= 0 do line = count_newlines_str(doc.source[:idx])
		append(&diags, make_lsp_diagnostic(line, 0, 1, terr, "huginn"))
	}
	// Check unsupported bind: attributes and unknown {#directive} names.
	raw, content_start, has_script := script_bounds(doc.source)
	scan := doc.source
	base_line := 0
	if has_script {
		// Start scanning after the script close.
		close_idx := strings.index(doc.source, "</script>")
		if close_idx >= 0 {
			base_line = count_newlines_str(doc.source[:close_idx])
			scan = doc.source[close_idx + len("</script>"):]
		}
	}
	_ = raw
	_ = content_start
	line_no := base_line
	i := 0
	for i < len(scan) {
		c := scan[i]
		if c == '\n' { line_no += 1; i += 1; continue }
		if c == 'b' && (i == 0 || !is_ident_byte(scan[i-1])) && i + 5 <= len(scan) && scan[i:i+5] == "bind:" {
			j := i + 5
			name_start := j
			for j < len(scan) && (is_ident_byte(scan[j]) || scan[j] == '-') do j += 1
			attr := scan[name_start:j]
			if len(attr) > 0 && attr != "value" && attr != "checked" {
				append(&diags, make_lsp_diagnostic(line_no, i, 2, fmt.aprintf("unsupported binding: bind:%s", attr), "huginn"))
			}
			i = j
			continue
		}
		if c == '{' && i + 1 < len(scan) && scan[i+1] == '#' {
			j := i + 2
			name_start := j
			for j < len(scan) && is_ident_byte(scan[j]) do j += 1
			name := scan[name_start:j]
			if len(name) > 0 && name != "if" && name != "each" && name != "await" {
				append(&diags, make_lsp_diagnostic(line_no, i, 1, fmt.aprintf("unknown template block: {#%s}", name), "huginn"))
			}
			i = j
			continue
		}
		i += 1
	}
	return diags
}

is_ident_byte :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

// ---------------------------------------------------------------------------
// Diagnostics (fallback local checks + OLS mapping)
// ---------------------------------------------------------------------------

make_lsp_position :: proc(line, character: int) -> json.Value {
	o := make(json.Object, 2)
	o["line"] = json.Integer(line)
	o["character"] = json.Integer(character)
	return json.Value(o)
}

make_lsp_range :: proc(sl, sc, el, ec: int) -> json.Value {
	o := make(json.Object, 2)
	o["start"] = make_lsp_position(sl, sc)
	o["end"] = make_lsp_position(el, ec)
	return json.Value(o)
}

make_lsp_diagnostic :: proc(line, col: int, severity: int, message, source: string) -> json.Value {
	o := make(json.Object, 5)
	o["range"] = make_lsp_range(line, col, line, col + 1)
	o["severity"] = json.Integer(severity)
	o["source"] = json.String(source)
	o["message"] = json.String(strings.clone(message, context.allocator))
	return json.Value(o)
}

publish_diagnostics :: proc(uri: string, diags: []json.Value) {
	msg := make(json.Object, 3)
	msg["jsonrpc"] = json.String("2.0")
	msg["method"] = json.String("textDocument/publishDiagnostics")
	params := make(json.Object, 2)
	params["uri"] = json.String(uri)
	arr := make([dynamic]json.Value, len(diags))
	for d, i in diags do arr[i] = d
	params["diagnostics"] = json.Value(json.Array(arr))
	msg["params"] = params
	s := lsp_json_object_string(msg)
	if len(s) > 0 do lsp_send_client(s)
}

lsp_parse_odin_output :: proc(doc: ^LSP_Doc, output: string, diags: ^[dynamic]json.Value) {
	lines, _ := strings.split_lines(output)
	for line in lines {
		lp := strings.index_byte(line, '(')
		if lp <= 0 do continue
		path_part := line[:lp]
		if path_part != doc.virtual_path && !strings.has_suffix(path_part, "/script.odin") do continue
		rest := line[lp + 1:]
		colon := strings.index_byte(rest, ':')
		if colon <= 0 do continue
		line_num := parse_unsigned_int(rest[:colon])
		if line_num <= 0 do continue
		after_colon := rest[colon + 1:]
		rparen := strings.index_byte(after_colon, ')')
		if rparen <= 0 do continue
		col_num := parse_unsigned_int(after_colon[:rparen])
		if col_num <= 0 do continue
		tail := strings.trim_left_space(after_colon[rparen + 1:])
		severity := 1
		message := ""
		if strings.has_prefix(tail, "Error:") {
			message = strings.trim_space(tail[len("Error:"):])
		} else if strings.has_prefix(tail, "Warning:") {
			severity = 2
			message = strings.trim_space(tail[len("Warning:"):])
		} else {
			continue
		}
		virt_line := line_num - 1
		orig_line := doc.content_start_line
		if virt_line >= doc.prelude_lines {
			orig_line = doc.content_start_line + (virt_line - doc.prelude_lines)
		}
		total_lines := count_newlines_str(doc.source)
		if orig_line < 0 do orig_line = 0
		if orig_line > total_lines do orig_line = total_lines
		col := col_num - 1
		if col < 0 do col = 0
		append(diags, make_lsp_diagnostic(orig_line, col, severity, message, "odin"))
	}
}

collect_local_diagnostics :: proc(state: ^LSP_State, doc: ^LSP_Doc) -> [dynamic]json.Value {
	diags := collect_template_diagnostics(doc)
	comp, serr := sfc.split_component(doc.source)
	if len(serr) > 0 {
		append(&diags, make_lsp_diagnostic(0, 0, 1, serr, "huginn"))
		return diags
	}
	_ = comp
	if !state.has_backend && doc.has_script {
		cmd := make([dynamic]string, context.allocator)
		defer delete(cmd)
		append(&cmd, "odin", "check", doc.virtual_path, "-file", "-no-entry-point")
		append(&cmd, fmt.aprintf("-collection:%s=%s", state.cfg.collection, state.sdk))
		desc := os.Process_Desc{command = cmd[:], working_dir = state.cfg.dir}
		_, stdout, stderr, perr := os.process_exec(desc, context.allocator)
		if perr == nil {
			output := strings.concatenate([]string{string(stdout), "\n", string(stderr)}, context.allocator)
			lsp_parse_odin_output(doc, output, &diags)
			delete(output)
		}
		delete(stdout)
		delete(stderr)
	}
	return diags
}

publish_local_diagnostics :: proc(state: ^LSP_State, doc: ^LSP_Doc) {
	diags := collect_local_diagnostics(state, doc)
	defer delete(diags)
	strs := make([dynamic]json.Value, len(diags), context.allocator)
	for d, i in diags do strs[i] = d
	publish_diagnostics(doc.original_uri, strs[:])
	delete(strs)
}

// ---------------------------------------------------------------------------
// JSON result/position rewriting (virtual coordinates -> .hg coordinates)
// ---------------------------------------------------------------------------
