package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"

LSP_Rewrite_Ctx :: struct {
	original_uri: string,
	virtual_uri:  string,
	delta:        int,
}

lsp_rewrite_value :: proc(v: json.Value, ctx: LSP_Rewrite_Ctx, in_doc: bool) -> json.Value {
	#partial switch x in v {
	case json.Object:
		m := x
		local := in_doc
		if uv, has_uri := m["uri"]; has_uri {
			if s, sok := uv.(json.String); sok {
				if string(s) == ctx.virtual_uri {
					m["uri"] = json.String(ctx.original_uri)
					local = true
				} else if strings.has_suffix(string(s), ".odin") {
					local = false
				}
			}
		}
		if tv, has_tu := m["targetUri"]; has_tu {
			if s, sok := tv.(json.String); sok {
				if string(s) == ctx.virtual_uri {
					m["targetUri"] = json.String(ctx.original_uri)
					local = true
				}
			}
		}
		if line_val, has_line := m["line"]; has_line && local {
			#partial switch l in line_val {
			case json.Integer: m["line"] = json.Integer(int(l) + ctx.delta)
			case json.Float:   m["line"] = json.Integer(int(l) + ctx.delta)
			}
		}
		for k, child in m {
			m[k] = lsp_rewrite_value(child, ctx, local)
		}
		return json.Value(m)
	case json.Array:
		a := x
		for i in 0..<len(a) {
			a[i] = lsp_rewrite_value(a[i], ctx, in_doc)
		}
		return json.Value(a)
	}
	return v
}

// ---------------------------------------------------------------------------
// Client/server state & protocol helpers
// ---------------------------------------------------------------------------

LSP_Pending :: struct {
	original_uri: string,
	virtual_uri:  string,
	delta:        int,
}

LSP_State :: struct {
	cfg:          Project_Config,
	sdk:          string,
	docs:         map[string]^LSP_Doc,
	by_virtual:   map[string]^LSP_Doc,
	pending:      map[string]LSP_Pending,
	init_id:      string,
	has_backend:  bool,
	ols_in:       ^os.File,
	ols_out:      ^os.File,
	ols_proc:     os.Process,
	ols_reader:   ^thread.Thread,
	mutex:        sync.Mutex,
	components:        map[string]^Component_Info,
	components_loaded: bool,
}

g_lsp_state: ^LSP_State

lsp_state_put_doc :: proc(state: ^LSP_State, doc: ^LSP_Doc) {
	sync.mutex_lock(&state.mutex)
	state.docs[doc.original_uri] = doc
	if doc.has_script && len(doc.virtual_uri) > 0 {
		state.by_virtual[doc.virtual_uri] = doc
	}
	sync.mutex_unlock(&state.mutex)
}

lsp_state_get_doc_by_uri :: proc(state: ^LSP_State, uri: string) -> ^LSP_Doc {
	sync.mutex_lock(&state.mutex)
	doc := state.docs[uri]
	sync.mutex_unlock(&state.mutex)
	return doc
}

lsp_send_result :: proc(id: json.Value, result: json.Value) {
	msg := make(json.Object, 3)
	msg["jsonrpc"] = json.String("2.0")
	msg["id"] = id
	msg["result"] = result
	s := lsp_json_object_string(msg)
	if len(s) > 0 do lsp_send_client(s)
}

lsp_send_error :: proc(id: json.Value, code: int, message: string) {
	msg := make(json.Object, 3)
	msg["jsonrpc"] = json.String("2.0")
	msg["id"] = id
	err_obj := make(json.Object, 2)
	err_obj["code"] = json.Integer(code)
	err_obj["message"] = json.String(message)
	msg["error"] = json.Value(err_obj)
	s := lsp_json_object_string(msg)
	if len(s) > 0 do lsp_send_client(s)
}

lsp_send_local_result :: proc(method: string, id: json.Value) {
	switch method {
	case "textDocument/completion":
		obj := make(json.Object, 2)
		obj["isIncomplete"] = json.Boolean(false)
		items := make([dynamic]json.Value)
		obj["items"] = json.Value(json.Array(items))
		lsp_send_result(id, json.Value(obj))
	case "textDocument/hover", "textDocument/definition", "textDocument/references",
	     "textDocument/documentSymbol", "textDocument/signatureHelp",
	     "textDocument/declaration", "textDocument/typeDefinition",
	     "textDocument/implementation", "textDocument/rename":
		lsp_send_result(id, json.Null(nil))
	case:
		lsp_send_result(id, json.Null(nil))
	}
}

lsp_write_backend :: proc(state: ^LSP_State, body: string) -> bool {
	if !state.has_backend || state.ols_in == nil do return false
	return lsp_write_frame(state.ols_in, body)
}

lsp_forward_backend :: proc(state: ^LSP_State, body: string) -> bool {
	return lsp_write_backend(state, body)
}

lsp_send_virtual_notification :: proc(state: ^LSP_State, method: string, params: json.Object) {
	msg := make(json.Object, 3)
	msg["jsonrpc"] = json.String("2.0")
	msg["method"] = json.String(method)
	msg["params"] = json.Value(params)
	s := lsp_json_object_string(msg)
	if len(s) > 0 do _ = lsp_write_backend(state, s)
}

lsp_send_virtual_did_open :: proc(state: ^LSP_State, doc: ^LSP_Doc) {
	td := make(json.Object, 4)
	td["uri"] = json.String(doc.virtual_uri)
	td["languageId"] = json.String("odin")
	td["version"] = json.Integer(doc.version)
	td["text"] = json.String(doc.virtual_text)
	params := make(json.Object, 1)
	params["textDocument"] = json.Value(td)
	lsp_send_virtual_notification(state, "textDocument/didOpen", params)
}

lsp_send_virtual_did_change :: proc(state: ^LSP_State, doc: ^LSP_Doc) {
	td := make(json.Object, 2)
	td["uri"] = json.String(doc.virtual_uri)
	td["version"] = json.Integer(doc.version)
	change := make(json.Object, 1)
	change["text"] = json.String(doc.virtual_text)
	changes := make([dynamic]json.Value, 1)
	changes[0] = json.Value(change)
	params := make(json.Object, 2)
	params["textDocument"] = json.Value(td)
	params["contentChanges"] = json.Value(json.Array(changes))
	lsp_send_virtual_notification(state, "textDocument/didChange", params)
}

lsp_send_virtual_did_close :: proc(state: ^LSP_State, doc: ^LSP_Doc) {
	td := make(json.Object, 1)
	td["uri"] = json.String(doc.virtual_uri)
	params := make(json.Object, 1)
	params["textDocument"] = json.Value(td)
	lsp_send_virtual_notification(state, "textDocument/didClose", params)
}

apply_content_changes :: proc(old_source: string, changes: json.Array) -> string {
	cur := strings.clone(old_source)
	for ch_val in changes {
		ch, ok := ch_val.(json.Object)
		if !ok do continue
		text, tok := ch["text"].(json.String)
		if !tok do continue
		if range_val, has_range := ch["range"]; has_range {
			ro, rok := range_val.(json.Object)
			if rok {
				sl, slok := json_get_int(ro, "start")
				_ = sl
				_ = slok
				start_obj, sok := ro["start"].(json.Object)
				end_obj, eok := ro["end"].(json.Object)
				if sok && eok {
					sl, _ := json_get_int(start_obj, "line")
					sc, _ := json_get_int(start_obj, "character")
					el, _ := json_get_int(end_obj, "line")
					ec, _ := json_get_int(end_obj, "character")
					start_off := lsp_offset_at(cur, sl, sc)
					end_off := lsp_offset_at(cur, el, ec)
					if start_off > len(cur) do start_off = len(cur)
					if end_off > len(cur) do end_off = len(cur)
					if end_off < start_off do end_off = start_off
					cur = strings.concatenate([]string{cur[:start_off], string(text), cur[end_off:]}, context.allocator)
					continue
				}
			}
		}
		cur = strings.clone(string(text), context.allocator)
	}
	return cur
}

lsp_offset_at :: proc(s: string, line, character: int) -> int {
	if line <= 0 do return clamp(character, 0, len(s))
	cur_line := 0
	i := 0
	for i < len(s) && cur_line < line {
		if s[i] == '\n' do cur_line += 1
		i += 1
	}
	col := clamp(character, 0, len(s) - i)
	return i + col
}

// ---------------------------------------------------------------------------
// OLS backend process + reader thread
// ---------------------------------------------------------------------------

lsp_handle_backend_message :: proc(state: ^LSP_State, body: string) {
	root, ok := lsp_parse_message(body)
	if !ok {
		lsp_send_client(body)
		return
	}
	if method, has_method := json_get_string(root, "method"); has_method {
		if method == "textDocument/publishDiagnostics" {
			if params, pok := root["params"].(json.Object); pok {
				if uri, uok := json_get_string(params, "uri"); uok {
					sync.mutex_lock(&state.mutex)
					doc := state.by_virtual[uri]
					original_uri := ""
					delta := 0
					if doc != nil {
						original_uri = doc.original_uri
						delta = doc.content_start_line - doc.prelude_lines
					}
					sync.mutex_unlock(&state.mutex)
					if doc != nil {
						ctx := LSP_Rewrite_Ctx{original_uri = original_uri, virtual_uri = uri, delta = delta}
						params_rewritten, _ := lsp_rewrite_value(json.Value(params), ctx, true).(json.Object)
						if arr, has_diags := params_rewritten["diagnostics"].(json.Array); has_diags {
							local_tpl := collect_template_diagnostics(doc)
							for d in local_tpl do append(&arr, d)
							params_rewritten["diagnostics"] = json.Value(arr)
						}
						root["params"] = json.Value(params_rewritten)
						out := lsp_json_object_string(root)
						if len(out) > 0 do lsp_send_client(out)
						return
					}
				}
			}
		}
		lsp_send_client(body)
		return
	}
	if idv, has_id := root["id"]; has_id {
		key := json_value_key(idv)
		sync.mutex_lock(&state.mutex)
		is_init := len(state.init_id) > 0 && key == state.init_id
		if is_init do state.init_id = ""
		sync.mutex_unlock(&state.mutex)
		if is_init {
			if res, rok := root["result"].(json.Object); rok {
				if caps, cok := res["capabilities"].(json.Object); cok {
					caps["textDocumentSync"] = json.Integer(1)
					res["capabilities"] = caps
					root["result"] = json.Value(res)
				}
			}
			out := lsp_json_object_string(root)
			if len(out) > 0 do lsp_send_client(out)
			return
		}
		sync.mutex_lock(&state.mutex)
		pending, exists := state.pending[key]
		if exists do delete_key(&state.pending, key)
		sync.mutex_unlock(&state.mutex)
		if exists {
			if result, has_result := root["result"]; has_result {
				ctx := LSP_Rewrite_Ctx{original_uri = pending.original_uri, virtual_uri = pending.virtual_uri, delta = pending.delta}
				root["result"] = lsp_rewrite_value(result, ctx, true)
			}
			out := lsp_json_object_string(root)
			if len(out) > 0 do lsp_send_client(out)
			return
		}
	}
	lsp_send_client(body)
}

lsp_ols_reader_proc :: proc(t: ^thread.Thread) {
	state := g_lsp_state
	if state == nil do return
	reader := new(LSP_Reader)
	defer free(reader)
	reader.file = state.ols_out
	for {
		body, ok := lsp_read_message(reader)
		if !ok do break
		lsp_handle_backend_message(state, body)
		delete(body)
	}
}

lsp_start_backend :: proc(state: ^LSP_State, ols_path: string) -> bool {
	in_r, in_w, in_err := os.pipe()
	if in_err != nil do return false
	out_r, out_w, out_err := os.pipe()
	if out_err != nil {
		os.close(in_r)
		os.close(in_w)
		return false
	}
	desc := os.Process_Desc{
		working_dir = state.cfg.dir,
		command     = []string{ols_path},
		stdin       = in_r,
		stdout      = out_w,
		stderr      = os.stderr,
	}
	proc_handle, perr := os.process_start(desc)
	if perr != nil {
		os.close(in_r)
		os.close(in_w)
		os.close(out_r)
		os.close(out_w)
		return false
	}
	os.close(in_r)
	os.close(out_w)
	state.ols_in = in_w
	state.ols_out = out_r
	state.ols_proc = proc_handle
	state.has_backend = true
	t := thread.create(lsp_ols_reader_proc)
	state.ols_reader = t
	thread.start(t)
	return true
}

lsp_stop_backend :: proc(state: ^LSP_State) {
	if !state.has_backend do return
	if state.ols_in != nil {
		os.close(state.ols_in)
		state.ols_in = nil
	}
	_ = os.process_kill(state.ols_proc)
	_, _ = os.process_wait(state.ols_proc)
	if state.ols_reader != nil {
		thread.join(state.ols_reader)
		thread.destroy(state.ols_reader)
		state.ols_reader = nil
	}
	if state.ols_out != nil {
		os.close(state.ols_out)
		state.ols_out = nil
	}
}

// ---------------------------------------------------------------------------
// Client message handling
// ---------------------------------------------------------------------------

lsp_json_text :: proc(obj: json.Object, key: string) -> (string, bool) {
	return json_get_string(obj, key)
}

lsp_handle_client_message :: proc(state: ^LSP_State, body: string) -> (should_exit: bool) {
	root, ok := lsp_parse_message(body)
	if !ok {
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}
	method, has_method := json_get_string(root, "method")
	idv, has_id := root["id"]
	if !has_method {
		// Response from client to an OLS request.
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}
	params, has_params := root["params"].(json.Object)

	if method == "initialize" {
		if state.has_backend {
			if has_id {
				key := json_value_key(idv)
				sync.mutex_lock(&state.mutex)
				state.init_id = key
				sync.mutex_unlock(&state.mutex)
			}
			_ = lsp_forward_backend(state, body)
		} else if has_id {
			caps := make(json.Object, 1)
			caps["textDocumentSync"] = json.Integer(1)
			res := make(json.Object, 1)
			res["capabilities"] = json.Value(caps)
			lsp_send_result(idv, json.Value(res))
		}
		return false
	}
	if method == "shutdown" {
		if state.has_backend {
			_ = lsp_forward_backend(state, body)
		} else if has_id {
			lsp_send_result(idv, json.Null(nil))
		}
		return false
	}
	if method == "exit" {
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return true
	}
	if method == "textDocument/didOpen" && has_params {
		if td, tdok := params["textDocument"].(json.Object); tdok {
			uri, uok := json_get_string(td, "uri")
			text, tok := json_get_string(td, "text")
			if uok && tok && strings.has_suffix(uri, ".hg") {
				version, _ := json_get_int(td, "version")
				doc := build_virtual_doc(state, uri, text, version)
				if doc.has_script do write_virtual_doc_file(doc)
				lsp_state_put_doc(state, doc)
				if state.has_backend {
					if doc.has_script do lsp_send_virtual_did_open(state, doc)
				} else {
					publish_local_diagnostics(state, doc)
				}
				return false
			}
		}
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}
	if method == "textDocument/didChange" && has_params {
		if td, tdok := params["textDocument"].(json.Object); tdok {
			uri, uok := json_get_string(td, "uri")
			if uok && strings.has_suffix(uri, ".hg") {
				version, _ := json_get_int(td, "version")
				old_doc := lsp_state_get_doc_by_uri(state, uri)
				new_source := ""
				if changes, cok := params["contentChanges"].(json.Array); cok {
					new_source = apply_content_changes(old_doc != nil ? old_doc.source : "", changes)
				} else if old_doc != nil {
					new_source = old_doc.source
				}
				doc := build_virtual_doc(state, uri, new_source, version)
				if doc.has_script do write_virtual_doc_file(doc)
				lsp_state_put_doc(state, doc)
				if state.has_backend {
					if doc.has_script do lsp_send_virtual_did_change(state, doc)
				} else {
					publish_local_diagnostics(state, doc)
				}
				return false
			}
		}
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}
	if method == "textDocument/didSave" && has_params {
		if td, tdok := params["textDocument"].(json.Object); tdok {
			if uri, uok := json_get_string(td, "uri"); uok && strings.has_suffix(uri, ".hg") {
				doc := lsp_state_get_doc_by_uri(state, uri)
				if state.has_backend && doc != nil && doc.has_script {
					vtd := make(json.Object, 1)
					vtd["uri"] = json.String(doc.virtual_uri)
					vparams := make(json.Object, 1)
					vparams["textDocument"] = json.Value(vtd)
					lsp_send_virtual_notification(state, "textDocument/didSave", vparams)
				}
				return false
			}
		}
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}
	if method == "textDocument/didClose" && has_params {
		if td, tdok := params["textDocument"].(json.Object); tdok {
			uri, uok := json_get_string(td, "uri")
			if uok && strings.has_suffix(uri, ".hg") {
				doc := lsp_state_get_doc_by_uri(state, uri)
				if state.has_backend && doc != nil && doc.has_script {
					lsp_send_virtual_did_close(state, doc)
				}
				if !state.has_backend {
					empty := make([]json.Value, 0)
					publish_diagnostics(uri, empty)
				}
				sync.mutex_lock(&state.mutex)
				if doc != nil {
					delete_key(&state.docs, uri)
					if doc.has_script do delete_key(&state.by_virtual, doc.virtual_uri)
				}
				sync.mutex_unlock(&state.mutex)
				return false
			}
		}
		if state.has_backend do _ = lsp_forward_backend(state, body)
		return false
	}

	// Requests (must have an id).
	if has_id {
		if method == "textDocument/completion" {
			if has_params {
				if td, tdok := params["textDocument"].(json.Object); tdok {
					if uri, uok := json_get_string(td, "uri"); uok && strings.has_suffix(uri, ".hg") {
						doc := lsp_state_get_doc_by_uri(state, uri)
						if doc != nil {
							pos_obj, pok := params["position"].(json.Object)
							line, ch := 0, 0
							if pok {
								line, _ = json_get_int(pos_obj, "line")
								ch, _ = json_get_int(pos_obj, "character")
							}
							if !doc_in_script(doc, line) || !doc.has_script {
								items := template_completions(state, doc, line, ch)
								lsp_send_completion(idv, items)
								return false
							}
							script_items, script_handled := script_completions(doc, line, ch)
							if script_handled {
								lsp_send_completion(idv, script_items)
								return false
							}
						}
					}
				}
			}
		}
		if !state.has_backend {
			lsp_send_local_result(method, idv)
			return false
		}
		if has_params {
			if td, tdok := params["textDocument"].(json.Object); tdok {
				if uri, uok := json_get_string(td, "uri"); uok && strings.has_suffix(uri, ".hg") {
					doc := lsp_state_get_doc_by_uri(state, uri)
					if doc != nil {
						if !doc.has_script {
							lsp_send_result(idv, json.Null(nil))
							return false
						}
						td["uri"] = json.String(doc.virtual_uri)
						params["textDocument"] = json.Value(td)
						root["params"] = json.Value(params)
						key := json_value_key(idv)
						pending := LSP_Pending{
							original_uri = doc.original_uri,
							virtual_uri  = doc.virtual_uri,
							delta        = doc.content_start_line - doc.prelude_lines,
						}
						sync.mutex_lock(&state.mutex)
						state.pending[key] = pending
						sync.mutex_unlock(&state.mutex)
						transformed := lsp_json_object_string(root)
						if len(transformed) > 0 do _ = lsp_forward_backend(state, transformed)
						return false
					}
				}
			}
		}
		_ = lsp_forward_backend(state, body)
		return false
	}

	// Other notifications (initialized, didSave, cancel, ...).
	if state.has_backend do _ = lsp_forward_backend(state, body)
	return false
}

// ---------------------------------------------------------------------------
// Entry point: huginc lsp [project_dir] [--sdk <dir>] [--ols <path>] [--no-ols]
// ---------------------------------------------------------------------------

LSP_Options :: struct {
	dir:      string,
	sdk:      string,
	ols:      string,
	no_ols:   bool,
	print_virtual: string,
}

parse_lsp_options :: proc(args: []string) -> (opts: LSP_Options, ok: bool) {
	opts.dir = "."
	have_dir := false
	for i := 2; i < len(args); i += 1 {
		a := args[i]
		if a == "--sdk" && i + 1 < len(args) {
			opts.sdk = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--sdk=") {
			opts.sdk = a[6:]
		} else if a == "--ols" && i + 1 < len(args) {
			opts.ols = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--ols=") {
			opts.ols = a[6:]
		} else if a == "--no-ols" {
			opts.no_ols = true
		} else if a == "--print-virtual" && i + 1 < len(args) {
			opts.print_virtual = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--print-virtual=") {
			opts.print_virtual = a[len("--print-virtual="):]
		} else if strings.has_prefix(a, "-") {
			fmt.eprintfln("huginc lsp: unknown argument %q", a)
			return opts, false
		} else if !have_dir {
			opts.dir = a
			have_dir = true
		} else {
			fmt.eprintfln("huginc lsp: unexpected argument %q", a)
			return opts, false
		}
	}
	return opts, true
}

run_lsp :: proc(args: []string) -> bool {
	opts, pok := parse_lsp_options(args)
	if !pok do return false
	cfg, cok := load_project_config(opts.dir)
	if !cok do return false
	if !resolve_project_dependencies(&cfg, opts.sdk) do return false
	sdk, sok := resolve_sdk_path(cfg, opts.sdk)
	if !sok do return false
	_ = ensure_ols_config(cfg, sdk)

	state := new(LSP_State)
	state.cfg = cfg
	state.sdk = sdk
	state.docs = make(map[string]^LSP_Doc)
	state.by_virtual = make(map[string]^LSP_Doc)
	state.pending = make(map[string]LSP_Pending)
	g_lsp_state = state

	if len(opts.print_virtual) > 0 {
		data, rerr := os.read_entire_file(opts.print_virtual, context.allocator)
		if rerr != nil {
			fmt.eprintfln("huginc lsp: cannot read %s: %v", opts.print_virtual, rerr)
			return false
		}
		doc := build_virtual_doc(state, path_to_uri(opts.print_virtual), string(data), 1)
		fmt.print(doc.virtual_text)
		return true
	}

	no_backend := opts.no_ols
	if !no_backend {
		ols_path := opts.ols
		if len(ols_path) == 0 do ols_path = os.get_env("HUGINN_OLS", context.allocator)
		if len(ols_path) == 0 do ols_path = "ols"
		if !lsp_start_backend(state, ols_path) {
			fmt.eprintfln("huginc lsp: OLS backend %q not available; running with local .hg diagnostics only", ols_path)
			no_backend = true
			state.has_backend = false
		}
	}

	reader := new(LSP_Reader)
	defer free(reader)
	reader.file = os.stdin
	for {
		body, ok := lsp_read_message(reader)
		if !ok do break
		exit := lsp_handle_client_message(state, body)
		delete(body)
		if exit do break
	}
	lsp_stop_backend(state)
	return true
}
