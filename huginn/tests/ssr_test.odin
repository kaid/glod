package tests

import "core:encoding/base64"
import "core:strings"
import "core:testing"
import hg "../core"
import server "../server"

@(test)
test_ssr_island_renders_base64_binary_props :: proc(t: ^testing.T) {
	w := hg.writer_init()
	defer hg.writer_destroy(&w)
	hg.write_i64(&w, 10)
	hg.write_string(&w, "hello")

	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	server.render_island(&sb, "Counter", hg.writer_bytes(&w), `<div><span>0</span><button>+1</button></div>`)
	html := strings.to_string(sb)

	expect_true(t, strings.has_prefix(html, `<huginn-island name="Counter" data-props="`))
	expect_true(t, strings.has_suffix(html, `<div><span>0</span><button>+1</button></div></huginn-island>`))

	// Extract data-props and decode it back to the same binary payload.
	key := `data-props="`
	i := strings.index(html, key)
	expect_true(t, i >= 0)
	start := i + len(key)
	end := strings.index(html[start:], `"`)
	expect_true(t, end >= 0)
	b64 := html[start:start + end]

	decoded, derr := base64.decode(b64)
	expect_true(t, derr == nil)
	defer delete(decoded)

	r := hg.reader_init(decoded)
	v, ok := hg.read_i64(&r)
	expect_true(t, ok)
	testing.expect_value(t, v, i64(10))
	s, sok := hg.read_string(&r)
	expect_true(t, sok)
	testing.expect_value(t, s, "hello")
	testing.expect_value(t, hg.reader_remaining(&r), 0)
}

@(test)
test_ssr_island_escapes_name_and_omits_empty_props :: proc(t: ^testing.T) {
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	server.render_island(&sb, `A"B&<`, nil, "x")
	html := strings.to_string(sb)
	testing.expect_value(t, html, `<huginn-island name="A&quot;B&amp;&lt;">x</huginn-island>`)
}

SsR_Handler_State :: struct {
	inner: string,
	sb:    strings.Builder,
}

ssr_page_headers := [1]server.Header{
	{name = "Content-Type", value = "text/html; charset=utf-8"},
}

ssr_page_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	st := cast(^SsR_Handler_State)user
	_ = req
	w := hg.writer_init()
	defer hg.writer_destroy(&w)
	hg.write_i64(&w, 7)

	strings.builder_reset(&st.sb)
	strings.write_string(&st.sb, `<!doctype html><body><h1>海洋</h1>`)
	server.render_island(&st.sb, "Counter", hg.writer_bytes(&w), st.inner)
	strings.write_string(&st.sb, `</body>`)

	res.status = 200
	res.headers = ssr_page_headers[:]
	// body must remain alive until the server serializes the response
	res.body = transmute([]u8)strings.to_string(st.sb)
}

@(test)
test_ssr_island_through_http_memory_adapter :: proc(t: ^testing.T) {
	ma: server.Memory_Adapter
	server.memory_adapter_init(&ma)
	defer server.memory_adapter_destroy(&ma)

	st := SsR_Handler_State{
		inner = `<div><span>0</span><button>+1</button></div>`,
		sb    = strings.builder_make(),
	}
	defer strings.builder_destroy(&st.sb)
	ap := server.memory_adapter(&ma)
	expect_true(t, ap->start(ssr_page_handler, rawptr(&st)))

	out := server.memory_adapter_exchange(&ma, transmute([]u8)string("GET / HTTP/1.1\r\nHost: x\r\n\r\n"))
	defer delete(out)
	resp := string(out)

	expect_true(t, strings.has_prefix(resp, "HTTP/1.1 200 OK\r\n"))
	expect_true(t, strings.contains(resp, "Content-Type: text/html; charset=utf-8\r\n"))
	expect_true(t, strings.contains(resp, `<huginn-island name="Counter" data-props="`))
	expect_true(t, strings.contains(resp, `<div><span>0</span><button>+1</button></div></huginn-island>`))
	ap->stop()
}

@(test)
test_server_island_patch_chunk_protocol :: proc(t: ^testing.T) {
	script := server.island_patch_chunked_script("Counter", "<div>hello island</div>", 2, 8)
	expect_true(t, strings.contains(script, "beginIslandPatch"))
	expect_true(t, strings.contains(script, "islandPatchChunk"))
	expect_true(t, strings.contains(script, "finishIslandPatch"))
	// Small chunk size should emit multiple chunk scripts.
	first := strings.index(script, "islandPatchChunk")
	second := strings.index(script[first + 1:], "islandPatchChunk")
	expect_true(t, second >= 0)
	expect_true(t, strings.contains(script, "<script>"))

	err_script := server.island_patch_error_script("Counter", "boom <script>")
	expect_true(t, strings.contains(err_script, "patchIslandError"))
	expect_true(t, strings.contains(err_script, "role"))
	expect_true(t, !strings.contains(err_script, "boom <script>"))
}
