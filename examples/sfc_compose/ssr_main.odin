#+build !js
// SSR server for nested-island composition: Page renders <Counter initial={5}/>
// as a nested <huginn-island> with binary props and prefetched child HTML.
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import hg "../../core"
import server "../../server"
import server_native "../../server/native"
import page "./gen/page"
import counter "./gen/counter"

App :: struct {
	js:   []u8,
	wasm: []u8,
}

html_headers := [1]server.Header{{name = "Content-Type", value = "text/html; charset=utf-8"}}
js_headers := [1]server.Header{{name = "Content-Type", value = "application/javascript; charset=utf-8"}}
wasm_headers := [1]server.Header{{name = "Content-Type", value = "application/wasm"}}

app_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	app := cast(^App)user
	if req.path == "/huginn.js" {
		res.status = 200
		res.headers = js_headers[:]
		res.body = app.js
		return
	}
	if req.path == "/compose.wasm" {
		res.status = 200
		res.headers = wasm_headers[:]
		res.body = app.wasm
		return
	}
	if req.path == "/" {
		env := hg.get_env()
		scope := env.current_scope
		props := page.Props{start = 5}
		writer := hg.writer_init()
		_ = hg.encode_typed(&writer, &props)
		ctx := new(page.State, hg.allocator(scope))
		page.setup(ctx, props)
		inner := strings.builder_make()
		page.ssr_Page(&inner, ctx)

		html := strings.builder_make()
		strings.write_string(&html, `<!doctype html><html><head><meta charset="utf-8"><title>Huginn Compose</title><style>`)
		strings.write_string(&html, page.style_Page())
		strings.write_string(&html, counter.style_Counter())
		strings.write_string(&html, `</style></head><body><h1>Huginn composed islands</h1>`)
		server.render_island(&html, "Page", hg.writer_bytes(&writer), strings.to_string(inner))
		strings.write_string(&html, `<script src="/huginn.js"></script><script>Huginn.load("/compose.wasm");</script></body></html>`)
		res.status = 200
		res.headers = html_headers[:]
		res.body = transmute([]u8)strings.to_string(html)
		return
	}
	res.status = 404
	res.body = transmute([]u8)string("not found")
}

main :: proc() {
	js, jerr := os.read_entire_file("dom/huginn.js", context.allocator)
	if jerr != nil {
		fmt.eprintln("cannot read dom/huginn.js")
		os.exit(1)
	}
	wasm, werr := os.read_entire_file("examples/sfc_compose/compose.wasm", context.allocator)
	if werr != nil {
		fmt.eprintln("cannot read examples/sfc_compose/compose.wasm")
		os.exit(1)
	}
	app := App{js = js, wasm = wasm}
	adapter: server_native.Native_Adapter
	server_native.native_adapter_init(&adapter, net.Endpoint{address = net.IP4_Loopback, port = 8084}, app_handler, rawptr(&app), context.allocator)
	defer server_native.native_adapter_destroy(&adapter)
	fmt.println("Huginn compose demo: http://127.0.0.1:8084/")
	_ = server_native.native_adapter_run(&adapter)
}
