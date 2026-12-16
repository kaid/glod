// Native (non-Wasm) Net_Capability for SSR prefetch.
//
// MVP: performs a blocking HTTP/1.1 request on the calling thread (http://
// only), parses Content-Length/close-delimited response and invokes the
// callback BEFORE returning. core.Resource supports synchronous completion,
// so SSR setup sees the loaded data immediately.
#+build !js
package driver_native

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:nbio"
import "core:strings"
import hg "../../core"

net_capability :: proc() -> hg.Net_Capability {
	return hg.Net_Capability{
		data   = nil,
		fetch  = blocking_fetch,
		cancel = blocking_cancel,
	}
}

blocking_cancel :: proc(cap: ^hg.Net_Capability, handle: hg.Task_Handle) {
	_ = cap
	_ = handle
}

http_request :: proc(options: hg.Fetch_Options) -> (body: []u8, err: string) {
	url := options.url
	if !strings.has_prefix(url, "http://") {
		return nil, "only http:// URLs are supported by the native client"
	}
	rest := url[7:]
	slash := strings.index(rest, "/")
	hostport := slash >= 0 ? rest[:slash] : rest
	path := slash >= 0 ? rest[slash:] : "/"
	if len(hostport) == 0 do return nil, "empty URL host"
	if strings.index(hostport, ":") < 0 {
		hostport = strings.concatenate([]string{hostport, ":80"})
	}

	sock, derr := net.dial_tcp_from_hostname_and_port_string(hostport)
	if derr != nil {
		return nil, fmt.aprintf("dial failed: %v", derr)
	}
	defer net.close(net.Any_Socket(sock))

	method := "GET"
	#partial switch options.method {
	case .POST:   method = "POST"
	case .PUT:    method = "PUT"
	case .DELETE: method = "DELETE"
	case .PATCH:  method = "PATCH"
	}

	req := strings.builder_make()
	strings.write_string(&req, method)
	strings.write_byte(&req, ' ')
	strings.write_string(&req, path)
	strings.write_string(&req, " HTTP/1.1\r\nHost: ")
	strings.write_string(&req, hostport)
	strings.write_string(&req, "\r\nConnection: close\r\nContent-Length: ")
	fmt.sbprintf(&req, "%d", len(options.body))
	strings.write_string(&req, "\r\n")
	for h in options.headers {
		strings.write_string(&req, h.name)
		strings.write_string(&req, ": ")
		strings.write_string(&req, h.value)
		strings.write_string(&req, "\r\n")
	}
	strings.write_string(&req, "\r\n")
	if len(options.body) > 0 {
		strings.write_bytes(&req, options.body)
	}

	raw_req := transmute([]u8)strings.to_string(req)
	sent := 0
	for sent < len(raw_req) {
		n, serr := net.send_tcp(sock, raw_req[sent:])
		if serr != nil {
			strings.builder_destroy(&req)
			return nil, fmt.aprintf("send failed: %v", serr)
		}
		if n <= 0 {
			strings.builder_destroy(&req)
			return nil, "send failed: closed"
		}
		sent += n
	}
	strings.builder_destroy(&req)

	response := make([dynamic]u8)
	recv_buf: [4096]u8
	recv_err := ""
	for {
		n, rerr := net.recv_tcp(sock, recv_buf[:])
		if n > 0 {
			append(&response, ..recv_buf[:n])
		}
		if rerr != nil {
			if len(response) == 0 {
				recv_err = fmt.aprintf("recv failed: %v", rerr)
			}
			break
		}
		if n <= 0 do break
		if len(response) > 16 * 1024 * 1024 do break
	}
	if len(recv_err) > 0 do return nil, recv_err
	if len(response) == 0 do return nil, "empty response"

	data := response[:]
	sep := strings.index(string(data), "\r\n\r\n")
	if sep < 0 do return nil, "malformed HTTP response"
	head := string(data[:sep])
	line_end := strings.index(head, "\r\n")
	status_line := line_end >= 0 ? head[:line_end] : head
	sp := strings.index(status_line, " ")
	if sp < 0 do return nil, "malformed status line"
	code := 0
	for i in sp + 1..<len(status_line) {
		c := status_line[i]
		if c == ' ' do break
		if c < '0' || c > '9' do return nil, "malformed status code"
		code = code * 10 + int(c - '0')
	}
	if code < 200 || code >= 300 do return nil, fmt.aprintf("HTTP %d", code)
	return data[sep + 4:], ""
}

blocking_fetch :: proc(
	cap: ^hg.Net_Capability,
	scope: ^hg.Scope,
	options: hg.Fetch_Options,
	callback: hg.Fetch_Callback,
	user_data: rawptr,
) -> hg.Task_Handle {
	_ = cap
	_ = scope
	body, err := http_request(options)
	if callback != nil {
		callback(body, err, user_data)
	}
	return hg.Task_Handle(1)
}


// ---------------------------------------------------- non-blocking (nbio) -
// Asynchronous HTTP/1.1 client using nbio operations. The calling thread must
// have an nbio event loop (the native server adapter does). fetch() returns a
// handle immediately; the callback is invoked from the nbio event loop when
// the request completes or is cancelled. Only http:// is supported.

Nbio_HTTP_Stage :: enum { Dial, Send, Recv }

Nbio_HTTP_Request :: struct {
	handle:        u64,
	allocator:     mem.Allocator,
	callback:      hg.Fetch_Callback,
	user_data:     rawptr,
	user_ptr:      rawptr,
	socket:        net.TCP_Socket,
	socket_open:   bool,
	active_op:     ^nbio.Operation,
	stage:         Nbio_HTTP_Stage,
	request_bytes: []u8,
	sent:          int,
	response:      [dynamic]u8,
	recv_buf:      [4096]u8,
	recv_bufs:     [1][]u8,
	done:          bool,
}

@(private = "file")
g_nbio_pending: map[u64]^Nbio_HTTP_Request
@(private = "file")
g_nbio_next_handle: u64 = 1

@(private = "file")
_nbio_ensure_map :: proc() {
	if g_nbio_pending == nil {
		g_nbio_pending = make(map[u64]^Nbio_HTTP_Request, runtime.heap_allocator())
	}
}

nbio_net_capability :: proc() -> hg.Net_Capability {
	return hg.Net_Capability{
		data   = nil,
		fetch  = nbio_fetch,
		cancel = nbio_cancel,
	}
}

@(private = "file")
_nbio_parse_response :: proc(data: []u8) -> (body: []u8, err: string) {
	if len(data) == 0 do return nil, "empty response"
	sep := strings.index(string(data), "\r\n\r\n")
	if sep < 0 do return nil, "malformed HTTP response"
	head := string(data[:sep])
	line_end := strings.index(head, "\r\n")
	status_line := line_end >= 0 ? head[:line_end] : head
	sp := strings.index(status_line, " ")
	if sp < 0 do return nil, "malformed status line"
	code := 0
	for i in sp + 1..<len(status_line) {
		c := status_line[i]
		if c == ' ' do break
		if c < '0' || c > '9' do return nil, "malformed status code"
		code = code * 10 + int(c - '0')
	}
	if code < 200 || code >= 300 do return nil, fmt.aprintf("HTTP %d", code)
	return data[sep + 4:], ""
}

@(private = "file")
_nbio_close_socket :: proc(req: ^Nbio_HTTP_Request) {
	if req.socket_open {
		net.close(net.Any_Socket(req.socket))
		req.socket_open = false
	}
}

@(private = "file")
_nbio_finish :: proc(req: ^Nbio_HTTP_Request, body: []u8, err: string) {
	if req == nil || req.done do return
	req.done = true
	req.active_op = nil
	_nbio_close_socket(req)
	if g_nbio_pending != nil {
		_, _ = delete_key(&g_nbio_pending, req.handle)
	}
	cb := req.callback
	user := req.user_data
	user_ptr := req.user_ptr
	alloc := req.allocator

	context = runtime.default_context()
	prev_user := context.user_ptr
	context.user_ptr = user_ptr
	if cb != nil do cb(body, err, user)
	context.user_ptr = prev_user

	delete(req.response)
	delete(req.request_bytes, alloc)
	free(req, alloc)
}

@(private = "file")
_nbio_start_send :: proc(req: ^Nbio_HTTP_Request) {
	if req.sent >= len(req.request_bytes) {
		req.stage = .Recv
		req.recv_bufs[0] = req.recv_buf[:]
		op := nbio.prep_recv(nbio.Any_Socket(req.socket), req.recv_bufs[:], nbio_recv_cb, all = false, l = nbio.current_thread_event_loop())
		if op == nil {
			_nbio_finish(req, nil, "recv setup failed")
			return
		}
		op.user_data[0] = rawptr(req)
		req.active_op = op
		nbio.exec(op)
		return
	}
	bufs := [1][]u8{req.request_bytes[req.sent:]}
	op := nbio.prep_send(nbio.Any_Socket(req.socket), bufs[:], nbio_send_cb, all = true, l = nbio.current_thread_event_loop())
	if op == nil {
		_nbio_finish(req, nil, "send setup failed")
		return
	}
	op.user_data[0] = rawptr(req)
	req.active_op = op
	nbio.exec(op)
}

@(private = "file")
nbio_dial_cb :: proc(op: ^nbio.Operation) {
	context = runtime.default_context()
	req := cast(^Nbio_HTTP_Request)op.user_data[0]
	if req == nil do return
	req.active_op = nil
	if req.done do return
	if op.dial.err != nil {
		_nbio_finish(req, nil, fmt.aprintf("dial failed: %v", op.dial.err))
		return
	}
	req.socket = op.dial.socket
	req.socket_open = true
	req.stage = .Send
	_nbio_start_send(req)
}

@(private = "file")
nbio_send_cb :: proc(op: ^nbio.Operation) {
	context = runtime.default_context()
	req := cast(^Nbio_HTTP_Request)op.user_data[0]
	if req == nil do return
	req.active_op = nil
	if req.done do return
	if op.send.err != nil {
		_nbio_finish(req, nil, fmt.aprintf("send failed: %v", op.send.err))
		return
	}
	if op.send.sent <= 0 {
		_nbio_finish(req, nil, "send failed: closed")
		return
	}
	req.sent += op.send.sent
	_nbio_start_send(req)
}

@(private = "file")
nbio_recv_cb :: proc(op: ^nbio.Operation) {
	context = runtime.default_context()
	req := cast(^Nbio_HTTP_Request)op.user_data[0]
	if req == nil do return
	req.active_op = nil
	if req.done do return
	if op.recv.received > 0 {
		append(&req.response, ..req.recv_buf[:op.recv.received])
	}
	if len(req.response) > 16 * 1024 * 1024 {
		_nbio_finish(req, nil, "response too large")
		return
	}
	if op.recv.received <= 0 || op.recv.err != nil {
		if op.recv.err != nil && len(req.response) == 0 {
			_nbio_finish(req, nil, fmt.aprintf("recv failed: %v", op.recv.err))
			return
		}
		body, perr := _nbio_parse_response(req.response[:])
		if len(perr) > 0 {
			_nbio_finish(req, nil, perr)
		} else {
			_nbio_finish(req, body, "")
		}
		return
	}
	req.recv_bufs[0] = req.recv_buf[:]
	nop := nbio.prep_recv(nbio.Any_Socket(req.socket), req.recv_bufs[:], nbio_recv_cb, all = false, l = nbio.current_thread_event_loop())
	if nop == nil {
		_nbio_finish(req, nil, "recv setup failed")
		return
	}
	nop.user_data[0] = rawptr(req)
	req.active_op = nop
	nbio.exec(nop)
}

@(private = "file")
_nbio_fail_immediate :: proc(cb: hg.Fetch_Callback, user: rawptr, err: string) -> hg.Task_Handle {
	if cb != nil do cb(nil, err, user)
	return 0
}

nbio_fetch :: proc(
	cap: ^hg.Net_Capability,
	scope: ^hg.Scope,
	options: hg.Fetch_Options,
	callback: hg.Fetch_Callback,
	user_data: rawptr,
) -> hg.Task_Handle {
	_ = cap
	_ = scope
	url := options.url
	if !strings.has_prefix(url, "http://") {
		return _nbio_fail_immediate(callback, user_data, "only http:// URLs are supported by the native client")
	}
	rest := url[7:]
	slash := strings.index(rest, "/")
	hostport := slash >= 0 ? rest[:slash] : rest
	path := slash >= 0 ? rest[slash:] : "/"
	if len(hostport) == 0 {
		return _nbio_fail_immediate(callback, user_data, "empty URL host")
	}
	hp := hostport
	if strings.has_prefix(hp, "localhost") && (len(hp) == 9 || (len(hp) > 9 && hp[9] == ':')) {
		hp = strings.concatenate([]string{"127.0.0.1", hp[9:]}, context.temp_allocator)
	}
	if strings.index(hp, ":") < 0 {
		hp = strings.concatenate([]string{hp, ":80"}, context.temp_allocator)
	}
	endpoint, rerr := net.resolve_ip4(hp)
	if rerr != nil {
		return _nbio_fail_immediate(callback, user_data, fmt.aprintf("dial failed: %v", rerr))
	}

	alloc := runtime.heap_allocator()
	method := "GET"
	#partial switch options.method {
	case .POST:   method = "POST"
	case .PUT:    method = "PUT"
	case .DELETE: method = "DELETE"
	case .PATCH:  method = "PATCH"
	}
	b := strings.builder_make(alloc)
	strings.write_string(&b, method)
	strings.write_byte(&b, ' ')
	strings.write_string(&b, path)
	strings.write_string(&b, " HTTP/1.1\r\nHost: ")
	strings.write_string(&b, hostport)
	strings.write_string(&b, "\r\nConnection: close\r\nContent-Length: ")
	fmt.sbprintf(&b, "%d", len(options.body))
	strings.write_string(&b, "\r\n")
	for h in options.headers {
		strings.write_string(&b, h.name)
		strings.write_string(&b, ": ")
		strings.write_string(&b, h.value)
		strings.write_string(&b, "\r\n")
	}
	strings.write_string(&b, "\r\n")
	if len(options.body) > 0 do strings.write_bytes(&b, options.body)
	req_bytes := transmute([]u8)strings.to_string(b)

	_nbio_ensure_map()
	handle := g_nbio_next_handle
	g_nbio_next_handle += 1
	if g_nbio_next_handle == 0 do g_nbio_next_handle = 1

	req := new(Nbio_HTTP_Request, alloc)
	req^ = Nbio_HTTP_Request{
		handle        = handle,
		allocator     = alloc,
		callback      = callback,
		user_data     = user_data,
		user_ptr      = context.user_ptr,
		stage         = .Dial,
		request_bytes = req_bytes,
		response      = make([dynamic]u8, alloc),
	}
	g_nbio_pending[handle] = req

	op := nbio.prep_dial(endpoint, nbio_dial_cb, nbio.NO_TIMEOUT, nbio.current_thread_event_loop())
	if op == nil {
		_, _ = delete_key(&g_nbio_pending, handle)
		delete(req.response)
		delete(req.request_bytes, alloc)
		free(req, alloc)
		return _nbio_fail_immediate(callback, user_data, "dial setup failed")
	}
	op.user_data[0] = rawptr(req)
	req.active_op = op
	nbio.exec(op)
	return hg.Task_Handle(handle)
}

nbio_cancel :: proc(cap: ^hg.Net_Capability, handle: hg.Task_Handle) {
	_ = cap
	h := u64(handle)
	if h == 0 || g_nbio_pending == nil do return
	req, ok := g_nbio_pending[h]
	if !ok || req == nil do return
	_, _ = delete_key(&g_nbio_pending, h)
	req.done = true
	op := req.active_op
	req.active_op = nil
	if op != nil do nbio.remove(op)
	_nbio_close_socket(req)
	cb := req.callback
	user := req.user_data
	user_ptr := req.user_ptr
	alloc := req.allocator
	delete(req.response)
	delete(req.request_bytes, alloc)
	free(req, alloc)
	if cb != nil {
		context = runtime.default_context()
		prev_user := context.user_ptr
		context.user_ptr = user_ptr
		cb(nil, "cancelled", user)
		context.user_ptr = prev_user
	}
}
