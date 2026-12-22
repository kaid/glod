package tests

import "core:fmt"
import "core:net"
import "core:nbio"
import "core:testing"
import "core:thread"
import hg "../core"
import driver_native "../drivers/native"

g_native_test_url: string
g_native_async_url: string
g_native_cancel_url: string

Native_Test_HTTP_Server :: struct {
	listener: net.TCP_Socket,
}

native_test_http_thread :: proc(s: ^Native_Test_HTTP_Server) {
	client, _, err := net.accept_tcp(s.listener)
	if err != nil do return
	defer net.close(net.Any_Socket(client))
	buf: [1024]u8
	_, _ = net.recv_tcp(client, buf[:])
	resp := "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nConnection: close\r\n\r\n41"
	raw := transmute([]u8)string(resp)
	sent := 0
	for sent < len(raw) {
		n, serr := net.send_tcp(client, raw[sent:])
		if serr != nil || n <= 0 do break
		sent += n
	}
}

native_ssr_opts :: proc(src: int) -> hg.Fetch_Options {
	_ = src
	return hg.Fetch_Options{url = g_native_test_url, method = hg.Http_Method.GET}
}

native_ssr_parse :: proc(body: []byte) -> (int, string) {
	if len(body) == 0 do return 0, "empty body"
	value := 0
	for b in body {
		if b < '0' || b > '9' do return 0, "bad body"
		value = value * 10 + int(b - '0')
	}
	return value, ""
}

@(test)
test_native_blocking_net_capability_and_ssr_resource_prefetch :: proc(t: ^testing.T) {
	listener, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	expect_true(t, lerr == nil)
	defer net.close(net.Any_Socket(listener))
	ep, eperr := net.bound_endpoint(net.Any_Socket(listener))
	expect_true(t, eperr == nil)

	srv := Native_Test_HTTP_Server{listener = listener}
	th := thread.create_and_start_with_poly_data(&srv, native_test_http_thread)

	url := fmt.aprintf("http://127.0.0.1:%d/data", ep.port)
	defer delete(url)
	g_native_test_url = url

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)
	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	root := hg.create_scope(nil, context.allocator)
	env.current_scope = root
	defer hg.destroy_scope(root)

	cap := driver_native.net_capability()
	env.net = &cap

	source := hg.create_signal(0)
	prev_allocator := context.allocator
	context.allocator = hg.allocator(root)
	res := hg.create_resource(source, native_ssr_opts, native_ssr_parse)
	context.allocator = prev_allocator

	// Synchronous blocking fetch already completed during setup: SSR can render
	// the loaded data branch immediately.
	testing.expect_value(t, hg.get_untracked(res.loading), false)
	testing.expect_value(t, hg.get_untracked(res.error), "")
	testing.expect_value(t, hg.get_untracked(res.data), 41)

	thread.join(th)
	thread.destroy(th)
}

native_async_opts :: proc(src: int) -> hg.Fetch_Options {
	_ = src
	return hg.Fetch_Options{url = g_native_async_url, method = hg.Http_Method.GET}
}

native_cancel_opts :: proc(src: int) -> hg.Fetch_Options {
	_ = src
	return hg.Fetch_Options{url = g_native_cancel_url, method = hg.Http_Method.GET}
}

@(test)
test_native_nbio_cancel_on_scope_close :: proc(t: ^testing.T) {
	listener, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	expect_true(t, lerr == nil)
	defer net.close(net.Any_Socket(listener))
	ep, eperr := net.bound_endpoint(net.Any_Socket(listener))
	expect_true(t, eperr == nil)
	url := fmt.aprintf("http://127.0.0.1:%d/data", ep.port)
	defer delete(url)
	g_native_cancel_url = url

	expect_true(t, nbio.acquire_thread_event_loop() == nil)
	defer nbio.release_thread_event_loop()

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)
	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	root := hg.create_scope(nil, context.allocator)
	env.current_scope = root
	cap := driver_native.nbio_net_capability()
	env.net = &cap
	source := hg.create_signal(0)
	prev_allocator := context.allocator
	context.allocator = hg.allocator(root)
	_ = hg.create_resource(source, native_cancel_opts, native_ssr_parse)
	context.allocator = prev_allocator

	// Closing the scope cancels the in-flight nbio request cleanly.
	hg.destroy_scope(root)
	for _ in 0..<200 {
		if nbio.num_waiting() == 0 do break
		_ = nbio.tick(0)
	}
	testing.expect_value(t, nbio.num_waiting(), 0)
}

@(test)
test_native_nbio_nonblocking_fetch_and_resource :: proc(t: ^testing.T) {
	listener, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	expect_true(t, lerr == nil)
	defer net.close(net.Any_Socket(listener))
	ep, eperr := net.bound_endpoint(net.Any_Socket(listener))
	expect_true(t, eperr == nil)

	srv := Native_Test_HTTP_Server{listener = listener}
	th := thread.create_and_start_with_poly_data(&srv, native_test_http_thread)

	url := fmt.aprintf("http://127.0.0.1:%d/data", ep.port)
	defer delete(url)
	g_native_async_url = url

	nberr := nbio.acquire_thread_event_loop()
	expect_true(t, nberr == nil)
	defer nbio.release_thread_event_loop()

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)
	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	root := hg.create_scope(nil, context.allocator)
	env.current_scope = root
	defer hg.destroy_scope(root)

	cap := driver_native.nbio_net_capability()
	env.net = &cap

	source := hg.create_signal(0)
	prev_allocator := context.allocator
	context.allocator = hg.allocator(root)
	res := hg.create_resource(source, native_async_opts, native_ssr_parse)
	context.allocator = prev_allocator

	// Async fetch starts in the background: loading remains true until the loop runs.
	testing.expect_value(t, hg.get_untracked(res.loading), true)
	testing.expect_value(t, hg.get_untracked(res.data), 0)

	run_err := nbio.run()
	expect_true(t, run_err == nil)
	testing.expect_value(t, hg.get_untracked(res.loading), false)
	testing.expect_value(t, hg.get_untracked(res.error), "")
	testing.expect_value(t, hg.get_untracked(res.data), 41)

	thread.join(th)
	thread.destroy(th)
}
