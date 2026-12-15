// Response helpers for server endpoints (API routes).
// Headers are allocated with the current allocator; inside a request handler
// that is the request-scoped arena, which stays alive until the response has
// been serialized.
package server

respond_text :: proc(
	res: ^Response,
	status: int,
	body: string,
	content_type := "text/plain; charset=utf-8",
) {
	headers := make([]Header, 1)
	headers[0] = Header{name = "Content-Type", value = content_type}
	res.status = status
	res.headers = headers
	res.body = transmute([]u8)body
}

respond_json :: proc(res: ^Response, status: int, body: string) {
	respond_text(res, status, body, "application/json; charset=utf-8")
}
