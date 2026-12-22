package tests

import "core:strings"
import "core:testing"
import "core:compress/deflate"
import server "../server"

compress_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	_ = user
	if req.path == "/big" {
		server.respond_text(res, 200, strings.repeat("hello compressible world ", 40, context.allocator))
	} else if req.path == "/png" {
		server.set_header(res, "Content-Type", "image/png")
		res.body = transmute([]u8)strings.repeat("not really png ", 60, context.allocator)
	} else if req.path == "/small" {
		server.respond_text(res, 200, "tiny")
	} else {
		server.respond_text(res, 404, "missing")
	}
}

compress_request :: proc(raw: string, compress: bool = true) -> string {
	conn: server.Connection
	server.conn_init(&conn, context.allocator, compress_handler, nil)
	defer server.conn_destroy(&conn)
	conn.compress = compress
	_ = server.conn_feed(&conn, transmute([]u8)raw)
	out := server.conn_pending_output(&conn)
	return strings.clone(string(out))
}

split_body :: proc(raw: string) -> (head, body: string) {
	idx := strings.index(raw, "\r\n\r\n")
	if idx < 0 do return raw, ""
	return raw[:idx], raw[idx + 4:]
}

@(test)
test_gzip_response_negotiation :: proc(t: ^testing.T) {
	raw := compress_request("GET /big HTTP/1.1\r\nHost: x\r\nAccept-Encoding: gzip, deflate\r\n\r\n")
	head, body := split_body(raw)
	defer delete(raw)
	testing.expect(t, strings.contains(head, "Content-Encoding: gzip"))
	testing.expect(t, strings.contains(head, "Vary: Accept-Encoding"))
	testing.expect(t, len(body) < 1000)
	decompressed: [dynamic]u8
	err := deflate.decompress_gzip_from_bytes(&decompressed, transmute([]u8)body, -1, {}, context.allocator)
	defer delete(decompressed)
	testing.expect(t, err == nil, "gzip body should decompress")
	testing.expect_value(t, string(decompressed[:]), strings.repeat("hello compressible world ", 40, context.allocator))

	identity := compress_request("GET /big HTTP/1.1\r\nHost: x\r\n\r\n")
	defer delete(identity)
	head2, body2 := split_body(identity)
	testing.expect(t, !strings.contains(head2, "Content-Encoding"))
	testing.expect(t, strings.contains(head2, "Vary: Accept-Encoding"))
	testing.expect(t, strings.contains(body2, "hello compressible world"))

	refused := compress_request("GET /big HTTP/1.1\r\nHost: x\r\nAccept-Encoding: gzip;q=0\r\n\r\n")
	defer delete(refused)
	head3, _ := split_body(refused)
	testing.expect(t, !strings.contains(head3, "Content-Encoding"))

	small := compress_request("GET /small HTTP/1.1\r\nHost: x\r\nAccept-Encoding: gzip\r\n\r\n")
	defer delete(small)
	head4, body4 := split_body(small)
	testing.expect(t, !strings.contains(head4, "Content-Encoding"))
	testing.expect_value(t, body4, "tiny")

	png := compress_request("GET /png HTTP/1.1\r\nHost: x\r\nAccept-Encoding: gzip\r\n\r\n")
	defer delete(png)
	head5, _ := split_body(png)
	testing.expect(t, !strings.contains(head5, "Content-Encoding"))

	disabled := compress_request("GET /big HTTP/1.1\r\nHost: x\r\nAccept-Encoding: gzip\r\n\r\n", false)
	defer delete(disabled)
	head6, _ := split_body(disabled)
	testing.expect(t, !strings.contains(head6, "Content-Encoding"))
	testing.expect(t, !strings.contains(head6, "Vary: Accept-Encoding"))
}
