#+build !js
package app

import "core:fmt"
import "core:strconv"
import "core:strings"

// ---------------------------------------------------------------------------
// Minimal Value tree + read-only expression evaluator for Template-Only HG.
// ---------------------------------------------------------------------------

Value_Kind :: enum u8 { Null, String, Bool, Int, List, Object }

Value :: struct {
	kind: Value_Kind,
	str:  string,
	b:    bool,
	i:    i64,
	list: []Value,
	obj:  map[string]Value,
}

Pair :: struct {
	key: string,
	val: Value,
}

v_null :: proc() -> Value { return Value{kind = .Null} }
v_str :: proc(s: string) -> Value { return Value{kind = .String, str = s} }
v_bool :: proc(b: bool) -> Value { return Value{kind = .Bool, b = b} }
v_int :: proc(i: i64) -> Value { return Value{kind = .Int, i = i} }
v_list :: proc(items: []Value) -> Value { return Value{kind = .List, list = items} }
v_obj :: proc(pairs: ..Pair) -> Value {
	m := make(map[string]Value)
	for p in pairs do m[p.key] = p.val
	return Value{kind = .Object, obj = m}
}

obj_put :: proc(o: ^Value, key: string, val: Value) {
	if o == nil || o.kind != .Object do return
	o.obj[key] = val
}

value_truthy :: proc(v: Value) -> bool {
	switch v.kind {
	case .Null: return false
	case .String: return len(v.str) > 0
	case .Bool: return v.b
	case .Int: return v.i != 0
	case .List: return len(v.list) > 0
	case .Object: return len(v.obj) > 0
	}
	return false
}

value_to_string :: proc(v: Value) -> string {
	switch v.kind {
	case .String: return v.str
	case .Bool: return v.b ? "true" : "false"
	case .Int: return fmt.aprintf("%d", v.i)
	case .Null: return ""
	case .List: return ""
	case .Object: return ""
	}
	return ""
}

value_len :: proc(v: Value) -> i64 {
	switch v.kind {
	case .String: return i64(len(v.str))
	case .List: return i64(len(v.list))
	case .Object: return i64(len(v.obj))
	case .Null, .Bool, .Int: return 0
	}
	return 0
}

Render_Scope :: struct {
	prev: ^Render_Scope,
	vars: map[string]Value,
}

scope_lookup :: proc(scope: ^Render_Scope, root: Value, name: string) -> (Value, bool) {
	for s := scope; s != nil; s = s.prev {
		if v, ok := s.vars[name]; ok do return v, true
	}
	if root.kind == .Object {
		if v, ok := root.obj[name]; ok do return v, true
	}
	return v_null(), false
}

Expr_Parser :: struct {
	src:   string,
	pos:   int,
	root:  Value,
	scope: ^Render_Scope,
	err:   string,
}

ep_skip :: proc(p: ^Expr_Parser) {
	for p.pos < len(p.src) && (p.src[p.pos] == ' ' || p.src[p.pos] == '\t' || p.src[p.pos] == '\n' || p.src[p.pos] == '\r') do p.pos += 1
}

ep_match_str :: proc(p: ^Expr_Parser, lit: string) -> bool {
	ep_skip(p)
	if strings.has_prefix(p.src[p.pos:], lit) {
		p.pos += len(lit)
		return true
	}
	return false
}

ep_match_word :: proc(p: ^Expr_Parser, word: string) -> bool {
	ep_skip(p)
	if !strings.has_prefix(p.src[p.pos:], word) do return false
	end := p.pos + len(word)
	if end < len(p.src) {
		c := p.src[end]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' do return false
	}
	p.pos = end
	return true
}

ep_parse_expr :: proc(p: ^Expr_Parser) -> Value {
	v := ep_parse_or(p)
	ep_skip(p)
	if p.pos < len(p.src) && p.src[p.pos] == '?' {
		p.pos += 1
		a := ep_parse_expr(p)
		ep_skip(p)
		if p.pos < len(p.src) && p.src[p.pos] == ':' {
			p.pos += 1
			b := ep_parse_expr(p)
			if value_truthy(v) do return a
			return b
		}
		return a
	}
	return v
}

ep_parse_or :: proc(p: ^Expr_Parser) -> Value {
	left := ep_parse_and(p)
	for {
		ep_skip(p)
		if ep_match_word(p, "or") || ep_match_str(p, "||") {
			right := ep_parse_and(p)
			left = v_bool(value_truthy(left) || value_truthy(right))
		} else {
			break
		}
	}
	return left
}

ep_parse_and :: proc(p: ^Expr_Parser) -> Value {
	left := ep_parse_not(p)
	for {
		ep_skip(p)
		if ep_match_word(p, "and") || ep_match_str(p, "&&") {
			right := ep_parse_not(p)
			left = v_bool(value_truthy(left) && value_truthy(right))
		} else {
			break
		}
	}
	return left
}

ep_parse_not :: proc(p: ^Expr_Parser) -> Value {
	ep_skip(p)
	if ep_match_word(p, "not") || (p.pos < len(p.src) && p.src[p.pos] == '!' && !(p.pos + 1 < len(p.src) && p.src[p.pos + 1] == '=')) {
		if p.pos < len(p.src) && p.src[p.pos] == '!' do p.pos += 1
		v := ep_parse_not(p)
		return v_bool(!value_truthy(v))
	}
	return ep_parse_cmp(p)
}

ep_compare :: proc(op: string, a, b: Value) -> bool {
	if op == "==" || op == "!=" {
		eq := false
		if a.kind == b.kind {
			switch a.kind {
			case .String: eq = a.str == b.str
			case .Bool: eq = a.b == b.b
			case .Int: eq = a.i == b.i
			case .Null: eq = true
			case .List: eq = len(a.list) == len(b.list)
			case .Object: eq = len(a.obj) == len(b.obj)
			}
		}
		return op == "==" ? eq : !eq
	}
	if a.kind == .Int && b.kind == .Int {
		switch op {
		case ">": return a.i > b.i
		case ">=": return a.i >= b.i
		case "<": return a.i < b.i
		case "<=": return a.i <= b.i
		}
	}
	if a.kind == .String && b.kind == .String {
		switch op {
		case ">": return a.str > b.str
		case ">=": return a.str >= b.str
		case "<": return a.str < b.str
		case "<=": return a.str <= b.str
		}
	}
	return false
}

ep_parse_add :: proc(p: ^Expr_Parser) -> Value {
	left := ep_parse_primary(p)
	for {
		ep_skip(p)
		if p.pos < len(p.src) && p.src[p.pos] == '+' {
			p.pos += 1
			right := ep_parse_primary(p)
			if left.kind == .String || right.kind == .String {
				left = v_str(strings.concatenate([]string{value_to_string(left), value_to_string(right)}, context.allocator))
			} else if left.kind == .Int && right.kind == .Int {
				left = v_int(left.i + right.i)
			} else {
				left = v_str(strings.concatenate([]string{value_to_string(left), value_to_string(right)}, context.allocator))
			}
		} else {
			break
		}
	}
	return left
}

ep_parse_cmp :: proc(p: ^Expr_Parser) -> Value {
	left := ep_parse_add(p)
	ep_skip(p)
	op := ""
	if strings.has_prefix(p.src[p.pos:], ">=") || strings.has_prefix(p.src[p.pos:], "<=") || strings.has_prefix(p.src[p.pos:], "==") || strings.has_prefix(p.src[p.pos:], "!=") {
		op = p.src[p.pos:p.pos + 2]; p.pos += 2
	} else if p.pos < len(p.src) && (p.src[p.pos] == '>' || p.src[p.pos] == '<') {
		op = p.src[p.pos:p.pos + 1]; p.pos += 1
	}
	if len(op) == 0 do return left
	right := ep_parse_add(p)
	return v_bool(ep_compare(op, left, right))
}

ep_parse_string :: proc(p: ^Expr_Parser) -> string {
	quote := p.src[p.pos]
	p.pos += 1
	b := strings.builder_make()
	for p.pos < len(p.src) && p.src[p.pos] != quote {
		if p.src[p.pos] == '\\' && p.pos + 1 < len(p.src) {
			p.pos += 1
			switch p.src[p.pos] {
			case 'n': strings.write_byte(&b, '\n')
			case 't': strings.write_byte(&b, '\t')
			case: strings.write_byte(&b, p.src[p.pos])
			}
			p.pos += 1
			continue
		}
		strings.write_byte(&b, p.src[p.pos])
		p.pos += 1
	}
	if p.pos < len(p.src) do p.pos += 1
	return strings.to_string(b)
}

ep_parse_primary :: proc(p: ^Expr_Parser) -> Value {
	ep_skip(p)
	if p.pos >= len(p.src) do return v_null()
	c := p.src[p.pos]
	if c == '(' {
		p.pos += 1
		v := ep_parse_expr(p)
		ep_skip(p)
		if p.pos < len(p.src) && p.src[p.pos] == ')' do p.pos += 1
		return v
	}
	if c == '"' || c == '\'' do return v_str(ep_parse_string(p))
	if c >= '0' && c <= '9' {
		start := p.pos
		for p.pos < len(p.src) && p.src[p.pos] >= '0' && p.src[p.pos] <= '9' do p.pos += 1
		v, _ := strconv.parse_i64(p.src[start:p.pos])
		return v_int(v)
	}
	if ep_match_word(p, "true") do return v_bool(true)
	if ep_match_word(p, "false") do return v_bool(false)
	if ep_match_word(p, "null") do return v_null()
	ep_skip(p)
	_tr_save := p.pos
	if ep_match_word(p, "tr") {
		ep_skip(p)
		if p.pos < len(p.src) && p.src[p.pos] == '(' {
			p.pos += 1
			arg := ep_parse_expr(p)
			ep_skip(p)
			if p.pos < len(p.src) && p.src[p.pos] == ')' do p.pos += 1
			return v_str(tr(site_locale(), value_to_string(arg)))
		}
		p.pos = _tr_save
	}
	ep_skip(p)
	if ep_match_word(p, "len") {
		ep_skip(p)
		if p.pos < len(p.src) && p.src[p.pos] == '(' {
			p.pos += 1
			v := ep_parse_expr(p)
			ep_skip(p)
			if p.pos < len(p.src) && p.src[p.pos] == ')' do p.pos += 1
			return v_int(value_len(v))
		}
	}
	// Path: ident(.ident)*
	ep_skip(p)
	start := p.pos
	for p.pos < len(p.src) {
		ch := p.src[p.pos]
		if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '-' || ch == ':' {
			p.pos += 1
		} else if ch == '.' {
			p.pos += 1
		} else {
			break
		}
	}
	if p.pos == start do return v_null()
	path := p.src[start:p.pos]
	if strings.has_prefix(path, "ctx.") do path = path[4:]
	if path == "ctx" do return p.root
	parts := strings.split(path, ".", context.allocator)
	if len(parts) == 0 do return v_null()
	cur, ok := scope_lookup(p.scope, p.root, parts[0])
	if !ok do return v_null()
	for i in 1..<len(parts) {
		if cur.kind != .Object do return v_null()
		v, found := cur.obj[parts[i]]
		if !found do return v_null()
		cur = v
	}
	return cur
}

eval_expr_value :: proc(expr: string, root: Value, scope: ^Render_Scope) -> Value {
	p := Expr_Parser{src = strings.trim_space(expr), root = root, scope = scope}
	v := ep_parse_expr(&p)
	return v
}

html_escape_into :: proc(out: ^strings.Builder, s: string) {
	for i in 0..<len(s) {
		switch s[i] {
		case '&': strings.write_string(out, "&amp;")
		case '<': strings.write_string(out, "&lt;")
		case '>': strings.write_string(out, "&gt;")
		case '"': strings.write_string(out, "&quot;")
		case '\'': strings.write_string(out, "&#39;")
		case: strings.write_byte(out, s[i])
		}
	}
}

// ---------------------------------------------------------------------------
// Template-Only HG parser / renderer
// ---------------------------------------------------------------------------

Tmpl_Node_Kind :: enum u8 { Text, Expr, Raw, Slot, If, Unless, Each, Include }
Tmpl_Node :: struct {
	kind:          Tmpl_Node_Kind,
	text:          string,
	expr:          string,
	children:      []Tmpl_Node,
	else_children: []Tmpl_Node,
	var_name:      string,
	index_name:    string,
	name:          string,
}

Template_Style :: struct {
	name: string,
	css:  string,
}

Template_File :: struct {
	fragments: map[string]string,
	styles:    [dynamic]Template_Style,
	ok:        bool,
	err:       string,
}

parse_tag_attrs :: proc(tag_body: string) -> (name: string, attrs: map[string]string) {
	attrs = make(map[string]string)
	i := 0
	for i < len(tag_body) {
		for i < len(tag_body) && (tag_body[i] == ' ' || tag_body[i] == '\t' || tag_body[i] == '\n' || tag_body[i] == '\r' || tag_body[i] == '/') do i += 1
		if i >= len(tag_body) do break
		ks := i
		for i < len(tag_body) && tag_body[i] != '=' && tag_body[i] != ' ' && tag_body[i] != '\t' && tag_body[i] != '\n' && tag_body[i] != '\r' && tag_body[i] != '/' do i += 1
		key := tag_body[ks:i]
		for i < len(tag_body) && (tag_body[i] == ' ' || tag_body[i] == '\t') do i += 1
		val := ""
		if i < len(tag_body) && tag_body[i] == '=' {
			i += 1
			for i < len(tag_body) && (tag_body[i] == ' ' || tag_body[i] == '\t') do i += 1
			if i < len(tag_body) && (tag_body[i] == '"' || tag_body[i] == '\'') {
				q := tag_body[i]; i += 1
				vs := i
				for i < len(tag_body) && tag_body[i] != q do i += 1
				val = tag_body[vs:i]
				if i < len(tag_body) do i += 1
			} else {
				vs := i
				for i < len(tag_body) && tag_body[i] != ' ' && tag_body[i] != '\t' && tag_body[i] != '\n' && tag_body[i] != '\r' do i += 1
				val = tag_body[vs:i]
			}
		} else if i < len(tag_body) && tag_body[i] == '/' {
			i += 1
		}
		if len(key) > 0 do attrs[key] = val
	}
	if n, ok := attrs["name"]; ok do name = n
	return
}

parse_template_file :: proc(source: string) -> Template_File {
	res := Template_File{ok = true}
	res.fragments = make(map[string]string)
	i := 0
	n := len(source)
	for i < n {
		lt := strings.index_byte(source[i:], '<')
		if lt < 0 do break
		pos := i + lt
		rest := source[pos:]
		if strings.has_prefix(rest, "<script") || strings.has_prefix(rest, "<SCRIPT") {
			res.ok = false; res.err = "script blocks are not allowed in templates"; return res
		}
		if strings.has_prefix(rest, "<template") {
			gt := strings.index_byte(rest, '>')
			if gt < 0 { res.ok = false; res.err = "unterminated <template> tag"; return res }
			header := rest[len("<template"):gt]
			name, _ := parse_tag_attrs(header)
			name = strings.trim_space(name)
			if len(name) == 0 { res.ok = false; res.err = "<template> requires a name attribute"; return res }
			body_start := pos + gt + 1
			close_idx := strings.index(source[body_start:], "</template>")
			if close_idx < 0 { res.ok = false; res.err = fmt.aprintf("unterminated template fragment %q", name); return res }
			res.fragments[name] = strings.trim_space(source[body_start:body_start + close_idx])
			i = body_start + close_idx + len("</template>")
			continue
		}
		if strings.has_prefix(rest, "<style") {
			gt := strings.index_byte(rest, '>')
			if gt < 0 { res.ok = false; res.err = "unterminated <style> tag"; return res }
			header := rest[len("<style"):gt]
			name, _ := parse_tag_attrs(header)
			name = strings.trim_space(name)
			body_start := pos + gt + 1
			close_idx := strings.index(source[body_start:], "</style>")
			if close_idx < 0 { res.ok = false; res.err = "unterminated <style> block"; return res }
			append(&res.styles, Template_Style{name = name, css = strings.trim_space(source[body_start:body_start + close_idx])})
			i = body_start + close_idx + len("</style>")
			continue
		}
		i = pos + 1
	}
	return res
}

TMPL_Parser :: struct {
	src:   string,
	pos:   int,
	ok:    bool,
	err:   string,
}

tmpl_nodes_to_slice :: proc(list: ^[dynamic]Tmpl_Node) -> []Tmpl_Node {
	out := make([]Tmpl_Node, len(list^))
	copy(out, list[:])
	return out
}

tmpl_parse_block :: proc(p: ^TMPL_Parser, stop_tags: []string) -> (nodes: []Tmpl_Node, stop: string) {
	out := make([dynamic]Tmpl_Node)
	for p.pos < len(p.src) && p.ok {
		if p.src[p.pos] == '<' && strings.has_prefix(p.src[p.pos:], "<slot") {
			gt := strings.index_byte(p.src[p.pos:], '>')
			if gt >= 0 {
				tag := p.src[p.pos:p.pos + gt + 1]
				header := tag[len("<slot"):len(tag) - 1]
				sname, _ := parse_tag_attrs(header)
				if len(sname) == 0 do sname = "content"
				append(&out, Tmpl_Node{kind = .Slot, name = sname})
				p.pos += gt + 1
				continue
			}
		}
		if p.src[p.pos] != '{' {
			start := p.pos
			for p.pos < len(p.src) && p.src[p.pos] != '{' && !(p.src[p.pos] == '<' && strings.has_prefix(p.src[p.pos:], "<slot")) do p.pos += 1
			if p.pos > start do append(&out, Tmpl_Node{kind = .Text, text = p.src[start:p.pos]})
			continue
		}
		// Control or interpolation starting at '{'
		rest := p.src[p.pos:]
		if strings.has_prefix(rest, "{#if ") || strings.has_prefix(rest, "{#unless ") {
			unless := strings.has_prefix(rest, "{#unless ")
			close := tmpl_find_directive_end(p.src, p.pos)
			if close < 0 { p.ok = false; p.err = "unterminated if directive"; break }
			cond := strings.trim_space(p.src[p.pos + (unless ? len("{#unless ") : len("{#if ")):close])
			p.pos = close + 1
			then_nodes, term := tmpl_parse_block(p, []string{"{:else}", "{/if}"})
			else_nodes: []Tmpl_Node = nil
			if term == "{:else}" {
				p.pos += len("{:else}")
				else_nodes, term = tmpl_parse_block(p, []string{"{/if}"})
			}
			if term != "{/if}" { p.ok = false; p.err = "missing {/if}"; break }
			p.pos += len("{/if}")
			append(&out, Tmpl_Node{kind = unless ? .Unless : .If, expr = cond, children = then_nodes, else_children = else_nodes})
			continue
		}
		if strings.has_prefix(rest, "{#each ") {
			close := tmpl_find_directive_end(p.src, p.pos)
			if close < 0 { p.ok = false; p.err = "unterminated each directive"; break }
			header := strings.trim_space(p.src[p.pos + len("{#each "):close])
			as_idx := strings.index(header, " as ")
			if as_idx < 0 { p.ok = false; p.err = "each syntax: {#each expr as item}"; break }
			expr := strings.trim_space(header[:as_idx])
			rest_h := strings.trim_space(header[as_idx + 4:])
			var_name := rest_h
			index_name := ""
			// strip optional (key expr) suffix
			if lp := strings.index_byte(rest_h, '('); lp >= 0 do var_name = strings.trim_space(rest_h[:lp])
			if comma := strings.index_byte(var_name, ','); comma >= 0 {
				index_name = strings.trim_space(var_name[comma + 1:])
				var_name = strings.trim_space(var_name[:comma])
			}
			p.pos = close + 1
			body_nodes, term := tmpl_parse_block(p, []string{"{/each}"})
			if term != "{/each}" { p.ok = false; p.err = "missing {/each}"; break }
			p.pos += len("{/each}")
			append(&out, Tmpl_Node{kind = .Each, expr = expr, var_name = var_name, index_name = index_name, children = body_nodes})
			continue
		}
		if strings.has_prefix(rest, "{#include ") {
			close := tmpl_find_directive_end(p.src, p.pos)
			if close < 0 { p.ok = false; p.err = "unterminated include directive"; break }
			name := strings.trim_space(p.src[p.pos + len("{#include "):close])
			name = strings.trim(name, "\"'")
			p.pos = close + 1
			append(&out, Tmpl_Node{kind = .Include, name = name})
			continue
		}
		if strings.has_prefix(rest, "{@html ") {
			close := tmpl_find_directive_end(p.src, p.pos)
			if close < 0 { p.ok = false; p.err = "unterminated @html expression"; break }
			expr := strings.trim_space(p.src[p.pos + len("{@html "):close])
			p.pos = close + 1
			append(&out, Tmpl_Node{kind = .Raw, expr = expr})
			continue
		}
		if strings.has_prefix(rest, "{/") || strings.has_prefix(rest, "{:") {
			// terminator
			for st in stop_tags {
				if strings.has_prefix(rest, st) do return tmpl_nodes_to_slice(&out), st
			}
			p.ok = false; p.err = fmt.aprintf("unexpected directive %q", rest[:min(len(rest), 12)]); break
		}
		// plain interpolation
		close := tmpl_find_directive_end(p.src, p.pos)
		if close < 0 { p.ok = false; p.err = "unterminated expression"; break }
		expr := strings.trim_space(p.src[p.pos + 1:close])
		p.pos = close + 1
		if len(expr) > 0 do append(&out, Tmpl_Node{kind = .Expr, expr = expr})
	}
	return tmpl_nodes_to_slice(&out), ""
}

tmpl_find_directive_end :: proc(src: string, start: int) -> int {
	depth := 0
	in_str := byte(0)
	for i := start; i < len(src); i += 1 {
		c := src[i]
		if in_str != 0 {
			if c == '\\' { i += 1; continue }
			if c == in_str do in_str = 0
			continue
		}
		if c == '"' || c == '\'' { in_str = c; continue }
		if c == '{' do depth += 1
		else if c == '}' {
			if depth == 1 do return i
			if depth > 0 do depth -= 1
		}
	}
	return -1
}

Compiled_Template :: struct {
	fragments: map[string]string,
	styles:    []Template_Style,
	ok:        bool,
	err:       string,
}

compile_template_file :: proc(source: string) -> Compiled_Template {
	tf := parse_template_file(source)
	res := Compiled_Template{styles = tf.styles[:], ok = tf.ok, err = tf.err}
	if !tf.ok do return res
	res.fragments = tf.fragments
	// Validate each fragment parses cleanly.
	for name, body in tf.fragments {
		p := TMPL_Parser{src = body, ok = true}
		nodes, _ := tmpl_parse_block(&p, nil)
		_ = nodes
		if !p.ok {
			res.ok = false
			res.err = fmt.aprintf("template %q: %s", name, p.err)
			return res
		}
	}
	return res
}

Render_Context :: struct {
	root:      Value,
	fragments: map[string]string,
	slots:     map[string]string,
	errors:    [dynamic]string,
	depth:     int,
}

tmpl_render_fragment :: proc(name: string, rc: ^Render_Context, inner_slots: map[string]string, out: ^strings.Builder, scope: ^Render_Scope) -> bool {
	body, ok := rc.fragments[name]
	if !ok {
		append(&rc.errors, fmt.aprintf("missing template fragment %q", name))
		return false
	}
	if rc.depth > 24 {
		append(&rc.errors, "template include recursion limit")
		return false
	}
	rc.depth += 1
	defer rc.depth -= 1
	p := TMPL_Parser{src = body, ok = true}
	nodes, _ := tmpl_parse_block(&p, nil)
	if !p.ok {
		append(&rc.errors, fmt.aprintf("template %q: %s", name, p.err))
		return false
	}
	old_slots := rc.slots
	rc.slots = inner_slots
	defer rc.slots = old_slots
	tmpl_render_nodes(nodes, rc, out, scope)
	return true
}

tmpl_render_nodes :: proc(nodes: []Tmpl_Node, rc: ^Render_Context, out: ^strings.Builder, scope: ^Render_Scope) {
	for node in nodes {
		switch node.kind {
		case .Text:
			strings.write_string(out, node.text)
		case .Expr:
			v := eval_expr_value(node.expr, rc.root, scope)
			html_escape_into(out, value_to_string(v))
		case .Raw:
			v := eval_expr_value(node.expr, rc.root, scope)
			strings.write_string(out, value_to_string(v))
		case .Slot:
			if rc.slots != nil {
				if s, ok := rc.slots[node.name]; ok do strings.write_string(out, s)
			}
		case .If, .Unless:
			v := eval_expr_value(node.expr, rc.root, scope)
			truth := value_truthy(v)
			if node.kind == .Unless do truth = !truth
			if truth {
				tmpl_render_nodes(node.children, rc, out, scope)
			} else {
				tmpl_render_nodes(node.else_children, rc, out, scope)
			}
		case .Each:
			v := eval_expr_value(node.expr, rc.root, scope)
			if v.kind != .List do continue
			for item, idx in v.list {
				vars := make(map[string]Value)
				if len(node.var_name) > 0 do vars[node.var_name] = item
				if len(node.index_name) > 0 do vars[node.index_name] = v_int(i64(idx))
				child := Render_Scope{prev = scope, vars = vars}
				tmpl_render_nodes(node.children, rc, out, &child)
			}
		case .Include:
			tmpl_render_fragment(node.name, rc, rc.slots, out, scope)
		}
	}
}

// ---------------------------------------------------------------------------
// CSS scoping / validation for theme packages
// ---------------------------------------------------------------------------

css_looks_dangerous :: proc(css: string) -> string {
	low := strings.to_lower(css, context.allocator)
	if strings.contains(low, "@import") do return "CSS @import is not allowed"
	if strings.contains(low, "javascript:") do return "CSS javascript: URLs are not allowed"
	if strings.contains(low, "</style") do return "CSS contains </style"
	if strings.contains(low, "<script") do return "CSS contains <script"
	// Remote url() is not allowed; allow relative paths and data:.
	pos := 0
	for {
		idx := strings.index(low[pos:], "url(")
		if idx < 0 do break
		at := pos + idx + 4
		end := strings.index_byte(low[at:], ')')
		if end < 0 do break
		raw := strings.trim_space(low[at:at + end])
		raw = strings.trim(raw, "\"'")
		if strings.has_prefix(raw, "http://") || strings.has_prefix(raw, "https://") || strings.has_prefix(raw, "//") {
			return "CSS remote url() is not allowed"
		}
		pos = at + end + 1
	}
	return ""
}

css_scope_rule_list :: proc(prefix, selectors: string) -> string {
	b := strings.builder_make()
	s := strings.trim_space(selectors)
	start := 0
	for i := 0; i <= len(s); i += 1 {
		if i == len(s) || s[i] == ',' {
			sel := strings.trim_space(s[start:i])
			start = i + 1
			if len(sel) == 0 do continue
			if strings.builder_len(b) > 0 do strings.write_string(&b, ", ")
			low := strings.to_lower(sel, context.allocator)
			root_sel := low == ":root" || low == "html" || low == "body"
			if root_sel {
				strings.write_string(&b, prefix)
			} else {
				strings.write_string(&b, prefix)
				strings.write_byte(&b, ' ')
				strings.write_string(&b, sel)
			}
		}
	}
	return strings.to_string(b)
}

css_scope_into :: proc(out: ^strings.Builder, css, prefix: string) {
	i := 0
	n := len(css)
	for i < n {
		// skip whitespace/comments
		for i < n {
			if css[i] == ' ' || css[i] == '\t' || css[i] == '\n' || css[i] == '\r' { i += 1; continue }
			if strings.has_prefix(css[i:], "/*") {
				end := strings.index(css[i + 2:], "*/")
				if end < 0 { i = n; break }
				i += 2 + end + 2
				continue
			}
			break
		}
		if i >= n do break
		open := strings.index_byte(css[i:], '{')
		if open < 0 do break
		open += i
		header := strings.trim_space(css[i:open])
		// find matching close brace
		depth := 1
		j := open + 1
		for j < n && depth > 0 {
			if css[j] == '{' do depth += 1
			else if css[j] == '}' do depth -= 1
			if depth == 0 do break
			j += 1
		}
		if depth != 0 do break
		body := css[open + 1:j]
		i = j + 1
		if strings.has_prefix(header, "@media") || strings.has_prefix(header, "@supports") || strings.has_prefix(header, "@layer") || strings.has_prefix(header, "@container") {
			strings.write_string(out, header)
			strings.write_string(out, " {\n")
			css_scope_into(out, body, prefix)
			strings.write_string(out, "}\n")
		} else if strings.has_prefix(header, "@keyframes") || strings.has_prefix(header, "@-webkit-keyframes") || strings.has_prefix(header, "@font-face") || strings.has_prefix(header, "@page") {
			strings.write_string(out, header)
			strings.write_string(out, " {")
			strings.write_string(out, body)
			strings.write_string(out, "}\n")
		} else {
			scoped := css_scope_rule_list(prefix, header)
			strings.write_string(out, scoped)
			strings.write_string(out, " {")
			strings.write_string(out, body)
			strings.write_string(out, "}\n")
		}
	}
}
