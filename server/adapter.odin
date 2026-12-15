package server

import "core:mem"

// Adapter is the thin seam between the sans-io server core and a host I/O
// runtime. Adapters own listeners/sockets and drive Connections; they never
// contain HTTP parsing or handler logic.
//
// A native nbio adapter, a browser/test driver and a deterministic simulator
// are all expected to implement this surface (with their own connection pump
// built on conn_feed / conn_pending_output / conn_consume_output / conn_finished).
Adapter :: struct {
	data:      rawptr,
	start:     proc(adapter: ^Adapter, handler: Handler, handler_user: rawptr) -> bool,
	stop:      proc(adapter: ^Adapter),
	wakeup_fd: proc(adapter: ^Adapter) -> i32,
	destroy:   proc(adapter: ^Adapter),
}

// In-memory adapter: serves one raw HTTP exchange at a time through a fresh
// Connection. Useful for tests, SSR snapshots and the deterministic harness;
// it has no sockets and no background thread.
Memory_Adapter :: struct {
	handler:   Handler,
	user:      rawptr,
	allocator: mem.Allocator,
	started:   bool,
	max_head:  int,
	max_body:  int,
}

memory_adapter_init :: proc(ma: ^Memory_Adapter, allocator := context.allocator) {
	ma^ = {}
	ma.allocator = allocator
	ma.max_head = MAX_HEAD_DEFAULT
	ma.max_body = MAX_BODY_DEFAULT
}

memory_adapter :: proc(ma: ^Memory_Adapter) -> Adapter {
	return Adapter{
		data  = rawptr(ma),
		start = memory_adapter_start,
		stop  = memory_adapter_stop,
	}
}

memory_adapter_start :: proc(adapter: ^Adapter, handler: Handler, handler_user: rawptr) -> bool {
	ma := cast(^Memory_Adapter)adapter.data
	ma.handler = handler
	ma.user = handler_user
	ma.started = true
	return true
}

memory_adapter_stop :: proc(adapter: ^Adapter) {
	ma := cast(^Memory_Adapter)adapter.data
	ma.started = false
}

memory_adapter_destroy :: proc(ma: ^Memory_Adapter) {
	if ma == nil do return
	ma^ = {}
}

// Serve one raw HTTP/1.1 request and return the raw response bytes allocated
// with `allocator` (caller frees with delete(result, allocator)).
memory_adapter_exchange :: proc(
	ma: ^Memory_Adapter,
	request_bytes: []u8,
	allocator := context.allocator,
) -> []u8 {
	conn: Connection
	conn_init(&conn, allocator, ma.handler, ma.user)
	conn.max_head = ma.max_head
	conn.max_body = ma.max_body
	defer conn_destroy(&conn)

	_ = conn_feed(&conn, request_bytes)

	out := conn_pending_output(&conn)
	result := make([]u8, len(out), allocator)
	copy(result, out)
	return result
}
