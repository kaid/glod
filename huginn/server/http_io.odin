// Sans-io HTTP/1.1 connection core.
//
// No sockets, no threads, no clock reads, no callbacks into the network layer.
// A host adapter feeds received bytes into `conn_feed`, drains
// `conn_pending_output` / `conn_consume_output`, and closes the transport when
// `conn_finished` is true. The same core can be driven by native nbio, a
// browser/test transport, or deterministic simulation.
package server

import "core:mem"

serialize_response :: proc(conn: ^Connection, res: ^Response, keep_alive: bool, is_head: bool) {
	status := res.status
	if status == 0 do status = 200
	close_conn := res.close || !keep_alive

	append_str(&conn.out_buf, "HTTP/1.1 ")
	append_int(&conn.out_buf, status)
	append_str(&conn.out_buf, " ")
	append_str(&conn.out_buf, status_text(status))
	append_str(&conn.out_buf, "\r\n")

	for h in res.headers {
		// Let the server own framing headers.
		if eq_ignore_case(h.name, "Content-Length") do continue
		if eq_ignore_case(h.name, "Connection") do continue
		if res.gzip && eq_ignore_case(h.name, "Content-Encoding") do continue
		append_str(&conn.out_buf, h.name)
		append_str(&conn.out_buf, ": ")
		append_str(&conn.out_buf, h.value)
		append_str(&conn.out_buf, "\r\n")
	}
	if res.gzip {
		append_str(&conn.out_buf, "Content-Encoding: gzip\r\n")
	}
	if res.vary_encoding {
		append_str(&conn.out_buf, "Vary: Accept-Encoding\r\n")
	}
	if res.stream {
		// Chunked streaming. With stream_next the core pumps finite chunks and emits
		// the terminating zero chunk; without it the connection stays open (SSE).
		finite := res.stream_next != nil
		append_str(&conn.out_buf, "Transfer-Encoding: chunked\r\n")
		append_str(&conn.out_buf, finite ? "Connection: close\r\n\r\n" : "Connection: keep-alive\r\n\r\n")
		body_allowed := !is_head && status != 204 && status != 304
		if body_allowed && len(res.body) > 0 {
			append_hex(&conn.out_buf, len(res.body))
			append_str(&conn.out_buf, "\r\n")
			append(&conn.out_buf, ..res.body)
			append_str(&conn.out_buf, "\r\n")
		}
		conn.streaming = true
		conn.stream_finite = finite
		conn.stream_next = res.stream_next
		conn.stream_user = res.stream_user
		conn.stream_release = res.stream_release
		conn.stream_released = false
		conn.stream_done = false
		conn.stream_scope_begin = res.stream_scope_begin
		conn.stream_scope_end = res.stream_scope_end
		conn.stream_finish = res.stream_finish
		conn.stream_finish_user = res.stream_finish_user
		conn.stream_finish_called = false
		return
	}

	append_str(&conn.out_buf, "Content-Length: ")
	append_int(&conn.out_buf, len(res.body))
	append_str(&conn.out_buf, "\r\n")
	append_str(&conn.out_buf, "Connection: ")
	append_str(&conn.out_buf, close_conn ? "close" : "keep-alive")
	append_str(&conn.out_buf, "\r\n\r\n")

	body_allowed := !is_head && status != 204 && status != 304
	if body_allowed && len(res.body) > 0 {
		append(&conn.out_buf, ..res.body)
	}

	if close_conn {
		conn.state = .Closed
	}
}

send_error_response :: proc(conn: ^Connection, status: int) {
	body := status_text(status)
	res := Response{status = status, body = transmute([]u8)body, close = true}
	serialize_response(conn, &res, false, false)
}

conn_process :: proc(conn: ^Connection) {
	if conn.streaming do return
	for conn.state == .Open {
		data := conn.in_buf[:]
		head_start := find_head_end(data)
		if head_start < 0 {
			if len(data) > conn.max_head {
				send_error_response(conn, 431)
				clear(&conn.in_buf)
			}
			return
		}

		head := parse_request_head(conn, data, head_start)
		if !head.ok {
			send_error_response(conn, head.err_status)
			return
		}

		total_head := head.head_total
		if len(data) < total_head + head.body_len {
			// Wait for the rest of the body; headers will be reparsed next feed.
			return
		}

		body := data[total_head : total_head + head.body_len]
		req := Request{
			method        = head.method,
			target        = head.target,
			path          = head.path,
			query         = head.query,
			minor_version = head.minor_version,
			headers       = conn.headers[:],
			body          = body,
			keep_alive    = head.keep_alive,
		}

		prev_allocator := context.allocator
		prev_user_ptr := context.user_ptr
		prev_temp_allocator := context.temp_allocator
		hook_allocator := prev_allocator
		hook_user_ptr := prev_user_ptr
		hook_entered := false
		if conn.hooks.enter != nil {
			alloc, up, ok := conn.hooks.enter(conn.hooks.user, &req)
			if ok {
				hook_allocator = alloc
				hook_user_ptr = up
				hook_entered = true
			}
		}
		// NOTE: Odin's implicit `context` is block-scoped; assign in the same
		// block as the handler call (an assignment inside `if { ... }` does not
		// survive past that inner block).
		context.allocator = hook_entered ? hook_allocator : prev_allocator
		context.user_ptr = hook_entered ? hook_user_ptr : prev_user_ptr
		context.temp_allocator = hook_entered ? hook_allocator : prev_temp_allocator

		res := Response{status = 200, allocator = conn.allocator}
		if conn.handler != nil {
			conn.handler(conn.handler_user, &req, &res)
		} else {
			res.status = 404
			res.body = transmute([]u8)string("not found")
		}

		consumed := total_head + head.body_len
		// Content negotiation (gzip) before framing. The temporary compressed
		// buffer is owned by the connection allocator and freed after serialization.
		gz_buf: [dynamic]u8
		if compress_response(&req, &res, conn, &gz_buf) {
			res.body = gz_buf[:]
		}
		// Serialize before compacting: handler may echo slices pointing into in_buf
		// or request-scope memory owned by the hooks.
		serialize_response(conn, &res, head.keep_alive, head.method == .HEAD)
		delete(gz_buf)

		context.allocator = prev_allocator
		context.user_ptr = prev_user_ptr
		context.temp_allocator = prev_temp_allocator
		defer_scope := res.stream && res.stream_next != nil && res.keep_request_scope && hook_entered
		if defer_scope {
			conn.pending_leave = true
			conn.pending_leave_req = req
		} else if conn.hooks.leave != nil {
			conn.hooks.leave(conn.hooks.user, &req)
		}

		remaining := len(data) - consumed
		if remaining > 0 {
			mem.copy(rawptr(&conn.in_buf[0]), rawptr(&conn.in_buf[consumed]), remaining)
			resize(&conn.in_buf, remaining)
		} else {
			clear(&conn.in_buf)
		}
		clear(&conn.headers)
	}
}
