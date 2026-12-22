#+build !js
// Native SSR prefetch demo for the SFC Resource island:
// - a tiny background HTTP data server (separate from the event loop) returns 41
// - the request handler installs driver_native's blocking Net_Capability
// - setup() creates the Resource, synchronously fetches 41, and SSR renders it
// - browser hydration then decodes the same Props(url) and fetches client-side
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:thread"
import hg "../../core"
import server "../../server"
import server_native "../../server/native"
import driver_native "../../drivers/native"
import components "./gen"

App :: struct {
	js:       []u8,
	wasm:     []u8,
	data_url: string,
	net:      hg.Net_Capability,
}

Data_Server :: struct {
	listener: net.TCP_Socket,
}

data_server_thread :: proc(s: ^Data_Server) {
	for {
		client, _, err := net.accept_tcp(s.listener)
		if err != nil do break
		buf: [2048]u8
		_, _ = net.recv_tcp(client, buf[:])
		resp := "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: 2\r\nConnection: close\r\n\r\n41"
		raw := transmute([]u8)string(resp)
		sent := 0
		for sent < len(raw) {
			n, serr := net.send_tcp(client, raw[sent:])
			if serr != nil || n <= 0 do break
			sent += n
		}
		net.close(net.Any_Socket(client))
	}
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
	if req.path == "/resource.wasm" {
		res.status = 200
		res.headers = wasm_headers[:]
		res.body = app.wasm
		return
	}
	if req.path == "/" {
		env := hg.get_env()
		scope := env.current_scope
		env.net = &app.net

		props := components.Props{initial = 0, url = app.data_url}
		props_writer := hg.writer_init()
		_ = hg.encode_typed(&props_writer, &props)

		ctx := new(components.State, hg.allocator(scope))
		components.setup(ctx, props) // blocking prefetch completes synchronously

		inner := strings.builder_make()
		components.ssr_Resource(&inner, ctx)

		page := strings.builder_make()
		strings.write_string(&page, `<!doctype html><html><head><meta charset="utf-8"><title>Huginn SFC Resource</title><style>`)
		strings.write_string(&page, components.style_Resource())
		strings.write_string(&page, `</style></head><body>`)
		strings.write_string(&page, `<h1>Huginn SSR prefetch + hydrate fetch</h1>`)
		server.render_island(&page, "Resource", hg.writer_bytes(&props_writer), strings.to_string(inner))
		strings.write_string(&page, `<script src="/huginn.js"></script><script>Huginn.load("/resource.wasm");</script></body></html>`)
		res.status = 200
		res.headers = html_headers[:]
		res.body = transmute([]u8)strings.to_string(page)
		return
	}
	res.status = 404
	res.body = transmute([]u8)string("not found")
}

main :: proc() {
	data_listener, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if lerr != nil {
		fmt.eprintln("cannot start data server")
		os.exit(1)
	}
	ep, eperr := net.bound_endpoint(net.Any_Socket(data_listener))
	if eperr != nil {
		fmt.eprintln("cannot get data server endpoint")
		os.exit(1)
	}
	dsrv := new(Data_Server)
	dsrv.listener = data_listener
	_ = thread.create_and_start_with_poly_data(dsrv, data_server_thread)

	js, jerr := os.read_entire_file("dom/huginn.js", context.allocator)
	if jerr != nil {
		fmt.eprintln("cannot read dom/huginn.js")
		os.exit(1)
	}
	wasm, werr := os.read_entire_file("examples/sfc_resource/resource.wasm", context.allocator)
	if werr != nil {
		fmt.eprintln("cannot read examples/sfc_resource/resource.wasm")
		os.exit(1)
	}
	app := App{
		js       = js,
		wasm     = wasm,
		data_url = fmt.aprintf("http://127.0.0.1:%d/data", ep.port),
		net      = driver_native.net_capability(),
	}
	adapter: server_native.Native_Adapter
	server_native.native_adapter_init(&adapter, net.Endpoint{address = net.IP4_Loopback, port = 8083}, app_handler, rawptr(&app), context.allocator)
	defer server_native.native_adapter_destroy(&adapter)
	fmt.printfln("Huginn SFC resource SSR demo: http://127.0.0.1:8083/  (data %s)", app.data_url)
	_ = server_native.native_adapter_run(&adapter)
}
