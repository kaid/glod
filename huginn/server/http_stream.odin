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
