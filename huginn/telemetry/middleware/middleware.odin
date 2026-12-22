// Optional Huginn telemetry middleware + read-only snapshot endpoint.
// Apps wire request_begin() before routing and request_end() in after_response,
// then call handle_request() after authentication/authorization guards.
package telemetry_middleware

import "core:fmt"
import "core:mem"
import "core:strings"
import server "../../server"
import telemetry ".."

API_PATH :: "/workspace/settings/telemetry/data"
INTERACTION_HEADER :: "X-Huginn-Interaction"
INTERACTION_CONTEXT_HEADER :: "X-Huginn-Interaction-Context"

configure :: proc(enabled: bool) {
	telemetry.configure(enabled)
}

@(private = "file")
is_num_segment :: proc(s: string) -> bool {
	if len(s) == 0 do return false
	for i in 0 ..< len(s) {
		if s[i] < '0' || s[i] > '9' do return false
	}
	return true
}

@(private = "file")
is_hex_long :: proc(s: string) -> bool {
	if len(s) < 16 do return false
	for i in 0 ..< len(s) {
		c := s[i]
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !ok do return false
	}
	return true
}

route_template :: proc(path: string) -> string {
	p := strings.trim_right(path, "/")
	if len(p) == 0 do return "/"
	segs := strings.split(p, "/", context.temp_allocator)
	b := strings.builder_make()
	for s, i in segs {
		if i == 0 && len(s) == 0 do continue
		if len(s) == 0 do continue
		strings.write_byte(&b, '/')
		prev := i > 0 ? segs[i - 1] : ""
		switch {
		case prev == "u":
			strings.write_string(&b, ":username")
		case prev == "tag":
			strings.write_string(&b, ":slug")
		case prev == "uploads":
			strings.write_string(&b, ":file")
		case is_num_segment(s):
			strings.write_string(&b, ":id")
		case is_hex_long(s):
			strings.write_string(&b, ":id")
		case:
			strings.write_string(&b, s)
		}
	}
	if strings.builder_len(b) == 0 do return "/"
	return strings.to_string(b)
}

@(private = "file")
hex64 :: proc(v: u64) -> string {
	return fmt.tprintf("%016x", v)
}

@(private = "file")
should_skip_path :: proc(path: string) -> bool {
	if path == "" do return false
	if path == API_PATH || path == "/healthz" do return true
	if strings.has_prefix(path, "/__huginn_") do return true
	if path == "/runes.css" || path == "/huginn.js" || path == "/andvari.js" || path == "/bootstrap.js" || path == "/app.wasm" || path == "/icons.svg" do return true
	if strings.has_prefix(path, "/uploads/") do return true
	// Skip static file-looking paths (lazy scripts/assets), keep routes/APIs.
	dot := strings.last_index_byte(path, '.')
	slash := strings.last_index_byte(path, '/')
	if dot > slash && dot >= 0 {
		ext := strings.to_lower(path[dot + 1:], context.temp_allocator)
		switch ext {
		case "css", "js", "mjs", "map", "wasm", "svg", "png", "jpg", "jpeg", "webp", "gif", "ico", "woff", "woff2", "ttf": return true
		}
	}
	return false
}

request_begin :: proc(req: ^server.Request) {
	if req == nil || !telemetry.enabled() do return
	if should_skip_path(req.path) do return
	tmpl := route_template(req.path)
	method := "GET"
	switch req.method {
	case .POST: method = "POST"
	case .PUT: method = "PUT"
	case .DELETE: method = "DELETE"
	case .PATCH: method = "PATCH"
	case .HEAD: method = "HEAD"
	case .OPTIONS: method = "OPTIONS"
	case .GET, .Unknown:
	}
	op := telemetry.register_op(strings.concatenate([]string{method, " ", tmpl}, context.temp_allocator))
	span := telemetry.begin_trace(op)
	origin_hdr, _ := server.header_get(req.headers, INTERACTION_HEADER)
	context_hdr, _ := server.header_get(req.headers, INTERACTION_CONTEXT_HEADER)
	if len(origin_hdr) > 0 || len(context_hdr) > 0 do telemetry.set_trace_origin(origin_hdr, context_hdr)
	server.set_local(req, "__telemetry_trace", hex64(span.trace_id))
	server.set_local(req, "__telemetry_start", fmt.tprintf("%d", span.start_ns))
}

@(private = "file")
Stream_Trace_State :: struct {
	handle:      telemetry.Span_Handle,
	wait_handle: telemetry.Span_Handle,
	wait_active: bool,
	status:      u16,
	failed:      bool,
	allocator:   mem.Allocator,
}

@(private = "file")
stream_start_wait :: proc(st: ^Stream_Trace_State) {
	if st == nil || st.wait_active do return
	st.wait_handle = telemetry.begin_detached_child_named(st.handle, "response.stream_wait")
	st.wait_active = st.wait_handle.valid
}

@(private = "file")
stream_end_wait :: proc(st: ^Stream_Trace_State) {
	if st == nil || !st.wait_active do return
	telemetry.finish_detached(st.wait_handle)
	st.wait_active = false
}

@(private = "file")
stream_trace_begin :: proc(user: rawptr) {
	st := cast(^Stream_Trace_State)user
	if st == nil do return
	stream_end_wait(st)
	telemetry.resume_root(st.handle)
}

@(private = "file")
stream_trace_end :: proc(user: rawptr) {
	st := cast(^Stream_Trace_State)user
	if st == nil do return
	telemetry.suspend_root()
	stream_start_wait(st)
}

@(private = "file")
stream_trace_finish :: proc(user: rawptr) {
	st := cast(^Stream_Trace_State)user
	if st == nil do return
	stream_end_wait(st)
	telemetry.finish_detached(st.handle, st.status, st.failed)
	free(st, st.allocator)
}

request_end :: proc(req: ^server.Request, res: ^server.Response) {
	if req == nil || res == nil || !telemetry.enabled() do return
	hex := server.get_local(req, "__telemetry_trace")
	if len(hex) == 0 do return
	if server.get_local(req, "__telemetry_done") == "1" do return
	server.set_local(req, "__telemetry_done", "1")
	status := res.status == 0 ? 200 : res.status
	failed := status >= 500
	server.set_header(res, "X-Huginn-Trace-Id", hex)
	if res.stream && telemetry.trace_active() {
		// Deferred stream producers run after this handler returns. Keep the root
		// open explicitly and resume it around each stream pump so deferred SSR
		// spans stay attached and the root duration includes stream rendering.
		handle := telemetry.detach_root()
		if handle.valid {
			allocator := res.allocator
			if allocator.procedure == nil do allocator = context.allocator
			st := new(Stream_Trace_State, allocator)
			st.handle = handle
			st.status = u16(status)
			st.failed = failed
			st.allocator = allocator
			res.stream_scope_begin = stream_trace_begin
			res.stream_scope_end = stream_trace_end
			res.stream_finish = stream_trace_finish
			res.stream_finish_user = rawptr(st)
			stream_start_wait(st)
			return
		}
	}
	telemetry.end_root(u16(status), failed)
}

handle_request :: proc(req: ^server.Request, res: ^server.Response) -> bool {
	if req == nil || res == nil do return false
	if req.path != API_PATH do return false
	if req.method != .GET {
		server.respond_text(res, 405, "method not allowed")
		return true
	}
	json := telemetry.snapshot_json(1024)
	server.set_header(res, "Cache-Control", "no-store")
	server.respond_text(res, 200, json, "application/json; charset=utf-8")
	return true
}

snapshot_json :: proc() -> string {
	return telemetry.snapshot_json(1024)
}
