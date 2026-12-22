// Sans-io HTTP/1.1 connection core.
//
// No sockets, no threads, no clock reads, no callbacks into the network layer.
// A host adapter feeds received bytes into `conn_feed`, drains
// `conn_pending_output` / `conn_consume_output`, and closes the transport when
// `conn_finished` is true. The same core can be driven by native nbio, a
// browser/test transport, or deterministic simulation.
package server

import "core:mem"
import "core:strings"
import "core:io"
import "core:compress/deflate"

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

@(private = "file")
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

Parsed_Head :: struct {
	ok:            bool,
	err_status:    int,
	method:        Method,
	target:        string,
	path:          string,
	query:         string,
	minor_version: int,
	body_len:      int,
	keep_alive:    bool,
	head_total:    int,
	has_chunked:   bool,
}

ascii_lower :: proc(c: u8) -> u8 {
	return c >= 'A' && c <= 'Z' ? c + 32 : c
}

eq_ignore_case :: proc(a, b: string) -> bool {
	if len(a) != len(b) do return false
	for i in 0..<len(a) {
		if ascii_lower(a[i]) != ascii_lower(b[i]) do return false
	}
	return true
}

header_get :: proc(headers: []Header, name: string) -> (string, bool) {
	for h in headers {
		if eq_ignore_case(h.name, name) do return h.value, true
	}
	return "", false
}

trim_ows :: proc(data: []u8) -> []u8 {
	lo := 0
	hi := len(data)
	for lo < hi && (data[lo] == ' ' || data[lo] == '\t') do lo += 1
	for hi > lo && (data[hi - 1] == ' ' || data[hi - 1] == '\t') do hi -= 1
	return data[lo:hi]
}

find_crlf :: proc(data: []u8, start: int) -> int {
	for i := start; i + 1 < len(data); i += 1 {
		if data[i] == '\r' && data[i + 1] == '\n' do return i
	}
	return -1
}

find_head_end :: proc(data: []u8) -> int {
	if len(data) < 4 do return -1
	for i := 0; i + 3 < len(data); i += 1 {
		if data[i] == '\r' && data[i + 1] == '\n' && data[i + 2] == '\r' && data[i + 3] == '\n' {
			return i
		}
	}
	return -1
}

method_from_string :: proc(s: string) -> Method {
	switch s {
	case "GET":     return .GET
	case "HEAD":    return .HEAD
	case "POST":    return .POST
	case "PUT":     return .PUT
	case "DELETE":  return .DELETE
	case "PATCH":   return .PATCH
	case "OPTIONS": return .OPTIONS
	}
	return .Unknown
}

contains_token_ci :: proc(value: string, token: string) -> bool {
	i := 0
	for i <= len(value) {
		start := i
		for i < len(value) && value[i] != ',' do i += 1
		part := value[start:i]
		// trim ASCII spaces/tabs
		lo := 0
		hi := len(part)
		for lo < hi && (part[lo] == ' ' || part[lo] == '\t') do lo += 1
		for hi > lo && (part[hi - 1] == ' ' || part[hi - 1] == '\t') do hi -= 1
		if eq_ignore_case(part[lo:hi], token) do return true
		i += 1 // skip comma
	}
	return false
}

parse_content_length :: proc(s: string) -> int {
	if len(s) == 0 do return -1
	value := 0
	for i in 0..<len(s) {
		c := s[i]
		if c < '0' || c > '9' do return -1
		if value > (max(int) - 9) / 10 do return -1
		value = value * 10 + int(c - '0')
	}
	return value
}

parse_request_head :: proc(conn: ^Connection, data: []u8, head_start: int) -> Parsed_Head {
	out := Parsed_Head{}
	out.err_status = 400

	clear(&conn.headers)

	line_end := find_crlf(data, 0)
	if line_end < 0 || line_end > head_start do return out

	line := string(data[:line_end])
	sp1 := -1
	sp2 := -1
	for i in 0..<len(line) {
		if line[i] == ' ' {
			if sp1 < 0 {
				sp1 = i
			} else {
				sp2 = i
				break
			}
		}
	}
	if sp1 <= 0 || sp2 < 0 || sp2 + 1 >= len(line) do return out
	if sp1 + 1 >= sp2 do return out

	method := method_from_string(line[:sp1])
	if method == .Unknown do return out
	target := line[sp1 + 1:sp2]
	version := line[sp2 + 1:]
	if len(version) != 8 || version[:7] != "HTTP/1." do return out
	minor := int(version[7] - '0')
	if minor != 0 && minor != 1 do return out

	content_length := -1
	chunked := false
	conn_close := false
	conn_keep_alive := false

	pos := line_end + 2
	for pos < head_start {
		le := find_crlf(data, pos)
		if le < 0 || le > head_start do return out
		hline := data[pos:le]
		if len(hline) == 0 do break

		colon := -1
		for i in 0..<len(hline) {
			if hline[i] == ':' {
				colon = i
				break
			}
		}
		if colon <= 0 do return out

		name := string(hline[:colon])
		value_bytes := trim_ows(hline[colon + 1:])
		value := string(value_bytes)

		if eq_ignore_case(name, "Content-Length") {
			cl := parse_content_length(value)
			if cl < 0 do return out
			if content_length >= 0 && content_length != cl do return out
			content_length = cl
		} else if eq_ignore_case(name, "Transfer-Encoding") {
			if contains_token_ci(value, "chunked") do chunked = true
		} else if eq_ignore_case(name, "Connection") {
			if contains_token_ci(value, "close") do conn_close = true
			if contains_token_ci(value, "keep-alive") do conn_keep_alive = true
		}

		append(&conn.headers, Header{name = name, value = value})
		pos = le + 2
	}

	if content_length < 0 do content_length = 0
	if content_length > conn.max_body {
		out.err_status = 413
		return out
	}
	if chunked {
		out.err_status = 501
		return out
	}

	keep_alive := minor == 1
	if minor == 0 do keep_alive = conn_keep_alive
	if conn_close do keep_alive = false

	path := target
	query := ""
	for i in 0..<len(target) {
		if target[i] == '?' {
			path = target[:i]
			query = target[i + 1:]
			break
		}
	}

	out.ok = true
	out.err_status = 0
	out.method = method
	out.target = target
	out.path = path
	out.query = query
	out.minor_version = minor
	out.body_len = content_length
	out.keep_alive = keep_alive
	out.head_total = head_start + 4
	out.has_chunked = chunked
	return out
}

// ------------------------------------------------------------ response -

status_text :: proc(status: int) -> string {
	switch status {
	case 200: return "OK"
	case 201: return "Created"
	case 202: return "Accepted"
	case 204: return "No Content"
	case 301: return "Moved Permanently"
	case 302: return "Found"
	case 303: return "See Other"
	case 304: return "Not Modified"
	case 307: return "Temporary Redirect"
	case 308: return "Permanent Redirect"
	case 400: return "Bad Request"
	case 401: return "Unauthorized"
	case 403: return "Forbidden"
	case 404: return "Not Found"
	case 405: return "Method Not Allowed"
	case 413: return "Payload Too Large"
	case 431: return "Request Header Fields Too Large"
	case 500: return "Internal Server Error"
	case 501: return "Not Implemented"
	}
	return "Unknown"
}

append_str :: proc(buf: ^[dynamic]u8, s: string) {
	append(buf, ..transmute([]u8)s)
}

append_hex :: proc(buf: ^[dynamic]u8, value: int) {
	v := value
	if v <= 0 {
		append(buf, '0')
		return
	}
	tmp: [32]u8
	n := 0
	hex := "0123456789abcdef"
	for v > 0 {
		tmp[n] = hex[v & 15]
		n += 1
		v >>= 4
	}
	for i := n - 1; i >= 0; i -= 1 {
		append(buf, tmp[i])
	}
}

append_int :: proc(buf: ^[dynamic]u8, value: int) {
	v := value
	if v < 0 {
		append(buf, '-')
		v = -v
	}
	if v == 0 {
		append(buf, '0')
		return
	}
	tmp: [24]u8
	n := 0
	for v > 0 {
		tmp[n] = u8('0' + v % 10)
		n += 1
		v /= 10
	}
	for i := n - 1; i >= 0; i -= 1 {
		append(buf, tmp[i])
	}
}


GZIP_MIN_SIZE :: 512

header_contains_no_transform :: proc(headers: []Header) -> bool {
	cc, ok := header_get(headers, "Cache-Control")
	if !ok do return false
	low := strings.to_lower(cc)
	defer delete(low)
	return strings.contains(low, "no-transform")
}

accepts_gzip :: proc(headers: []Header) -> bool {
	ae, ok := header_get(headers, "Accept-Encoding")
	if !ok || len(ae) == 0 do return false
	pos := 0
	for pos <= len(ae) {
		start := pos
		for pos < len(ae) && ae[pos] != ',' do pos += 1
		part := strings.trim_space(ae[start:pos])
		if len(part) >= 4 && eq_ignore_case(part[:4], "gzip") {
			if len(part) == 4 do return true
			if part[4] == ';' {
				// Honour q=0 (explicit refusal); other parameters are ignored.
				rest := strings.trim_space(part[5:])
				qzero := strings.has_prefix(strings.to_lower(rest), "q=0")
				if !qzero do return true
			}
		}
		if pos >= len(ae) do break
		pos += 1
	}
	return false
}

is_compressible_type :: proc(content_type: string) -> bool {
	ct := content_type
	for i in 0 ..< len(ct) {
		if ct[i] == ';' {
			ct = ct[:i]
			break
		}
	}
	ct = strings.trim_space(ct)
	if len(ct) == 0 do return false
	if len(ct) >= 5 && eq_ignore_case(ct[:5], "text/") do return true
	if eq_ignore_case(ct, "application/javascript") || eq_ignore_case(ct, "application/x-javascript") do return true
	if eq_ignore_case(ct, "application/json") || eq_ignore_case(ct, "application/xml") do return true
	if eq_ignore_case(ct, "application/xhtml+xml") || eq_ignore_case(ct, "image/svg+xml") do return true
	if eq_ignore_case(ct, "application/wasm") do return true
	return false
}

// Gunzip a precompressed embedded asset (used when a client asks for identity
// encoding while the build only embeds the gzip representation).
gunzip_bytes :: proc(data: []u8, allocator := context.allocator) -> (out: []u8, ok: bool) {
	if len(data) < 18 do return nil, false
	buf := make([dynamic]u8, 0, len(data) * 2, allocator)
	err := deflate.decompress_gzip_from_bytes(&buf, data, -1, {}, allocator)
	if err != nil do return nil, false
	return buf[:], true
}

compress_response :: proc(req: ^Request, res: ^Response, conn: ^Connection, out: ^[dynamic]u8) -> bool {
	if !conn.compress || res.stream do return false
	if res.status == 0 do res.status = 200
	if _, has_ce := header_get(res.headers, "Content-Encoding"); has_ce do return false
	if header_contains_no_transform(res.headers) do return false
	ct, has_ct := header_get(res.headers, "Content-Type")
	if !has_ct || !is_compressible_type(ct) do return false
	// Vary is set even for 304/HEAD/identity so caches negotiate correctly.
	if _, has_vary := header_get(res.headers, "Vary"); !has_vary do res.vary_encoding = true
	if res.status == 204 || res.status == 304 || req.method == .HEAD do return false
	if res.body == nil || len(res.body) < GZIP_MIN_SIZE do return false
	if !accepts_gzip(req.headers) do return false
	err := deflate.compress_gzip_to_dynamic(out, res.body, .Default, {}, conn.allocator)
	if err != nil do return false
	if len(out^) == 0 || len(out^) >= len(res.body) do return false
	res.gzip = true
	return true
}

Html_Stream_State :: struct {
	data: []u8,
	pos: int,
	chunk_size: int,
}

html_stream_next :: proc(user: rawptr, allocator: mem.Allocator) -> (chunk: []u8, done: bool, failed: bool) {
	_ = allocator
	st := cast(^Html_Stream_State)user
	if st == nil do return nil, true, false
	if st.pos >= len(st.data) do return nil, true, false
	end := st.pos + st.chunk_size
	if end > len(st.data) do end = len(st.data)
	chunk = st.data[st.pos:end]
	st.pos = end
	return chunk, st.pos >= len(st.data), false
}

html_stream_release :: proc(user: rawptr, allocator: mem.Allocator) {
	st := cast(^Html_Stream_State)user
	if st == nil do return
	if st.data != nil do delete(st.data, allocator)
	free(st, allocator)
}

// Send an HTML response as a chunked stream. The HTML is already rendered by the
// generated SSR code; the producer emits it in bounded chunks and optionally gzips
// it once for clients that accept gzip.
respond_html_stream :: proc(req: ^Request, res: ^Response, html: string, status: int, headers: []Header) {
	allocator := res.allocator
	if allocator.procedure == nil do allocator = context.allocator
	raw := transmute([]u8)html
	out_bytes: []u8
	gzipped := false
	if accepts_gzip(req.headers) && len(raw) > 0 {
		buf := make([dynamic]u8, 0, len(raw) / 2 + 64, allocator)
		err := deflate.compress_gzip_to_dynamic(&buf, raw, .Default, {}, allocator)
		if err == nil && len(buf) > 0 {
			out_bytes = make([]u8, len(buf), allocator)
			copy(out_bytes, buf[:])
			gzipped = true
		}
		delete(buf)
	}
	if !gzipped {
		out_bytes = make([]u8, len(raw), allocator)
		copy(out_bytes, raw)
	}
	state := new(Html_Stream_State, allocator)
	state.data = out_bytes
	state.pos = 0
	state.chunk_size = 16 * 1024
	res.status = status
	res.headers = headers
	if gzipped {
		set_header(res, "Content-Encoding", "gzip")
		set_header(res, "Vary", "Accept-Encoding")
	}
	// Emit a small first chunk synchronously (head for identity HTML, 4KB for
	// gzip) so the transport can write it before pumping the remaining body.
	if !gzipped {
		if idx := strings.index(html, "</head>"); idx >= 0 {
			cut := idx + len("</head>")
			if cut > 0 && cut <= len(out_bytes) {
				state.pos = cut
				res.body = out_bytes[:cut]
			}
		}
	} else if len(out_bytes) > 4096 {
		state.pos = 4096
		res.body = out_bytes[:4096]
	}
	res.stream = true
	res.stream_next = html_stream_next
	res.stream_user = rawptr(state)
	res.stream_release = html_stream_release
}

Deferred_Html_State :: struct {
	inner_user:    rawptr,
	inner_next:    Stream_Next,
	inner_release: proc(user: rawptr, allocator: mem.Allocator),
	gzip:          bool,
	inner_done:    bool,
	gzip_ready:    bool,
	gzip_done:     bool,
	writer:        deflate.Writer,
	buf:           [dynamic]u8,
}

deferred_gzip_sink :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	_ = offset
	_ = whence
	if mode == .Write {
		st := cast(^Deferred_Html_State)stream_data
		if st != nil && len(p) > 0 do append(&st.buf, ..p)
		return i64(len(p)), nil
	}
	return 0, io.Error.Unsupported
}

deferred_html_next :: proc(user: rawptr, allocator: mem.Allocator) -> (chunk: []u8, done: bool, failed: bool) {
	st := cast(^Deferred_Html_State)user
	if st == nil do return nil, true, false
	if st.inner_done {
		if st.gzip && st.gzip_ready && !st.gzip_done {
			clear(&st.buf)
			if err := deflate.writer_finish(&st.writer); err != nil do return nil, true, true
			st.gzip_done = true
			if len(st.buf) > 0 do return st.buf[:], true, false
		}
		return nil, true, false
	}
	raw, inner_done, inner_failed := st.inner_next(st.inner_user, allocator)
	if inner_failed do return nil, true, true
	if inner_done do st.inner_done = true
	if !st.gzip {
		if len(raw) == 0 {
			if inner_done do return nil, true, false
			return nil, false, false
		}
		return raw, inner_done, false
	}
	if !st.gzip_ready {
		if err := deflate.writer_init(&st.writer, io.Writer{data = rawptr(st), procedure = deferred_gzip_sink}, .Gzip, .Default, {}, allocator); err != nil do return nil, true, true
		st.gzip_ready = true
	}
	clear(&st.buf)
	if len(raw) > 0 {
		if _, err := deflate.writer_write(&st.writer, raw); err != nil do return nil, true, true
	}
	if inner_done {
		if err := deflate.writer_finish(&st.writer); err != nil do return nil, true, true
		st.gzip_done = true
	} else if len(raw) > 0 {
		if err := deflate.writer_flush(&st.writer); err != nil do return nil, true, true
	}
	if len(st.buf) == 0 {
		if inner_done do return nil, true, false
		return nil, false, false
	}
	return st.buf[:], inner_done, false
}

deferred_html_release :: proc(user: rawptr, allocator: mem.Allocator) {
	st := cast(^Deferred_Html_State)user
	if st == nil do return
	if st.gzip_ready {
		deflate.writer_destroy(&st.writer)
		st.gzip_ready = false
	}
	delete(st.buf)
	if st.inner_release != nil do st.inner_release(st.inner_user, allocator)
	free(st, allocator)
}

// Progressive HTML streaming: send `prefix` immediately, then pump raw HTML chunks
// from `next`/`state` (each gzip-compressed as a gzip member when negotiated).
respond_html_stream_deferred :: proc(
	req: ^Request,
	res: ^Response,
	prefix: string,
	status: int,
	headers: []Header,
	state: rawptr,
	next: Stream_Next,
	release: proc(user: rawptr, allocator: mem.Allocator),
) {
	allocator := res.allocator
	if allocator.procedure == nil do allocator = context.allocator
	gzipped := accepts_gzip(req.headers)
	res.status = status
	res.headers = headers
	if gzipped {
		set_header(res, "Content-Encoding", "gzip")
		set_header(res, "Vary", "Accept-Encoding")
	}
	wrapper := new(Deferred_Html_State, allocator)
	wrapper.inner_user = state
	wrapper.inner_next = next
	wrapper.inner_release = release
	wrapper.gzip = gzipped
	initial: []u8 = nil
	if gzipped {
		if err := deflate.writer_init(&wrapper.writer, io.Writer{data = rawptr(wrapper), procedure = deferred_gzip_sink}, .Gzip, .Default, {}, allocator); err != nil {
			free(wrapper, allocator)
			res.status = 500
			res.body = transmute([]u8)string("stream init failed")
			return
		}
		wrapper.gzip_ready = true
		clear(&wrapper.buf)
		if len(prefix) > 0 {
			raw := transmute([]u8)prefix
			if _, err := deflate.writer_write(&wrapper.writer, raw); err != nil {
				deflate.writer_destroy(&wrapper.writer)
				free(wrapper, allocator)
				res.status = 500
				res.body = transmute([]u8)string("stream encode failed")
				return
			}
		}
		if err := deflate.writer_flush(&wrapper.writer); err == nil && len(wrapper.buf) > 0 {
			initial = make([]u8, len(wrapper.buf), allocator)
			copy(initial, wrapper.buf[:])
		}
		clear(&wrapper.buf)
	} else if len(prefix) > 0 {
		raw := transmute([]u8)prefix
		initial = make([]u8, len(raw), allocator)
		copy(initial, raw)
	}
	res.stream = true
	res.keep_request_scope = true
	res.body = initial
	res.stream_next = deferred_html_next
	res.stream_user = rawptr(wrapper)
	res.stream_release = deferred_html_release
}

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
