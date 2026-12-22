// End-to-end counter island demo server.
//
// Build & run from the repository root:
//   odin build examples/counter_wasm/counter.odin -file -target:js_wasm32 \
//       -out:examples/counter_wasm/counter.wasm
//   odin run examples/counter_wasm_server/server.odin -file -- 8080
//
// Then open http://127.0.0.1:8080/ — SSR sends the island HTML, JS walks the
// existing DOM and Wasm hydrates the counter without recreating nodes.
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import hg "../../core"
import server "../../server"
import server_native "../../server/native"

App :: struct {
	js:   []u8,
	wasm: []u8,
}

js_headers := [1]server.Header{
	{name = "Content-Type", value = "application/javascript; charset=utf-8"},
}

wasm_headers := [1]server.Header{
	{name = "Content-Type", value = "application/wasm"},
}

html_headers := [1]server.Header{
	{name = "Content-Type", value = "text/html; charset=utf-8"},
}

parse_port :: proc(s: string) -> (int, bool) {
	value := 0
	if len(s) == 0 do return 0, false
	for i in 0..<len(s) {
		c := s[i]
		if c < '0' || c > '9' do return 0, false
		value = value * 10 + int(c - '0')
	}
	if value <= 0 || value > 65535 do return 0, false
	return value, true
}

app_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	app := cast(^App)user

	if req.path == "/huginn.js" {
		res.status = 200
		res.headers = js_headers[:]
		res.body = app.js
		return
	}

	if req.path == "/counter.wasm" {
		res.status = 200
		res.headers = wasm_headers[:]
		res.body = app.wasm
		return
	}

	if req.path == "/" {
		// Request scope allocator: these allocations are released after the
		// response is serialized (server.Request_Hooks leave).
		w := hg.writer_init()
		hg.write_i64(&w, 10)

		sb := strings.builder_make()
		strings.write_string(&sb, `<!doctype html><html><head><meta charset="utf-8"><title>Huginn Counter</title></head><body>`)
		strings.write_string(&sb, `<h1>Huginn SSR + Wasm island</h1>`)
		server.render_island(&sb, "Counter", hg.writer_bytes(&w), `<div><span>0</span><button>+1</button></div>`)
		strings.write_string(&sb, `<script src="/huginn.js"></script>`)
		strings.write_string(&sb, `<script>Huginn.load("/counter.wasm");</script>`)
		strings.write_string(&sb, `</body></html>`)

		res.status = 200
		res.headers = html_headers[:]
		res.body = transmute([]u8)strings.to_string(sb)
		return
	}

	res.status = 404
	res.body = transmute([]u8)string("not found")
}

main :: proc() {
	port := 8080
	if len(os.args) > 1 {
		if p, ok := parse_port(os.args[1]); ok {
			port = p
		} else {
			fmt.eprintln("usage: server [port]")
			os.exit(1)
		}
	}

	js_path := "dom/huginn.js"
	wasm_path := "examples/counter_wasm/counter.wasm"
	js, jerr := os.read_entire_file(js_path, context.allocator)
	if jerr != nil {
		fmt.eprintfln("cannot read %s: %v", js_path, jerr)
		fmt.eprintln("run from the repository root")
		os.exit(1)
	}
	wasm, werr := os.read_entire_file(wasm_path, context.allocator)
	if werr != nil {
		fmt.eprintfln("cannot read %s: %v", wasm_path, werr)
		fmt.eprintln("build it first: odin build examples/counter_wasm/counter.odin -file -target:js_wasm32 -out:examples/counter_wasm/counter.wasm")
		os.exit(1)
	}

	app := App{js = js, wasm = wasm}
	adapter: server_native.Native_Adapter
	server_native.native_adapter_init(
		&adapter,
		net.Endpoint{address = net.IP4_Loopback, port = port},
		app_handler,
		rawptr(&app),
		context.allocator,
	)
	defer server_native.native_adapter_destroy(&adapter)

	fmt.printfln("Huginn counter demo: http://127.0.0.1:%d/", port)
	_ = server_native.native_adapter_run(&adapter)
}
