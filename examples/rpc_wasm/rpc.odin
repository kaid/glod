#+build js
// Manual RPC / server-action island: click sends current value to the server
// action "double" (binary i64 -> binary i64) and updates the signal.
package main

import "base:runtime"
import "core:fmt"
import hg "../../core"
import dom "../../dom"
import driver_js "../../drivers/js"

Rpc_State :: struct {
	value: ^hg.Signal(int),
	text:  dom.DOM_Node,
}

g_env:   hg.Runtime_Env
g_scope: ^hg.Scope
g_ready: bool

render_value :: proc(s: ^Rpc_State) {
	dom.set_text(s.text, fmt.tprintf("%d", hg.get(s.value)))
}

rpc_done :: proc(user: rawptr, body: []u8, err: string) {
	st := cast(^Rpc_State)user
	if len(err) > 0 {
		dom.set_text(st.text, err)
		return
	}
	if v, ok := hg.decode_i64_le(body); ok {
		hg.set(st.value, int(v))
	} else {
		dom.set_text(st.text, "bad response")
	}
}

call_double :: proc(user: rawptr) {
	st := cast(^Rpc_State)user
	raw := hg.encode_i64_le(i64(hg.get(st.value)))
	_ = driver_js.rpc_call("double", raw[:], user, rpc_done)
}

ensure_runtime :: proc() {
	if g_ready do return
	hg.env_init(&g_env, context.allocator)
	g_scope = hg.create_scope(nil, context.allocator)
	g_env.current_scope = g_scope
	dom.set_event_context(rawptr(&g_env))
	g_ready = true
}

@(export)
huginn_alloc :: proc(size: u32) -> u32 {
	context = runtime.default_context()
	if size == 0 do return 0
	buf := make([]u8, int(size), context.allocator)
	return u32(uintptr(raw_data(buf)))
}

@(export)
huginn_free :: proc(ptr: u32, size: u32) {
	context = runtime.default_context()
	if ptr == 0 || size == 0 do return
	free(rawptr(uintptr(ptr)), context.allocator)
}

@(export)
huginn_hydrate :: proc(root: u32, name_ptr: u32, name_len: u32, props_ptr: u32, props_len: u32) -> u32 {
	context = runtime.default_context()
	context.user_ptr = rawptr(&g_env)
	ensure_runtime()
	_ = props_ptr
	_ = props_len

	name := ""
	if name_ptr != 0 && name_len > 0 {
		name = string(([^]u8)(uintptr(name_ptr))[:int(name_len)])
	}
	if name != "Rpc" do return 0

	div  := dom.first_child(root)
	span := dom.first_child(div)
	text := dom.first_child(span)
	btn  := dom.next_sibling(span)

	st := new(Rpc_State, hg.allocator(g_env.current_scope))
	st.text = text
	st.value = hg.create_signal(5)
	hg.create_effect(st, render_value)
	dom.on_event(btn, "click", call_double, st)
	return 1
}

main :: proc() {
}
