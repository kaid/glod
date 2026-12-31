// Native server transport adapter: one nbio event loop per adapter thread.
// Accepts sockets with nbio and drives each server.Connection through the
// huginn sans-io Loop + Nbio_Driver. HTTP parsing/handlers stay in the sans-io
// server core.
package server_native

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:nbio"
import "core:net"
import "core:sync"
import "core:thread"
import "core:time"
import core "../../core"
import server ".."
import hgrt "../../runtime"
import native "../../runtime/native"
import sansio "../../runtime/sansio"

READ_CHUNK :: 65536

Native_Adapter :: struct {
	endpoint:  net.Endpoint,
	handler:   server.Handler,
	user:      rawptr,
	allocator: mem.Allocator,

	loop:         hgrt.Loop,
	ndrv:         native.Nbio_Driver,
	loop_ready:   bool,
	listen_socket: net.TCP_Socket,
	listen_open:  bool,
	listen_op:    ^nbio.Operation,
	accept_armed: bool,
	root:         sansio.Nursery_Handle,
	conns:        [dynamic]^Native_Conn,
	started:      bool,
	stopping:     u32, // atomic flag
	compress:     bool,
	blocking_mutex: sync.Mutex,
	tls_enabled:  bool,
	tls_cert_file: string,
	tls_key_file: string,
	tls_ctx:      ^SSL_CTX,
	tls_cert_mtime: i64,
	tls_key_mtime:  i64,
	tls_reload_at:  i64,
	tls_lock:     sync.Mutex,
}

Native_Request_State :: struct {
	conn:   ^Native_Conn,
	scope:  ^core.Scope,
	active: bool,
}

Native_Conn :: struct {
	adapter:         ^Native_Adapter,
	socket:          net.TCP_Socket,
	socket_open:     bool,
	conn:            server.Connection,
	env:             core.Runtime_Env,
	req:             Native_Request_State,
	nursery:         sansio.Nursery_Handle,
	nursery_closed:  bool,
	read_buf:        [READ_CHUNK]u8,
	read_op:         sansio.Op_Handle,
	write_op:        sansio.Op_Handle,
	read_in_flight:  bool,
	write_in_flight: bool,
	send_buf:        [dynamic]u8,
	done:            bool,
	tls_active:      bool,
	tls_ssl:         ^SSL,
	tls_rbio:        ^BIO,
	tls_wbio:        ^BIO,
	tls_handshake_done: bool,
	remote_addr:     string,
}

// Per-request scope: the handler gets `context.allocator` = request arena and
// `context.user_ptr` = the connection's Runtime_Env with current_scope set.
native_request_enter :: proc(user: rawptr, req: ^server.Request) -> (mem.Allocator, rawptr, bool) {
	st := cast(^Native_Request_State)user
	if st == nil || st.active do return {}, nil, false
	sc := st.conn
	adapter := sc.adapter
	if req != nil && len(sc.remote_addr) > 0 do req.remote_addr = sc.remote_addr

	scope := core.create_scope(nil, adapter.allocator)
	if scope == nil do return {}, nil, false

	st.scope = scope
	st.active = true
	sc.env.current_scope = scope
	return core.allocator(scope), rawptr(&sc.env), true
}

native_request_leave :: proc(user: rawptr, req: ^server.Request) {
	_ = req
	st := cast(^Native_Request_State)user
	if st == nil || !st.active do return

	sc := st.conn
	scope := st.scope
	sc.env.current_scope = nil
	st.scope = nil
	st.active = false

	core.destroy_scope(scope)
}

native_adapter_init :: proc(
	adapter: ^Native_Adapter,
	endpoint: net.Endpoint,
	handler: server.Handler,
	user: rawptr = nil,
	allocator := context.allocator,
	compress := true,
) {
	adapter^ = Native_Adapter{}
	adapter.endpoint = endpoint
	adapter.handler = handler
	adapter.user = user
	adapter.allocator = allocator
	adapter.compress = compress
	adapter.root = sansio.NO_NURSERY
	adapter.conns = make([dynamic]^Native_Conn, allocator)
}

native_adapter_destroy :: proc(adapter: ^Native_Adapter) {
	if adapter == nil do return
	delete(adapter.conns)
	adapter^ = {}
}

// Ask the serving thread to stop. Safe to call from another thread.
native_adapter_stop :: proc(adapter: ^Native_Adapter) {
	sync.atomic_store(&adapter.stopping, u32(1))
}

native_accept_cb :: proc(op: ^nbio.Operation) {
	context = runtime.default_context()
	adapter := cast(^Native_Adapter)op.user_data[0]
	if adapter == nil do return

	adapter.accept_armed = false
	adapter.listen_op = nil
	if !adapter.started do return
	if op.accept.err != nil do return
	if sync.atomic_load(&adapter.stopping) != 0 {
		net.close(net.Any_Socket(op.accept.client))
		return
	}

	native_tls_maybe_reload(adapter)
	client := op.accept.client
	sc := new(Native_Conn, adapter.allocator)
	sc.adapter = adapter
	sc.socket = client
	sc.remote_addr = net.address_to_string(op.accept.client_endpoint.address, adapter.allocator)
	sc.socket_open = true
	sc.nursery = sansio.NO_NURSERY
	sc.send_buf = make([dynamic]u8, adapter.allocator)
	server.conn_init(&sc.conn, adapter.allocator, adapter.handler, adapter.user)
	sc.conn.compress = adapter.compress
	if !native_conn_tls_attach(sc) {
		net.close(net.Any_Socket(client))
		sc.socket_open = false
		server.conn_destroy(&sc.conn)
		delete(sc.send_buf)
		free(sc, adapter.allocator)
		return
	}

	n, err := hgrt.loop_nursery_spawn(&adapter.loop, adapter.root, rawptr(sc))
	if err != .None {
		net.close(net.Any_Socket(client))
		server.conn_destroy(&sc.conn)
		native_conn_tls_free(sc)
		delete(sc.send_buf)
		free(sc, adapter.allocator)
		return
	}
	sc.nursery = n
	core.env_init(&sc.env, adapter.allocator)
	sc.req.conn = sc
	sc.conn.hooks = server.Request_Hooks{
		user  = rawptr(&sc.req),
		enter = native_request_enter,
		leave = native_request_leave,
	}
	append(&adapter.conns, sc)

	native_submit_recv(sc)
}

native_arm_accept :: proc(adapter: ^Native_Adapter) {
	if adapter.accept_armed || adapter.listen_op != nil do return
	if !adapter.listen_open do return

	op := nbio.prep_accept(adapter.listen_socket, native_accept_cb, nbio.NO_TIMEOUT, adapter.ndrv.evloop)
	if op == nil do return
	op.user_data[0] = rawptr(adapter)
	adapter.listen_op = op
	adapter.accept_armed = true
	nbio.exec(op)
}

native_submit_recv :: proc(sc: ^Native_Conn) {
	if sc.done || sc.read_in_flight do return
	if server.conn_is_closed(&sc.conn) do return
	if !sc.socket_open do return

	adapter := sc.adapter
	fd := i32(i64(sc.socket))
	op, err := hgrt.loop_submit(
		&adapter.loop,
		sansio.make_recv(sc.nursery, fd, sc.read_buf[:], rawptr(sc)),
	)
	if err != .None {
		native_close_conn(sc)
		return
	}
	sc.read_op = op
	sc.read_in_flight = true
}

native_flush_output :: proc(sc: ^Native_Conn) {
	if sc.done || sc.write_in_flight do return

	if sc.tls_active {
		if !native_tls_encrypt_pending(sc) {
			native_close_conn(sc)
			return
		}
		if !native_tls_drain_to_sendbuf(sc) {
			native_close_conn(sc)
			return
		}
		if len(sc.send_buf) == 0 {
			if server.conn_is_closed(&sc.conn) {
				native_close_conn(sc)
			}
			return
		}
		adapter := sc.adapter
		fd := i32(i64(sc.socket))
		op, err := hgrt.loop_submit(
			&adapter.loop,
			sansio.make_send(sc.nursery, fd, sc.send_buf[:], rawptr(sc)),
		)
		if err != .None {
			native_close_conn(sc)
			return
		}
		sc.write_op = op
		sc.write_in_flight = true
		return
	}

	out := server.conn_pending_output(&sc.conn)
	if len(out) == 0 {
		if server.conn_is_closed(&sc.conn) {
			native_close_conn(sc)
		}
		return
	}

	// Copy and consume immediately: the connection may receive more input and
	// grow out_buf while the nbio send is still in flight.
	resize(&sc.send_buf, len(out))
	copy(sc.send_buf[:], out)
	server.conn_consume_output(&sc.conn, len(out))

	adapter := sc.adapter
	fd := i32(i64(sc.socket))
	op, err := hgrt.loop_submit(
		&adapter.loop,
		sansio.make_send(sc.nursery, fd, sc.send_buf[:], rawptr(sc)),
	)
	if err != .None {
		native_close_conn(sc)
		return
	}
	sc.write_op = op
	sc.write_in_flight = true
}

native_close_conn :: proc(sc: ^Native_Conn) {
	if sc == nil || sc.done do return
	sc.done = true
	adapter := sc.adapter

	if sc.nursery != sansio.NO_NURSERY && !sc.nursery_closed {
		// Driver removes pending nbio operations before the core marks the
		// subtree cancelled and queues Cancelled completions.
		hgrt.loop_cancel(&adapter.loop, sc.nursery)
		hgrt.loop_nursery_done(&adapter.loop, sc.nursery)
		sc.nursery_closed = true
	}

	if sc.tls_active || sc.tls_ssl != nil {
		native_conn_tls_free(sc)
	}
	if sc.socket_open {
		net.close(net.Any_Socket(sc.socket))
		sc.socket_open = false
	}
}

native_on_read_done :: proc(sc: ^Native_Conn, res: i32) {
	if res < 0 {
		native_close_conn(sc)
		return
	}
	n := int(res)
	if sc.tls_active {
		if n > 0 {
			if !native_tls_feed(sc, sc.read_buf[:n]) {
				native_close_conn(sc)
				return
			}
			native_tls_process(sc)
		} else {
			server.conn_eof(&sc.conn)
		}
		native_flush_output(sc)
		if !sc.done && !sc.write_in_flight {
			native_pump_stream(sc)
		}
		if !sc.done && !server.conn_is_closed(&sc.conn) {
			native_submit_recv(sc)
		}
		return
	}
	for {
		if n == 0 {
			server.conn_eof(&sc.conn)
			break
		}
		_ = server.conn_feed(&sc.conn, sc.read_buf[:n])
		if sc.done || server.conn_is_closed(&sc.conn) do break
		// If the receive buffer filled up, drain any bytes already available on the
		// non-blocking socket before going back through nbio's event loop. This
		// avoids paying one event-loop/tick round trip per READ_CHUNK for large
		// request bodies (autosave, uploads).
		if n < len(sc.read_buf) do break
		next_n, rerr := net.recv_tcp(sc.socket, sc.read_buf[:])
		if rerr != nil || next_n < 0 do break
		n = next_n
	}

	native_flush_output(sc)
	if !sc.done && !sc.write_in_flight {
		native_pump_stream(sc)
	}

	if !sc.done && !server.conn_is_closed(&sc.conn) {
		native_submit_recv(sc)
	}
}

native_pump_stream :: proc(sc: ^Native_Conn) {
	if sc == nil || sc.done || sc.write_in_flight do return
	if !server.conn_is_streaming(&sc.conn) do return
	// Keep the request-scoped allocator/env alive while a deferred streaming
	// producer runs (handlers can set Response.keep_request_scope).
	prev_allocator := context.allocator
	prev_user_ptr := context.user_ptr
	prev_temp_allocator := context.temp_allocator
	pump_allocator := prev_allocator
	pump_user_ptr := prev_user_ptr
	if sc.req.active && sc.req.scope != nil {
		pump_allocator = core.allocator(sc.req.scope)
		pump_user_ptr = rawptr(&sc.env)
	}
	context.allocator = pump_allocator
	context.user_ptr = pump_user_ptr
	context.temp_allocator = pump_allocator
	// Pull one chunk at a time; the next write completion pumps again.
	ok := server.conn_stream_pump(&sc.conn, sc.adapter.allocator)
	context.allocator = prev_allocator
	context.user_ptr = prev_user_ptr
	context.temp_allocator = prev_temp_allocator
	if ok {
		native_flush_output(sc)
	}
}

native_on_write_done :: proc(sc: ^Native_Conn, res: i32) {
	if res < 0 {
		native_close_conn(sc)
		return
	}
	clear(&sc.send_buf)
	native_flush_output(sc)
	if !sc.done && !sc.write_in_flight {
		native_pump_stream(sc)
	}
}

native_free_conn :: proc(sc: ^Native_Conn) {
	if sc == nil do return
	adapter := sc.adapter

	for i := 0; i < len(adapter.conns); i += 1 {
		if adapter.conns[i] == sc {
			last := len(adapter.conns) - 1
			adapter.conns[i] = adapter.conns[last]
			pop(&adapter.conns)
			break
		}
	}

	core.env_destroy(&sc.env)
	server.conn_destroy(&sc.conn)
	delete(sc.send_buf)
	if len(sc.remote_addr) > 0 do delete(sc.remote_addr, adapter.allocator)
	free(sc, adapter.allocator)
}

native_adapter_drain :: proc(adapter: ^Native_Adapter) {
	cq: [64]sansio.Completion
	for {
		n := hgrt.loop_drain(&adapter.loop, cq[:])
		if n == 0 do break
		for i := 0; i < n; i += 1 {
			c := cq[i]
			if c.kind == .Nursery_Exit {
				sc := cast(^Native_Conn)c.user
				if sc != nil && sc.adapter == adapter && c.nursery == sc.nursery {
					native_free_conn(sc)
				}
				continue
			}
			sc := cast(^Native_Conn)c.user
			if sc == nil || sc.done do continue

			if sc.read_in_flight && c.op == sc.read_op {
				sc.read_in_flight = false
				native_on_read_done(sc, c.res)
			} else if sc.write_in_flight && c.op == sc.write_op {
				sc.write_in_flight = false
				native_on_write_done(sc, c.res)
			}
		}
	}
}

native_adapter_shutdown :: proc(adapter: ^Native_Adapter) {
	// Stop accepting first.
	if adapter.listen_op != nil {
		nbio.remove(adapter.listen_op)
		adapter.listen_op = nil
	}
	adapter.accept_armed = false
	if adapter.listen_open {
		net.close(net.Any_Socket(adapter.listen_socket))
		adapter.listen_open = false
	}

	// Tear down every connection (removes nbio ops, closes sockets).
	for sc in adapter.conns {
		if !sc.done {
			native_close_conn(sc)
		}
	}
	if adapter.root != sansio.NO_NURSERY {
		hgrt.loop_nursery_done(&adapter.loop, adapter.root)
		adapter.root = sansio.NO_NURSERY
	}

	// Drain queued completions: Nursery_Exit records free closed connections.
	native_adapter_drain(adapter)

	// Fallback for anything that never got an exit record.
	for len(adapter.conns) > 0 {
		native_free_conn(adapter.conns[len(adapter.conns) - 1])
	}
	adapter.started = false
}

native_blocking_flush :: proc(sc: ^Native_Conn) -> bool {
	pumped := 0
	for {
		out := server.conn_pending_output(&sc.conn)
		if len(out) == 0 {
			if !server.conn_is_streaming(&sc.conn) do break
			// Finite streaming responses are pumped to completion here; an
			// endless stream (dev SSE) yields back to the connection thread
			// instead of holding the global request lock forever.
			if !sc.conn.stream_finite && pumped >= 1 do break
			prev_allocator := context.allocator
			prev_user_ptr := context.user_ptr
			prev_temp_allocator := context.temp_allocator
			pump_allocator := prev_allocator
			pump_user_ptr := prev_user_ptr
			if sc.req.active && sc.req.scope != nil {
				pump_allocator = core.allocator(sc.req.scope)
				pump_user_ptr = rawptr(&sc.env)
			}
			context.allocator = pump_allocator
			context.user_ptr = pump_user_ptr
			context.temp_allocator = pump_allocator
			_ = server.conn_stream_pump(&sc.conn, sc.adapter.allocator)
			context.allocator = prev_allocator
			context.user_ptr = prev_user_ptr
			context.temp_allocator = prev_temp_allocator
			pumped += 1
			continue
		}
		written := 0
		for written < len(out) {
			n, err := net.send_tcp(sc.socket, out[written:])
			if err != nil || n <= 0 do return false
			written += n
		}
		server.conn_consume_output(&sc.conn, written)
	}
	return true
}

native_blocking_tls_flush :: proc(sc: ^Native_Conn) -> bool {
	pumped := 0
	for {
		if !native_tls_encrypt_pending(sc) do return false
		if !native_tls_send_wbio_blocking(sc) do return false
		if len(server.conn_pending_output(&sc.conn)) > 0 do continue
		if !server.conn_is_streaming(&sc.conn) do break
		if !sc.conn.stream_finite && pumped >= 1 do break
		prev_allocator := context.allocator
		prev_user_ptr := context.user_ptr
		prev_temp_allocator := context.temp_allocator
		pump_allocator := prev_allocator
		pump_user_ptr := prev_user_ptr
		if sc.req.active && sc.req.scope != nil {
			pump_allocator = core.allocator(sc.req.scope)
			pump_user_ptr = rawptr(&sc.env)
		}
		context.allocator = pump_allocator
		context.user_ptr = pump_user_ptr
		context.temp_allocator = pump_allocator
		_ = server.conn_stream_pump(&sc.conn, sc.adapter.allocator)
		context.allocator = prev_allocator
		context.user_ptr = prev_user_ptr
		context.temp_allocator = prev_temp_allocator
		pumped += 1
	}
	return true
}

native_blocking_conn_thread :: proc(sc: ^Native_Conn) {
	adapter := sc.adapter
	cleanup := true
	for cleanup {
		n, rerr := net.recv_tcp(sc.socket, sc.read_buf[:])
		if rerr != nil || n <= 0 {
			break
		}
		sync.mutex_lock(&adapter.blocking_mutex)
		flushed := true
		closed := false
		if sc.tls_active {
			if !native_tls_feed(sc, sc.read_buf[:n]) {
				flushed = false
			} else {
				native_tls_process(sc)
				if !sc.done && !server.conn_is_closed(&sc.conn) {
					flushed = native_blocking_tls_flush(sc)
				}
				closed = sc.done || server.conn_is_closed(&sc.conn)
			}
		} else {
			_ = server.conn_feed(&sc.conn, sc.read_buf[:n])
			flushed = native_blocking_flush(sc)
			closed = server.conn_is_closed(&sc.conn)
		}
		sync.mutex_unlock(&adapter.blocking_mutex)
		if !flushed || closed do break
	}
	if sc.tls_active || sc.tls_ssl != nil do native_conn_tls_free(sc)
	if sc.socket_open {
		net.close(net.Any_Socket(sc.socket))
		sc.socket_open = false
	}
	core.env_destroy(&sc.env)
	server.conn_destroy(&sc.conn)
	delete(sc.send_buf)
	free(sc, adapter.allocator)
}

native_blocking_run :: proc(adapter: ^Native_Adapter) -> bool {
	listen, lerr := net.listen_tcp(adapter.endpoint, 1024)
	if lerr != nil {
		fmt.eprintfln("huginn: blocking listen failed on port %d: %v", adapter.endpoint.port, lerr)
		return false
	}
	adapter.listen_socket = listen
	adapter.listen_open = true
	adapter.started = true
	for sync.atomic_load(&adapter.stopping) == 0 {
		client, source, aerr := net.accept_tcp(listen)
		if aerr != nil {
			if sync.atomic_load(&adapter.stopping) != 0 do break
			continue
		}
		sc := new(Native_Conn, adapter.allocator)
		sc.adapter = adapter
		sc.socket = client
		sc.remote_addr = net.address_to_string(source.address, adapter.allocator)
		sc.socket_open = true
		sc.nursery = sansio.NO_NURSERY
		sc.send_buf = make([dynamic]u8, adapter.allocator)
		server.conn_init(&sc.conn, adapter.allocator, adapter.handler, adapter.user)
		sc.conn.compress = adapter.compress
		if !native_conn_tls_attach(sc) {
			net.close(net.Any_Socket(client))
			sc.socket_open = false
			server.conn_destroy(&sc.conn)
			delete(sc.send_buf)
			if len(sc.remote_addr) > 0 do delete(sc.remote_addr, adapter.allocator)
			free(sc, adapter.allocator)
			continue
		}
		core.env_init(&sc.env, adapter.allocator)
		sc.req.conn = sc
		sc.conn.hooks = server.Request_Hooks{
			user  = rawptr(&sc.req),
			enter = native_request_enter,
			leave = native_request_leave,
		}
		if thread.create_and_start_with_poly_data(sc, native_blocking_conn_thread, self_cleanup = true) == nil {
			net.close(net.Any_Socket(client))
			core.env_destroy(&sc.env)
			server.conn_destroy(&sc.conn)
			delete(sc.send_buf)
			if len(sc.remote_addr) > 0 do delete(sc.remote_addr, adapter.allocator)
			free(sc, adapter.allocator)
		}
	}
	if adapter.listen_open {
		net.close(net.Any_Socket(adapter.listen_socket))
		adapter.listen_open = false
	}
	adapter.started = false
	return true
}

// Run the adapter loop on the calling thread. Acquires nbio's thread event
// loop itself; returns after stop and full cleanup.
native_adapter_run :: proc(adapter: ^Native_Adapter) -> bool {
	if adapter == nil do return false
	if adapter.started do return false

	if !native.nbio_driver_init(&adapter.ndrv, adapter.allocator) {
		fmt.eprintln("huginn: native event loop unavailable (io_uring unavailable); using blocking fallback")
		return native_blocking_run(adapter)
	}
	hgrt.loop_init(&adapter.loop, native.nbio_driver(&adapter.ndrv))
	adapter.loop_ready = true

	ok := false
	listen, lerr := nbio.listen_tcp(adapter.endpoint, 1024, adapter.ndrv.evloop)
	if lerr == nil {
		adapter.listen_socket = listen
		adapter.listen_open = true

		root, rerr := hgrt.loop_nursery_spawn(&adapter.loop, sansio.NO_NURSERY, nil)
		if rerr == .None {
			adapter.root = root
			adapter.started = true
			ok = true
		} else {
			fmt.eprintfln("huginn: nursery init failed: %v", rerr)
			net.close(net.Any_Socket(listen))
			adapter.listen_open = false
		}
	} else {
		fmt.eprintfln("huginn: listen failed on port %d: %v", adapter.endpoint.port, lerr)
	}

	if ok {
		for sync.atomic_load(&adapter.stopping) == 0 {
			native_arm_accept(adapter)
			poll_timeout := 5 * time.Millisecond
			for sc in adapter.conns {
				if !sc.done && server.conn_is_streaming(&sc.conn) {
					poll_timeout = time.Millisecond
					break
				}
			}
			_ = nbio.tick(poll_timeout)
			now_ns := i64(time.now()._nsec)
			if adapter.tls_enabled && now_ns >= adapter.tls_reload_at {
				adapter.tls_reload_at = now_ns + 5_000_000_000
				native_tls_maybe_reload(adapter)
			}
			_ = hgrt.loop_tick(&adapter.loop, now_ns)
			native_adapter_drain(adapter)
			for sc in adapter.conns {
				if !sc.done && !sc.write_in_flight && server.conn_is_streaming(&sc.conn) {
					native_pump_stream(sc)
				}
			}
		}
		native_adapter_shutdown(adapter)
	}

	if adapter.loop_ready {
		hgrt.loop_destroy(&adapter.loop)
		adapter.loop_ready = false
	}
	return ok
}

native_adapter_start_thread :: proc(adapter: ^Native_Adapter) -> bool {
	if adapter == nil do return false
	return thread.create_and_start_with_poly_data(adapter, native_adapter_thread_entry, self_cleanup = true) != nil
}

native_adapter_thread_entry :: proc(adapter: ^Native_Adapter) {
	if adapter == nil do return
	_ = native_adapter_run(adapter)
}
