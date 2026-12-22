// Manual async Resource island driven by the browser fetch driver.
package main

import "base:runtime"
import "core:fmt"
import hg "../../core"
import dom "../../dom"
import driver_js "../../drivers/js"

Resource_State :: struct {
	source: ^hg.Signal(int),
	res:    ^hg.Resource(int),
	text:   dom.DOM_Node,
}

g_env:   hg.Runtime_Env
g_net:   hg.Net_Capability
g_scope: ^hg.Scope
g_ready: bool

build_opts :: proc(src: int) -> hg.Fetch_Options {
	_ = src
	return hg.Fetch_Options{url = "mock://item", method = hg.Http_Method.GET}
}

parse_int_body :: proc(body: []byte) -> (int, string) {
	if len(body) == 0 do return 0, "empty body"
	value := 0
	for b in body {
		if b < '0' || b > '9' do return 0, "bad body"
		value = value * 10 + int(b - '0')
	}
	return value, ""
}

render_resource :: proc(s: ^Resource_State) {
	if hg.get(s.res.loading) {
		dom.set_text(s.text, "loading")
		return
	}
	err := hg.get(s.res.error)
	if len(err) > 0 {
		dom.set_text(s.text, err)
		return
	}
	dom.set_text(s.text, fmt.tprintf("%d", hg.get(s.res.data)))
}

retry_fetch :: proc(user: rawptr) {
	s := cast(^Resource_State)user
	hg.set(s.source, hg.get(s.source) + 1)
}

ensure_runtime :: proc() {
	if g_ready do return
	hg.env_init(&g_env, context.allocator)
	g_scope = hg.create_scope(nil, context.allocator)
	g_env.current_scope = g_scope
	g_net = driver_js.net_capability()
	g_env.net = &g_net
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
	if name != "Resource" do return 0

	div  := dom.first_child(root)
	span := dom.first_child(div)
	text := dom.first_child(span)
	btn  := dom.next_sibling(span)

	st := new(Resource_State, hg.allocator(g_env.current_scope))
	st.text = text
	st.source = hg.create_signal(0)
	st.res = hg.create_resource(st.source, build_opts, parse_int_body)

	hg.create_effect(st, render_resource)
	dom.on_event(btn, "click", retry_fetch, st)
	return 1
}

main :: proc() {
}
