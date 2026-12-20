// Minimal binary RPC / server-action dispatch over the sans-io HTTP server.
//
// Endpoint: POST /__huginn/action/<name>
// Request/response bodies are opaque bytes (use core.binary encode/decode).
package server

import "core:mem"

Action_Proc :: proc(user: rawptr, req: ^Request, res: ^Response, body: []u8, allocator: mem.Allocator) -> (resp: []u8, ok: bool)

Action :: struct {
	name: string,
	user: rawptr,
	fn:   Action_Proc,
}

Action_Fallback :: proc(user: rawptr, req: ^Request, res: ^Response, name: string, body: []u8, allocator: mem.Allocator) -> (resp: []u8, ok: bool, found: bool)

Action_Table :: struct {
	actions:       [dynamic]Action,
	allocator:     mem.Allocator,
	fallback:      Action_Fallback,
	fallback_user: rawptr,
}

RPC_PREFIX :: "/__huginn/action/"

@(private = "file")
rpc_headers := [1]Header{
	{name = "Content-Type", value = "application/octet-stream"},
}

action_table_init :: proc(t: ^Action_Table, allocator := context.allocator) {
	t.actions = make([dynamic]Action, allocator)
	t.allocator = allocator
}

action_table_destroy :: proc(t: ^Action_Table) {
	if t == nil do return
	delete(t.actions)
	t^ = {}
}

action_table_add :: proc(t: ^Action_Table, name: string, user: rawptr, fn: Action_Proc) {
	append(&t.actions, Action{name = name, user = user, fn = fn})
}

action_table_set_fallback :: proc(t: ^Action_Table, user: rawptr, fallback: Action_Fallback) {
	t.fallback = fallback
	t.fallback_user = user
}

action_table_find :: proc(t: ^Action_Table, name: string) -> ^Action {
	for i in 0..<len(t.actions) {
		if t.actions[i].name == name do return &t.actions[i]
	}
	return nil
}

// Dispatch a request if it targets /__huginn/action/...; returns true when it
// owns the response.
action_table_dispatch :: proc(t: ^Action_Table, req: ^Request, res: ^Response) -> bool {
	if len(req.path) < len(RPC_PREFIX) || req.path[:len(RPC_PREFIX)] != RPC_PREFIX {
		return false
	}
	if req.method != .POST {
		res.status = 405
		res.body = transmute([]u8)string("method not allowed")
		return true
	}

	name := req.path[len(RPC_PREFIX):]
	action := action_table_find(t, name)
	resp: []u8
	ok := false
	if action != nil && action.fn != nil {
		resp, ok = action.fn(action.user, req, res, req.body, context.allocator)
	} else if t.fallback != nil {
		found := false
		resp, ok, found = t.fallback(t.fallback_user, req, res, name, req.body, context.allocator)
		if !found {
			res.status = 404
			res.body = transmute([]u8)string("unknown action")
			return true
		}
	} else {
		res.status = 404
		res.body = transmute([]u8)string("unknown action")
		return true
	}

	if !ok {
		res.status = 500
		res.body = transmute([]u8)string("action failed")
		return true
	}
	res.status = 200
	res.headers = rpc_headers[:]
	res.body = resp
	return true
}
