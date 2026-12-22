#+build !js
// Native server for the RPC demo: serves the Rpc island + wasm + action route.
package main

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import hg "../../core"
import server "../../server"
import server_native "../../server/native"

App :: struct {
	table:  server.Action_Table,
	js:     []u8,
	wasm:   []u8,
}

html_headers := [1]server.Header{{name = "Content-Type", value = "text/html; charset=utf-8"}}
js_headers := [1]server.Header{{name = "Content-Type", value = "application/javascript; charset=utf-8"}}
wasm_headers := [1]server.Header{{name = "Content-Type", value = "application/wasm"}}

double_action :: proc(user: rawptr, req: ^server.Request, res: ^server.Response, body: []u8, allocator: mem.Allocator) -> ([]u8, bool) {
	_ = user
	_ = req
	_ = res
	v, ok := hg.decode_i64_le(body)
	if !ok do return nil, false
	raw := hg.encode_i64_le(v * 2)
	out := make([]u8, 8, allocator)
	copy(out, raw[:])
	return out, true
}

app_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	app := cast(^App)user
	if server.action_table_dispatch(&app.table, req, res) do return

	if req.path == "/huginn.js" {
		res.status = 200
		res.headers = js_headers[:]
		res.body = app.js
		return
	}
	if req.path == "/rpc.wasm" {
		res.status = 200
		res.headers = wasm_headers[:]
		res.body = app.wasm
		return
	}
	if req.path == "/" {
		sb := strings.builder_make()
		strings.write_string(&sb, `<!doctype html><html><head><meta charset="utf-8"><title>Huginn RPC</title></head><body>`)
		strings.write_string(&sb, `<h1>Huginn RPC server action</h1>`)
		server.render_island(&sb, "Rpc", nil, `<div><span class="value">5</span><button class="double">double</button></div>`)
		strings.write_string(&sb, `<script src="/huginn.js"></script><script>Huginn.load("/rpc.wasm");</script></body></html>`)
		res.status = 200
		res.headers = html_headers[:]
		res.body = transmute([]u8)strings.to_string(sb)
		return
	}
	res.status = 404
	res.body = transmute([]u8)string("not found")
}

main :: proc() {
	port := 8082
	app := App{}
	server.action_table_init(&app.table)
	defer server.action_table_destroy(&app.table)
	server.action_table_add(&app.table, "double", nil, double_action)

	js, jerr := os.read_entire_file("dom/huginn.js", context.allocator)
	if jerr != nil {
		fmt.eprintln("cannot read dom/huginn.js")
		os.exit(1)
	}
	wasm, werr := os.read_entire_file("examples/rpc_wasm/rpc.wasm", context.allocator)
	if werr != nil {
		fmt.eprintln("cannot read examples/rpc_wasm/rpc.wasm")
		os.exit(1)
	}
	app.js = js
	app.wasm = wasm

	adapter: server_native.Native_Adapter
	server_native.native_adapter_init(&adapter, net.Endpoint{address = net.IP4_Loopback, port = port}, app_handler, rawptr(&app), context.allocator)
	defer server_native.native_adapter_destroy(&adapter)
	fmt.printfln("Huginn RPC demo: http://127.0.0.1:%d/", port)
	_ = server_native.native_adapter_run(&adapter)
}
