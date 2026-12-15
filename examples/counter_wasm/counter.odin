// Manual counter island (pre-SFC). Built for js_wasm32:
//
//   odin build examples/counter_wasm/counter.odin -file \
//       -target:js_wasm32 -out:counter.wasm
//
// HTML:
//   <huginn-island name="Counter" data-props="MTA=">
//     <div><span>0</span><button>+1</button></div>
//   </huginn-island>
package main

import "base:runtime"
import hg "../../core"
import dom "../../dom"

Counter_State :: struct {
	count: ^hg.Signal(int),
	text:  dom.DOM_Node,
	buf:   [24]u8,
}

g_env:   hg.Runtime_Env
g_ready: bool

format_i64 :: proc(buf: []u8, value: i64) -> int {
	v := value
	if v < 0 {
		buf[0] = '-'
		n := 1
		// simple negative path (not used by counter)
		v = -v
		return n + format_i64(buf[1:], v)
	}
	if v == 0 {
		buf[0] = '0'
		return 1
	}
	tmp: [24]u8
	n := 0
	for v > 0 {
		tmp[n] = u8('0' + v % 10)
		n += 1
		v /= 10
	}
	for i in 0..<n {
		buf[i] = tmp[n - 1 - i]
	}
	return n
}

counter_render :: proc(s: ^Counter_State) {
	v := hg.get(s.count)
	n := format_i64(s.buf[:], i64(v))
	dom.set_text(s.text, string(s.buf[:n]))
}

counter_click :: proc(user: rawptr) {
	s := cast(^Counter_State)user
	hg.set(s.count, hg.get(s.count) + 1)
}

ensure_runtime :: proc() {
	if g_ready do return
	hg.env_init(&g_env, context.allocator)
	g_env.current_scope = hg.create_scope(nil, context.allocator)
	dom.set_event_context(rawptr(&g_env))
	g_ready = true
}

parse_ascii_int :: proc(bytes: []u8) -> int {
	value := 0
	neg := false
	i := 0
	if i < len(bytes) && bytes[i] == '-' {
		neg = true
		i += 1
	}
	for i < len(bytes) {
		c := bytes[i]
		if c < '0' || c > '9' do break
		value = value * 10 + int(c - '0')
		i += 1
	}
	return neg ? -value : value
}

hydrate_counter :: proc(root: u32, initial: int) {
	scope := hg.create_scope(nil, context.allocator)
	if scope != nil {
		g_env.current_scope = scope
	}

	div  := dom.first_child(root)
	span := dom.first_child(div)
	text := dom.first_child(span)
	btn  := dom.next_sibling(span)

	st := new(Counter_State, hg.allocator(g_env.current_scope))
	st.text = text
	st.count = hg.create_signal(initial)

	hg.create_effect(st, counter_render)
	dom.on_event(btn, "click", counter_click, st)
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
huginn_hydrate :: proc(
	root: u32,
	name_ptr: u32,
	name_len: u32,
	props_ptr: u32,
	props_len: u32,
) -> u32 {
	context = runtime.default_context()
	context.user_ptr = rawptr(&g_env)
	ensure_runtime()

	name := ""
	if name_ptr != 0 && name_len > 0 {
		name = string(([^]u8)(uintptr(name_ptr))[:int(name_len)])
	}
	initial := 0
	if props_ptr != 0 && props_len > 0 {
		props := ([^]u8)(uintptr(props_ptr))[:int(props_len)]
		initial = parse_ascii_int(props)
	}

	if name == "Counter" {
		hydrate_counter(root, initial)
		return 1
	}
	return 0
}

main :: proc() {
}
