// Browser fetch driver: implements core.Net_Capability on js_wasm32.
// JS side performs fetch with AbortController and calls the exported
// huginn_net_done(handle, ok, body_ptr, body_len, err_ptr, err_len).
#+build js
package driver_js

import "base:runtime"
import "core:strings"
import hg "../../core"

MAX_PENDING :: 64

Pending :: struct {
	handle:   u32,
	cb:       hg.Fetch_Callback,
	user:     rawptr,
	user_ptr: rawptr, // context.user_ptr captured at fetch time
	active:   bool,
}

@(private = "file")
pending: [MAX_PENDING]Pending
@(private = "file")
next_handle: u32 = 1

foreign import env "env"

@(default_calling_convention="contextless")
foreign env {
	js_net_fetch  :: proc(
		handle: u32,
		url_ptr: [^]u8, url_len: i32,
		method: i32,
		headers_ptr: [^]u8, headers_len: i32,
		body_ptr: [^]u8, body_len: i32,
	) ---
	js_net_cancel :: proc(handle: u32) ---
}

method_code :: proc(m: hg.Http_Method) -> i32 {
	switch m {
	case .GET:     return 0
	case .POST:    return 1
	case .PUT:     return 2
	case .DELETE:  return 3
	case .PATCH:   return 4
	}
	return 0
}

net_capability :: proc() -> hg.Net_Capability {
	return hg.Net_Capability{
		data   = nil,
		fetch  = js_fetch,
		cancel = js_cancel,
	}
}

js_fetch :: proc(
	cap: ^hg.Net_Capability,
	scope: ^hg.Scope,
	options: hg.Fetch_Options,
	callback: hg.Fetch_Callback,
	user_data: rawptr,
) -> hg.Task_Handle {
	_ = cap
	_ = scope

	slot := -1
	for i in 0..<MAX_PENDING {
		if !pending[i].active {
			slot = i
			break
		}
	}
	if slot < 0 do return 0

	handle := next_handle
	next_handle += 1
	if next_handle == 0 do next_handle = 1

	pending[slot] = Pending{
		handle   = handle,
		cb       = callback,
		user     = user_data,
		user_ptr = context.user_ptr,
		active   = true,
	}

	hbuf := strings.builder_make()
	for h, i in options.headers {
		if i > 0 do strings.write_byte(&hbuf, '\n')
		strings.write_string(&hbuf, h.name)
		strings.write_string(&hbuf, ": ")
		strings.write_string(&hbuf, h.value)
	}
	headers := strings.to_string(hbuf)

	js_net_fetch(
		handle,
		raw_data(options.url), i32(len(options.url)),
		method_code(options.method),
		raw_data(headers), i32(len(headers)),
		raw_data(options.body), i32(len(options.body)),
	)
	strings.builder_destroy(&hbuf)
	return hg.Task_Handle(u64(handle))
}

js_cancel :: proc(cap: ^hg.Net_Capability, handle: hg.Task_Handle) {
	_ = cap
	h := u32(u64(handle))
	if h == 0 do return
	js_net_cancel(h)
}

@(export)
huginn_net_done :: proc(
	handle: u32,
	ok: i32,
	body_ptr: u32,
	body_len: u32,
	err_ptr: u32,
	err_len: u32,
) {
	context = runtime.default_context()

	slot := -1
	for i in 0..<MAX_PENDING {
		if pending[i].active && pending[i].handle == handle {
			slot = i
			break
		}
	}
	if slot < 0 do return
	p := pending[slot]
	pending[slot].active = false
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
		err = "fetch failed"
	}
	p.cb(body, err, p.user)

	context.user_ptr = prev
}
