package tests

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
