package tests

import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import hg "../core"
import server "../server"
import server_native "../server/native"

Native_Test_State :: struct {
	calls:     int,
	saw_scope: bool,
}

native_test_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	st := cast(^Native_Test_State)user
	st.calls += 1
	if context.user_ptr != nil {
		env := hg.get_env()
		if env.current_scope != nil do st.saw_scope = true
		// A request-scoped signal should be creatable and disposed at leave.
		_ = hg.create_signal(1)
	}
	if req.path == "/ping" {
		res.status = 200
		res.body = transmute([]u8)string("pong")
	} else {
		res.status = 404
		res.body = transmute([]u8)string("not found")
	}
}

native_server_thread :: proc(adapter: ^server_native.Native_Adapter) {
	_ = server_native.native_adapter_run(adapter)
}

@(test)
test_native_server_serves_http_over_loopback :: proc(t: ^testing.T) {
	PORT :: 43129
	endpoint := net.Endpoint{address = net.IP4_Loopback, port = PORT}

	state := Native_Test_State{}
	adapter: server_native.Native_Adapter
	server_native.native_adapter_init(&adapter, endpoint, native_test_handler, rawptr(&state), context.allocator)
	defer server_native.native_adapter_destroy(&adapter)

	th := thread.create_and_start_with_poly_data(&adapter, native_server_thread)

	// Wait for the listener to come up.
	sock: net.TCP_Socket
	derr: net.Network_Error
	for _ in 0..<500 {
		sock, derr = net.dial_tcp_from_endpoint(endpoint)
		if derr == nil do break
		time.sleep(2 * time.Millisecond)
	}
	if derr != nil {
		server_native.native_adapter_stop(&adapter)
		thread.join(th)
		thread.destroy(th)
		testing.expect(t, false, "could not connect to native server")
		return
	}
	defer net.close(net.Any_Socket(sock))

	req := "GET /ping HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
	sent, serr := net.send_tcp(sock, transmute([]u8)string(req))
	testing.expect_value(t, serr, nil)
	testing.expect_value(t, sent, len(req))

	buf: [512]u8
	total := 0
	for total < len(buf) {
		n, rerr := net.recv_tcp(sock, buf[total:])
		if rerr != nil do break
		if n <= 0 do break
		total += n
		if strings.contains(string(buf[:total]), "\r\n\r\npong") do break
	}

	resp := string(buf[:total])
	expect_true(t, strings.has_prefix(resp, "HTTP/1.1 200 OK\r\n"))
	expect_true(t, strings.contains(resp, "Content-Length: 4\r\n"))
	expect_true(t, strings.has_suffix(resp, "\r\n\r\npong"))

	server_native.native_adapter_stop(&adapter)
	thread.join(th)
	thread.destroy(th)

	testing.expect_value(t, state.calls, 1)
	expect_true(t, state.saw_scope)
}
