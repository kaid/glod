#+build js
package main

import "base:runtime"
import hg "../../core"
import dom "../../dom"
import page "./gen/page"
import counter "./gen/counter"

g_env:   hg.Runtime_Env
g_scope: ^hg.Scope
g_ready: bool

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
	name := ""
	if name_ptr != 0 && name_len > 0 {
		name = string(([^]u8)(uintptr(name_ptr))[:int(name_len)])
	}
	props_bytes: []u8 = nil
	if props_ptr != 0 && props_len > 0 {
		props_bytes = ([^]u8)(uintptr(props_ptr))[:int(props_len)]
	}
	if name == "Page" {
		props := page.Props{}
		if len(props_bytes) > 0 {
			r := hg.reader_init(props_bytes)
			_ = hg.decode_typed(&r, &props)
		}
		ctx := new(page.State, hg.allocator(g_env.current_scope))
		page.setup(ctx, props)
		page.hydrate_Page(dom.DOM_Node(root), ctx)
		return 1
	}
	if name == "Counter" {
		props := counter.Props{}
		if len(props_bytes) > 0 {
			r := hg.reader_init(props_bytes)
			_ = hg.decode_typed(&r, &props)
		}
		ctx := new(counter.State, hg.allocator(g_env.current_scope))
		counter.setup(ctx, props)
		counter.hydrate_Counter(dom.DOM_Node(root), ctx)
		return 1
	}
	return 0
}

main :: proc() {}
