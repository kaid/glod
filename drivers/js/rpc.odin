// Browser RPC client bridge (server actions) for js_wasm32.
// JS performs POST /__huginn/action/<name> and calls huginn_rpc_done.
#+build js
package driver_js

import "base:runtime"

RPC_Callback :: proc(user: rawptr, body: []u8, err: string)

MAX_RPC_PENDING :: 64

Pending_RPC :: struct {
	call_id:  u32,
	cb:       RPC_Callback,
	user:     rawptr,
	user_ptr: rawptr,
	active:   bool,
}

@(private = "file")
rpc_pending: [MAX_RPC_PENDING]Pending_RPC
@(private = "file")
rpc_next_id: u32 = 1

foreign import env "env"

@(default_calling_convention="contextless")
foreign env {
	js_rpc_call :: proc(
		call_id: u32,
		name_ptr: [^]u8, name_len: i32,
		body_ptr: [^]u8, body_len: i32,
	) ---
}

rpc_call :: proc(name: string, body: []u8, user: rawptr, cb: RPC_Callback) -> u32 {
	slot := -1
	for i in 0..<MAX_RPC_PENDING {
		if !rpc_pending[i].active {
			slot = i
			break
		}
	}
	if slot < 0 do return 0

	id := rpc_next_id
	rpc_next_id += 1
	if rpc_next_id == 0 do rpc_next_id = 1
	rpc_pending[slot] = Pending_RPC{
		call_id  = id,
		cb       = cb,
		user     = user,
		user_ptr = context.user_ptr,
		active   = true,
	}
	js_rpc_call(id, raw_data(name), i32(len(name)), raw_data(body), i32(len(body)))
	return id
}

@(export)
huginn_rpc_done :: proc(
	call_id: u32,
	ok: i32,
	body_ptr: u32,
	body_len: u32,
	err_ptr: u32,
	err_len: u32,
) {
	context = runtime.default_context()
	slot := -1
	for i in 0..<MAX_RPC_PENDING {
		if rpc_pending[i].active && rpc_pending[i].call_id == call_id {
			slot = i
			break
		}
	}
	if slot < 0 do return
	p := rpc_pending[slot]
	rpc_pending[slot].active = false
	if p.cb == nil do return

	prev := context.user_ptr
	context.user_ptr = p.user_ptr

	body := []u8{}
	if body_ptr != 0 && body_len > 0 {
		body = ([^]u8)(uintptr(body_ptr))[:int(body_len)]
	}
	err := ""
	if err_ptr != 0 && err_len > 0 {
		err = string(([^]u8)(uintptr(err_ptr))[:int(err_len)])
	} else if ok == 0 && len(body) == 0 {
		err = "rpc failed"
	}
	p.cb(p.user, body, err)
	context.user_ptr = prev
}
