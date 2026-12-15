#+build !js
// SFC-generated SSR demo server.
//
// From repository root:
//   odin run compiler/huginc -file -- examples/sfc_counter/counter.hg \
//       examples/sfc_counter/gen components ../../../core ../../../dom
//   odin build examples/sfc_counter -out:/tmp/huginn_sfc_server
//   /tmp/huginn_sfc_server 8081
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import hg "../../core"
import server "../../server"
import server_native "../../server/native"
import components "./gen"

App :: struct {
	table: server.Action_Table,
	js:    []u8,
	wasm:  []u8,
}

html_headers := [1]server.Header{
	{name = "Content-Type", value = "text/html; charset=utf-8"},
}
js_headers := [1]server.Header{
	{name = "Content-Type", value = "application/javascript; charset=utf-8"},
}
wasm_headers := [1]server.Header{
	{name = "Content-Type", value = "application/wasm"},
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

	if server.action_table_dispatch(&app.table, req, res) do return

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
		env := hg.get_env()
		scope := env.current_scope
		props := components.Props{initial = 10}
		ctx := new(components.State, hg.allocator(scope))
		components.setup(ctx, props)

		props_writer := hg.writer_init()
		_ = hg.encode_typed(&props_writer, &props)

		// Request-scope allocations are released after the response is serialized.
		inner := strings.builder_make()
		components.ssr_Counter(&inner, ctx)

		page := strings.builder_make()
		strings.write_string(&page, `<!doctype html><html><head><meta charset="utf-8"><title>Huginn SFC Counter</title><style>`)
		strings.write_string(&page, components.style_Counter())
		strings.write_string(&page, `</style></head><body>`)
		strings.write_string(&page, `<h1>Huginn SFC SSR + Wasm island</h1>`)
		server.render_island(&page, "Counter", hg.writer_bytes(&props_writer), strings.to_string(inner))
		strings.write_string(&page, `<script src="/huginn.js"></script>`)
		strings.write_string(&page, `<script>Huginn.load("/counter.wasm");</script>`)
		strings.write_string(&page, `</body></html>`)

		res.status = 200
		res.headers = html_headers[:]
		res.body = transmute([]u8)strings.to_string(page)
		return
	}

	res.status = 404
	res.body = transmute([]u8)string("not found")
}

main :: proc() {
	port := 8081
	if len(os.args) > 1 {
		if p, ok := parse_port(os.args[1]); ok {
			port = p
		} else {
			fmt.eprintln("usage: server [port]")
			os.exit(1)
		}
	}

	js, jerr := os.read_entire_file("dom/huginn.js", context.allocator)
	if jerr != nil {
		fmt.eprintfln("cannot read dom/huginn.js: %v", jerr)
		fmt.eprintln("run from the repository root")
		os.exit(1)
	}
	wasm, werr := os.read_entire_file("examples/sfc_counter/counter.wasm", context.allocator)
	if werr != nil {
		fmt.eprintfln("cannot read examples/sfc_counter/counter.wasm: %v", werr)
		fmt.eprintln("build it first: odin build examples/sfc_counter -target:js_wasm32 -out:examples/sfc_counter/counter.wasm")
		os.exit(1)
	}

	app := App{js = js, wasm = wasm}
	server.action_table_init(&app.table)
	defer server.action_table_destroy(&app.table)
	server.action_table_set_fallback(&app.table, nil, components.huginn_action_fallback)

	adapter: server_native.Native_Adapter
	server_native.native_adapter_init(
		&adapter,
		net.Endpoint{address = net.IP4_Loopback, port = port},
		app_handler,
		rawptr(&app),
		context.allocator,
	)
	defer server_native.native_adapter_destroy(&adapter)

	fmt.printfln("Huginn SFC counter demo: http://127.0.0.1:%d/", port)
	_ = server_native.native_adapter_run(&adapter)
}
