package tests

import "core:mem"
import "core:strings"
import "core:testing"
import server "../server"

stream_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	_ = user
	_ = req
	server.set_header(res, "Content-Type", "text/event-stream")
	res.stream = true
	res.body = transmute([]u8)string("retry: 250\ndata: dev-1|full\n\n")
}

@(test)
test_streaming_sse_response :: proc(t: ^testing.T) {
	conn: server.Connection
	server.conn_init(&conn, context.allocator, stream_handler, nil)
	defer server.conn_destroy(&conn)
	req := transmute([]u8)string("GET /__huginn_hmr HTTP/1.1\r\nHost: x\r\n\r\n")
	testing.expect(t, server.conn_feed(&conn, req))
	out := string(server.conn_pending_output(&conn))
	testing.expect(t, strings.contains(out, "Content-Type: text/event-stream"))
	testing.expect(t, strings.contains(out, "Transfer-Encoding: chunked"))
	testing.expect(t, strings.contains(out, "Connection: keep-alive"))
	testing.expect(t, !strings.contains(out, "Content-Length:"))
	testing.expect(t, strings.contains(out, "data: dev-1|full"))
	testing.expect(t, !strings.contains(out, "\r\n0\r\n\r\n"))
	testing.expect(t, !server.conn_is_closed(&conn))
	n := len(server.conn_pending_output(&conn))
	server.conn_consume_output(&conn, n)
	testing.expect(t, !server.conn_finished(&conn))
	// Further input is ignored once streaming, and EOF closes the connection.
	testing.expect(t, server.conn_feed(&conn, transmute([]u8)string("ignored")))
	testing.expect(t, !server.conn_is_closed(&conn))
	server.conn_eof(&conn)
	testing.expect(t, server.conn_is_closed(&conn))
	testing.expect(t, server.conn_finished(&conn))
}

Stream_Test_State :: struct {
	step: int,
}

stream_chunk_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	_ = req
	res.stream = true
	res.stream_user = user
	res.stream_next = proc(ud: rawptr, allocator: mem.Allocator) -> (chunk: []u8, done: bool, failed: bool) {
		_ = allocator
		st := cast(^Stream_Test_State)ud
		if st.step == 0 {
			st.step += 1
			return transmute([]u8)string("one"), false, false
		}
		if st.step == 1 {
			st.step += 1
			return transmute([]u8)string("two"), true, false
		}
		return nil, true, false
	}
}

@(test)
test_streaming_producer_chunks_and_termination :: proc(t: ^testing.T) {
	state := Stream_Test_State{}
	conn: server.Connection
	server.conn_init(&conn, context.allocator, stream_chunk_handler, rawptr(&state))
	defer server.conn_destroy(&conn)
	testing.expect(t, server.conn_feed(&conn, transmute([]u8)string("GET /stream HTTP/1.1\r\nHost: x\r\n\r\n")))
	out := string(server.conn_pending_output(&conn))
	testing.expect(t, strings.contains(out, "Transfer-Encoding: chunked"))
	testing.expect(t, strings.contains(out, "Connection: close"))
	testing.expect(t, !strings.contains(out, "3\r\none"))
	n := len(server.conn_pending_output(&conn))
	server.conn_consume_output(&conn, n)
	testing.expect(t, server.conn_is_streaming(&conn))
	testing.expect(t, server.conn_stream_pump(&conn, context.allocator))
	out = string(server.conn_pending_output(&conn))
	testing.expect(t, strings.contains(out, "3\r\none\r\n"))
	testing.expect(t, !server.conn_is_closed(&conn))
	n = len(server.conn_pending_output(&conn))
	server.conn_consume_output(&conn, n)
	testing.expect(t, server.conn_stream_pump(&conn, context.allocator))
	out = string(server.conn_pending_output(&conn))
	testing.expect(t, strings.contains(out, "3\r\ntwo\r\n"))
	testing.expect(t, strings.contains(out, "0\r\n\r\n"))
	testing.expect(t, server.conn_is_closed(&conn))
	n = len(server.conn_pending_output(&conn))
	server.conn_consume_output(&conn, n)
	testing.expect(t, server.conn_finished(&conn))
	testing.expect(t, !server.conn_stream_pump(&conn, context.allocator))
}

html_stream_test_headers := [1]server.Header{{name = "Content-Type", value = "text/html; charset=utf-8"}}

html_stream_test_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	_ = user
	server.respond_html_stream(req, res, "<html><head><title>x</title></head><body>hello body</body></html>", 200, html_stream_test_headers[:])
}

@(test)
test_html_stream_emits_head_before_body :: proc(t: ^testing.T) {
	conn: server.Connection
	server.conn_init(&conn, context.allocator, html_stream_test_handler, nil)
	defer server.conn_destroy(&conn)
	testing.expect(t, server.conn_feed(&conn, transmute([]u8)string("GET / HTTP/1.1\r\nHost: x\r\n\r\n")))
	out := string(server.conn_pending_output(&conn))
	testing.expect(t, strings.contains(out, "Transfer-Encoding: chunked"))
	testing.expect(t, strings.contains(out, "</head>"))
	testing.expect(t, !strings.contains(out, "hello body"))
	n := len(server.conn_pending_output(&conn))
	server.conn_consume_output(&conn, n)
	testing.expect(t, server.conn_stream_pump(&conn, context.allocator))
	out = string(server.conn_pending_output(&conn))
	testing.expect(t, strings.contains(out, "hello body"))
	testing.expect(t, strings.contains(out, "0\r\n\r\n"))
}

Stream_Scope_State :: struct {
	leaves: int,
}

stream_scope_enter :: proc(user: rawptr, req: ^server.Request) -> (mem.Allocator, rawptr, bool) {
	_ = req
	return context.allocator, user, true
}

stream_scope_leave :: proc(user: rawptr, req: ^server.Request) {
	_ = req
	st := cast(^Stream_Scope_State)user
	st.leaves += 1
}

stream_keep_scope_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	_ = user
	_ = req
	res.stream = true
	res.keep_request_scope = true
	res.stream_user = rawptr(res)
	res.stream_next = proc(ud: rawptr, allocator: mem.Allocator) -> (chunk: []u8, done: bool, failed: bool) {
		_ = ud
		_ = allocator
		return transmute([]u8)string("ok"), true, false
	}
}

@(test)
test_streaming_keep_request_scope_until_done :: proc(t: ^testing.T) {
	state := Stream_Scope_State{}
	conn: server.Connection
	server.conn_init(&conn, context.allocator, stream_keep_scope_handler, rawptr(&state))
	defer server.conn_destroy(&conn)
	conn.hooks = server.Request_Hooks{user = rawptr(&state), enter = stream_scope_enter, leave = stream_scope_leave}
	testing.expect(t, server.conn_feed(&conn, transmute([]u8)string("GET /stream HTTP/1.1\r\nHost: x\r\n\r\n")))
	testing.expect_value(t, state.leaves, 0)
	n := len(server.conn_pending_output(&conn))
	server.conn_consume_output(&conn, n)
	testing.expect(t, server.conn_stream_pump(&conn, context.allocator))
	testing.expect_value(t, state.leaves, 1)
}

Deferred_Test_State :: struct {
	step: int,
}

deferred_test_next :: proc(user: rawptr, allocator: mem.Allocator) -> (chunk: []u8, done: bool, failed: bool) {
	_ = allocator
	st := cast(^Deferred_Test_State)user
	if st.step == 0 {
		st.step = 1
		return transmute([]u8)string("route-body"), true, false
	}
	return nil, true, false
}

deferred_test_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	st := cast(^Deferred_Test_State)user
	st.step = 0
	server.respond_html_stream_deferred(req, res, "<html><head></head><body>", 200, html_stream_test_headers[:], rawptr(st), deferred_test_next, nil)
}

@(test)
test_deferred_html_stream_prefix_and_body :: proc(t: ^testing.T) {
	state := Deferred_Test_State{}
	conn: server.Connection
	server.conn_init(&conn, context.allocator, deferred_test_handler, rawptr(&state))
	defer server.conn_destroy(&conn)
	testing.expect(t, server.conn_feed(&conn, transmute([]u8)string("GET / HTTP/1.1\r\nHost: x\r\n\r\n")))
	out := string(server.conn_pending_output(&conn))
	testing.expect(t, strings.contains(out, "<html><head></head><body>"))
	testing.expect(t, !strings.contains(out, "route-body"))
	n := len(server.conn_pending_output(&conn))
	server.conn_consume_output(&conn, n)
	testing.expect(t, server.conn_stream_pump(&conn, context.allocator))
	out = string(server.conn_pending_output(&conn))
	testing.expect(t, strings.contains(out, "route-body"))
	n = len(server.conn_pending_output(&conn))
	server.conn_consume_output(&conn, n)
	testing.expect(t, server.conn_stream_pump(&conn, context.allocator))
	out = string(server.conn_pending_output(&conn))
	testing.expect(t, strings.contains(out, "0\r\n\r\n"))
}
