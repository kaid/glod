// Optional Huginn telemetry middleware + read-only snapshot endpoint.
// Apps wire request_begin() before routing and request_end() in after_response,
// then call handle_request() after authentication/authorization guards.
package telemetry_middleware

import "core:fmt"
import "core:strings"
import server "../../server"
import telemetry ".."

API_PATH :: "/workspace/settings/telemetry/data"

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
	server.set_local(req, "__telemetry_trace", hex64(span.trace_id))
	server.set_local(req, "__telemetry_start", fmt.tprintf("%d", span.start_ns))
}

request_end :: proc(req: ^server.Request, res: ^server.Response) {
	if req == nil || res == nil || !telemetry.enabled() do return
	hex := server.get_local(req, "__telemetry_trace")
	if len(hex) == 0 do return
	if server.get_local(req, "__telemetry_done") == "1" do return
	server.set_local(req, "__telemetry_done", "1")
	status := res.status == 0 ? 200 : res.status
	failed := status >= 500
	telemetry.end_root(u16(status), failed)
	server.set_header(res, "X-Huginn-Trace-Id", hex)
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
