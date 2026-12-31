// Sans-io HTTP/1.1 connection core.
//
// No sockets, no threads, no clock reads, no callbacks into the network layer.
// A host adapter feeds received bytes into `conn_feed`, drains
// `conn_pending_output` / `conn_consume_output`, and closes the transport when
// `conn_finished` is true. The same core can be driven by native nbio, a
// browser/test transport, or deterministic simulation.
package server

import "core:mem"

MAX_HEAD_DEFAULT :: 16 * 1024
MAX_BODY_DEFAULT :: 8 * 1024 * 1024

Header :: struct {
	name:  string,
	value: string,
}

// Incremental streaming producer used with Response.stream. The producer returns
// the next chunk (borrowed until the next call), whether the stream is finished,
// and whether an error occurred. Returned chunks are framed by the HTTP core.
Stream_Next :: #type proc(user: rawptr, allocator: mem.Allocator) -> (chunk: []u8, done: bool, failed: bool)

Method :: enum {
	Unknown,
	GET,
	HEAD,
	POST,
	PUT,
	DELETE,
	PATCH,
	OPTIONS,
}

Request :: struct {
	method:        Method,
	target:        string,
	path:          string,
	query:         string,
	minor_version: int,
	headers:       []Header,
	body:          []byte,
	keep_alive:    bool,
	// Request-scoped locals set by middleware and readable by routes/endpoints.
	locals:        map[string]string,
	// Peer IP address captured by a host adapter (empty for sans-io tests).
	remote_addr:   string,
}

Response :: struct {
	status:  int,
	headers: []Header,
	body:    []byte,
	// Force the connection to close after this response (in addition to
	// HTTP/1.0 / Connection: close rules).
	close: bool,
	// Send the headers and body without Content-Length and keep the connection
	// open after the body: a close-delimited stream (SSE, logs, ...). The
	// transport closes the socket when the peer disconnects or the server stops.
	stream: bool,
	// Set by the HTTP core after content-encoding negotiation.
	gzip: bool,
	vary_encoding: bool,
	// Optional incremental producer for finite chunked streaming responses.
	stream_next: Stream_Next,
	stream_user: rawptr,
	stream_release: proc(user: rawptr, allocator: mem.Allocator),
	// Keep the request-scoped arena/hook alive until the stream finishes.
	keep_request_scope: bool,
	// Optional lifecycle callbacks for deferred stream producers. `scope_begin`
	// runs before each stream_next call and `scope_end` right after (for request
	// tracing); `stream_finish` runs once when the stream ends or the connection
	// closes, even if the producer never ran.
	stream_scope_begin: proc(user: rawptr),
	stream_scope_end:   proc(user: rawptr),
	stream_finish:      proc(user: rawptr),
	stream_finish_user: rawptr,
	// Persistent allocator owned by the connection (valid after the handler returns).
	allocator: mem.Allocator,
}

Handler :: #type proc(user: rawptr, req: ^Request, res: ^Response)

// Optional per-request lifecycle hooks. The adapter/server layer uses them to
// establish e.g. a request-scoped arena (context.allocator) and capability env
// (context.user_ptr) around one handler call. `enter` returns the allocator and
// user pointer to install for the handler; `leave` runs after the response has
// been serialized into the connection's output buffer.
Request_Hooks :: struct {
	user:  rawptr,
	enter: proc(user: rawptr, req: ^Request) -> (allocator: mem.Allocator, user_ptr: rawptr, ok: bool),
	leave: proc(user: rawptr, req: ^Request),
}

Conn_State :: enum { Open, Closed }

Connection :: struct {
	allocator:    mem.Allocator,
	in_buf:       [dynamic]u8,
	out_buf:      [dynamic]u8,
	headers:      [dynamic]Header,
	state:        Conn_State,
	streaming:    bool,
	stream_finite: bool,
	stream_next:  Stream_Next,
	stream_user:  rawptr,
	stream_release: proc(user: rawptr, allocator: mem.Allocator),
	stream_released: bool,
	stream_done:  bool,
	stream_scope_begin: proc(user: rawptr),
	stream_scope_end:   proc(user: rawptr),
	stream_finish:      proc(user: rawptr),
	stream_finish_user: rawptr,
	stream_finish_called: bool,
	pending_leave: bool,
	pending_leave_req: Request,
	compress:     bool,
	handler:      Handler,
	handler_user: rawptr,
	hooks:        Request_Hooks,
	max_head:     int,
	max_body:     int,
}

conn_call_stream_finish :: proc(conn: ^Connection) {
	if conn.stream_finish != nil && !conn.stream_finish_called {
		conn.stream_finish_called = true
		conn.stream_finish(conn.stream_finish_user)
	}
}

conn_init :: proc(
	conn: ^Connection,
	allocator := context.allocator,
	handler: Handler = nil,
	handler_user: rawptr = nil,
) {
	conn^ = Connection{}
	conn.allocator = allocator
	conn.in_buf = make([dynamic]u8, allocator)
	conn.out_buf = make([dynamic]u8, allocator)
	conn.headers = make([dynamic]Header, allocator)
	conn.state = .Open
	conn.handler = handler
	conn.handler_user = handler_user
	conn.max_head = MAX_HEAD_DEFAULT
	conn.max_body = MAX_BODY_DEFAULT
	conn.compress = true
}

conn_leave_deferred :: proc(conn: ^Connection) {
	if conn.pending_leave {
		conn.pending_leave = false
		if conn.hooks.leave != nil {
			conn.hooks.leave(conn.hooks.user, &conn.pending_leave_req)
		}
	}
}

conn_destroy :: proc(conn: ^Connection) {
	if conn.streaming && !conn.stream_released && conn.stream_release != nil {
		conn.stream_release(conn.stream_user, conn.allocator)
		conn.stream_released = true
	}
	conn_call_stream_finish(conn)
	conn_leave_deferred(conn)
	delete(conn.in_buf)
	delete(conn.out_buf)
	delete(conn.headers)
	conn^ = {}
}

// Feed received bytes. Returns false once the connection is closed.
conn_feed :: proc(conn: ^Connection, data: []u8) -> bool {
	if conn.state == .Closed do return false
	if conn.streaming do return true
	if len(data) > 0 {
		append(&conn.in_buf, ..data)
	}
	conn_process(conn)
	return conn.state == .Open
}

// Peer closed / EOF: no more input will arrive.
conn_eof :: proc(conn: ^Connection) {
	if conn.streaming && !conn.stream_released && conn.stream_release != nil {
		conn.stream_release(conn.stream_user, conn.allocator)
		conn.stream_released = true
	}
	conn_call_stream_finish(conn)
	conn_leave_deferred(conn)
	if conn.state == .Open {
		conn.state = .Closed
	}
}

// Pending response bytes to hand to the transport. The slice is borrowed until
// the next call that mutates the connection; call conn_consume_output after the
// transport accepted `n` bytes.
conn_pending_output :: proc(conn: ^Connection) -> []u8 {
	return conn.out_buf[:]
}

conn_consume_output :: proc(conn: ^Connection, n: int) {
	if n <= 0 do return
	if n >= len(conn.out_buf) {
		clear(&conn.out_buf)
		return
	}
	remaining := len(conn.out_buf) - n
	mem.copy(rawptr(&conn.out_buf[0]), rawptr(&conn.out_buf[n]), remaining)
	resize(&conn.out_buf, remaining)
}

// True when the connection is closed and every output byte was consumed.
conn_finished :: proc(conn: ^Connection) -> bool {
	return conn.state == .Closed && len(conn.out_buf) == 0
}

conn_is_closed :: proc(conn: ^Connection) -> bool {
	return conn.state == .Closed
}

conn_is_streaming :: proc(conn: ^Connection) -> bool {
	return conn.streaming && !conn.stream_done
}

// Pull one chunk from a finite streaming producer and frame it into out_buf.
// Returns true when the connection has pending output (or state changed) and the
// adapter should flush; false when there is no producer work to do.
conn_stream_pump :: proc(conn: ^Connection, allocator := context.allocator) -> bool {
	if conn == nil || !conn.streaming || conn.stream_done || conn.stream_next == nil do return false
	if conn.stream_scope_begin != nil do conn.stream_scope_begin(conn.stream_finish_user)
	chunk, done, failed := conn.stream_next(conn.stream_user, allocator)
	if conn.stream_scope_end != nil do conn.stream_scope_end(conn.stream_finish_user)
	if failed {
		// Terminate the chunked framing cleanly even when the producer fails.
		append_str(&conn.out_buf, "0\r\n\r\n")
		conn.stream_done = true
		conn.streaming = false
		conn.state = .Closed
		if conn.stream_release != nil && !conn.stream_released {
			conn.stream_release(conn.stream_user, allocator)
			conn.stream_released = true
		}
		conn_call_stream_finish(conn)
		conn_leave_deferred(conn)
		return true
	}
	if len(chunk) > 0 {
		append_hex(&conn.out_buf, len(chunk))
		append_str(&conn.out_buf, "\r\n")
		append(&conn.out_buf, ..chunk)
		append_str(&conn.out_buf, "\r\n")
	}
	if done {
		append_str(&conn.out_buf, "0\r\n\r\n")
		conn.stream_done = true
		conn.streaming = false
		if conn.stream_finite {
			conn.state = .Closed
		}
		if conn.stream_release != nil && !conn.stream_released {
			conn.stream_release(conn.stream_user, allocator)
			conn.stream_released = true
		}
		conn_call_stream_finish(conn)
		conn_leave_deferred(conn)
	}
	return true
}

// -------------------------------------------------------------- parsing -
