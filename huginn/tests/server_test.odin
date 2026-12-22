package tests

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import server "../server"
import hg "../core"

Test_Server_State :: struct {
	calls: int,
}

test_response_headers := [1]server.Header{
	{name = "Content-Type", value = "text/plain"},
}

test_server_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	st := cast(^Test_Server_State)user
	st.calls += 1
	res.headers = test_response_headers[:]

	if req.path == "/echo" {
		res.status = 200
		res.body = transmute([]u8)req.query
	} else if req.path == "/post" {
		res.status = 201
		res.body = req.body
	} else if req.path == "/bye" {
		res.status = 200
		res.body = transmute([]u8)string("bye")
	} else if req.path == "/head" {
		res.status = 200
		res.body = transmute([]u8)string("hello")
	} else {
		res.status = 200
		res.body = transmute([]u8)req.path
	}
}

make_conn :: proc(conn: ^server.Connection, allocator: mem.Allocator, state: ^Test_Server_State) {
	server.conn_init(conn, allocator, test_server_handler, rawptr(state))
}

@(test)
test_server_http_partial_feed_and_keep_alive :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	state := Test_Server_State{}
	conn: server.Connection
	make_conn(&conn, alloc, &state)
	defer server.conn_destroy(&conn)

	raw := transmute([]u8)string("GET /echo?x=1 HTTP/1.1\r\nHost: test\r\n\r\n")
	expect_true(t, server.conn_feed(&conn, raw[:20]))
	testing.expect_value(t, len(server.conn_pending_output(&conn)), 0)
	testing.expect_value(t, state.calls, 0)

	expect_true(t, server.conn_feed(&conn, raw[20:]))
	testing.expect_value(t, state.calls, 1)

	out := string(server.conn_pending_output(&conn))
	expect_true(t, strings.has_prefix(out, "HTTP/1.1 200 OK\r\n"))
	expect_true(t, strings.contains(out, "Content-Type: text/plain\r\n"))
	expect_true(t, strings.contains(out, "Content-Length: 3\r\n"))
	expect_true(t, strings.contains(out, "Connection: keep-alive\r\n"))
	expect_true(t, strings.has_suffix(out, "\r\n\r\nx=1"))

	server.conn_consume_output(&conn, len(conn.out_buf))
	expect_true(t, !server.conn_is_closed(&conn))
	expect_true(t, !server.conn_finished(&conn))

	server.conn_destroy(&conn)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(test)
test_server_http_post_body_waits_for_bytes :: proc(t: ^testing.T) {
	state := Test_Server_State{}
	conn: server.Connection
	make_conn(&conn, context.allocator, &state)
	defer server.conn_destroy(&conn)

	head := transmute([]u8)string("POST /post HTTP/1.1\r\nContent-Length: 5\r\n\r\n")
	body := transmute([]u8)string("hello")

	expect_true(t, server.conn_feed(&conn, head))
	testing.expect_value(t, state.calls, 0)
	testing.expect_value(t, len(server.conn_pending_output(&conn)), 0)

	expect_true(t, server.conn_feed(&conn, body[:2]))
	testing.expect_value(t, state.calls, 0)

	expect_true(t, server.conn_feed(&conn, body[2:]))
	testing.expect_value(t, state.calls, 1)

	out := string(server.conn_pending_output(&conn))
	expect_true(t, strings.has_prefix(out, "HTTP/1.1 201 Created\r\n"))
	expect_true(t, strings.contains(out, "Content-Length: 5\r\n"))
	expect_true(t, strings.has_suffix(out, "\r\n\r\nhello"))
}

@(test)
test_server_http_pipelining_and_connection_close :: proc(t: ^testing.T) {
	state := Test_Server_State{}
	conn: server.Connection
	make_conn(&conn, context.allocator, &state)
	defer server.conn_destroy(&conn)

	piped := transmute([]u8)string("GET /a HTTP/1.1\r\n\r\nGET /b HTTP/1.1\r\n\r\n")
	expect_true(t, server.conn_feed(&conn, piped))
	testing.expect_value(t, state.calls, 2)

	out := string(server.conn_pending_output(&conn))
	// `/a` and `/b` appear as response bodies at the end of each response.
	first := strings.index(out, "\r\n\r\n/a")
	second := strings.index(out, "\r\n\r\n/b")
	expect_true(t, first >= 0)
	expect_true(t, second > first)

	server.conn_consume_output(&conn, len(conn.out_buf))
	expect_true(t, !server.conn_is_closed(&conn))

	bye := transmute([]u8)string("GET /bye HTTP/1.1\r\nConnection: close\r\n\r\n")
	expect_true(t, !server.conn_feed(&conn, bye)) // closes after this request
	testing.expect_value(t, state.calls, 3)
	out = string(server.conn_pending_output(&conn))
	expect_true(t, strings.contains(out, "Connection: close\r\n"))
	expect_true(t, strings.has_suffix(out, "\r\n\r\nbye"))
	expect_true(t, server.conn_is_closed(&conn))
	expect_true(t, !server.conn_finished(&conn))

	server.conn_consume_output(&conn, len(conn.out_buf))
	expect_true(t, server.conn_finished(&conn))
}

@(test)
test_server_http_errors_and_limits :: proc(t: ^testing.T) {
	state := Test_Server_State{}
	conn: server.Connection
	make_conn(&conn, context.allocator, &state)
	defer server.conn_destroy(&conn)

	// Malformed request line -> 400 + close.
	_ = server.conn_feed(&conn, transmute([]u8)string("GARBAGE\r\n\r\n"))
	out := string(server.conn_pending_output(&conn))
	expect_true(t, strings.has_prefix(out, "HTTP/1.1 400 Bad Request\r\n"))
	expect_true(t, server.conn_is_closed(&conn))
	testing.expect_value(t, state.calls, 0)

	// Body larger than max_body -> 413 + close.
	server.conn_destroy(&conn)
	server.conn_init(&conn, context.allocator, test_server_handler, rawptr(&state))
	conn.max_body = 4
	_ = server.conn_feed(&conn, transmute([]u8)string("POST /post HTTP/1.1\r\nContent-Length: 5\r\n\r\nhello"))
	out = string(server.conn_pending_output(&conn))
	expect_true(t, strings.has_prefix(out, "HTTP/1.1 413 Payload Too Large\r\n"))
	expect_true(t, server.conn_is_closed(&conn))

	// Head buffer limit without terminator -> 431 + close.
	server.conn_destroy(&conn)
	server.conn_init(&conn, context.allocator, test_server_handler, rawptr(&state))
	conn.max_head = 8
	_ = server.conn_feed(&conn, transmute([]u8)string("GET / HTTP/1.1\r\nX: abc"))
	out = string(server.conn_pending_output(&conn))
	expect_true(t, strings.has_prefix(out, "HTTP/1.1 431 Request Header Fields Too Large\r\n"))
	expect_true(t, server.conn_is_closed(&conn))
}

@(test)
test_server_http_head_has_content_length_without_body :: proc(t: ^testing.T) {
	state := Test_Server_State{}
	conn: server.Connection
	make_conn(&conn, context.allocator, &state)
	defer server.conn_destroy(&conn)

	expect_true(t, server.conn_feed(&conn, transmute([]u8)string("HEAD /head HTTP/1.1\r\n\r\n")))
	out := string(server.conn_pending_output(&conn))
	expect_true(t, strings.has_prefix(out, "HTTP/1.1 200 OK\r\n"))
	expect_true(t, strings.contains(out, "Content-Length: 5\r\n"))
	expect_true(t, strings.has_suffix(out, "\r\n\r\n"))
}

@(test)
test_server_memory_adapter_exchange :: proc(t: ^testing.T) {
	ma: server.Memory_Adapter
	server.memory_adapter_init(&ma)
	defer server.memory_adapter_destroy(&ma)

	state := Test_Server_State{}
	adapter := server.memory_adapter(&ma)
	ap := &adapter
	expect_true(t, ap->start(test_server_handler, rawptr(&state)))

	out := server.memory_adapter_exchange(
		&ma,
		transmute([]u8)string("GET /echo?via=adapter HTTP/1.1\r\n\r\n"),
	)
	defer delete(out)

	s := string(out)
	expect_true(t, strings.has_prefix(s, "HTTP/1.1 200 OK\r\n"))
	expect_true(t, strings.has_suffix(s, "\r\n\r\nvia=adapter"))
	testing.expect_value(t, state.calls, 1)

	// Header lookup is case-insensitive.
	hv, ok := server.header_get([]server.Header{{name = "Content-Type", value = "text/plain"}}, "content-type")
	expect_true(t, ok)
	testing.expect_value(t, hv, "text/plain")
	ap->stop()
}

@(test)
test_server_respond_helpers :: proc(t: ^testing.T) {
	res: server.Response
	server.respond_json(&res, 201, `{"ok":true}`)
	defer delete(res.headers)
	testing.expect_value(t, res.status, 201)
	testing.expect_value(t, string(res.body), `{"ok":true}`)
	ct, ok := server.header_get(res.headers, "content-type")
	expect_true(t, ok)
	testing.expect_value(t, ct, "application/json; charset=utf-8")

	res2: server.Response
	server.respond_text(&res2, 404, "missing")
	defer delete(res2.headers)
	testing.expect_value(t, res2.status, 404)
	testing.expect_value(t, string(res2.body), "missing")
	ct2, ok2 := server.header_get(res2.headers, "content-type")
	expect_true(t, ok2)
	testing.expect_value(t, ct2, "text/plain; charset=utf-8")
}

@(test)
test_server_redirect_and_cookies :: proc(t: ^testing.T) {
	res: server.Response
	server.respond_redirect(&res, "/next")
	defer delete(res.headers)
	testing.expect_value(t, res.status, 303)
	loc, ok := server.header_get(res.headers, "Location")
	expect_true(t, ok)
	testing.expect_value(t, loc, "/next")
	testing.expect_value(t, len(res.body), 0)

	req := server.Request{
		headers = []server.Header{
			{name = "Cookie", value = "a=1; subscribed_email=ada@huginn.dev; b=2"},
		},
	}
	testing.expect_value(t, server.cookie_get(&req, "subscribed_email"), "ada@huginn.dev")
	testing.expect_value(t, server.cookie_get(&req, "a"), "1")
	testing.expect_value(t, server.cookie_get(&req, "missing"), "")

	res2: server.Response
	server.respond_text(&res2, 200, "ok")
	server.set_cookie(&res2, "subscribed_email", "ada@huginn.dev", server.Cookie_Options{
		path      = "/",
		max_age   = 3600,
		http_only = true,
		secure    = true,
		same_site = "Lax",
	})
	server.set_cookie(&res2, "theme", "dark")
	defer {
		for h in res2.headers {
			if h.name == "Set-Cookie" do delete(h.value)
		}
		delete(res2.headers)
	}
	testing.expect_value(t, res2.status, 200)
	ct, ct_ok := server.header_get(res2.headers, "Content-Type")
	expect_true(t, ct_ok)
	testing.expect_value(t, ct, "text/plain; charset=utf-8")
	cookie_count := 0
	first_cookie := ""
	second_cookie := ""
	for h in res2.headers {
		if h.name == "Set-Cookie" {
			if cookie_count == 0 do first_cookie = h.value
			if cookie_count == 1 do second_cookie = h.value
			cookie_count += 1
		}
	}
	testing.expect_value(t, cookie_count, 2)
	testing.expect_value(t, first_cookie, "subscribed_email=ada@huginn.dev; Path=/; Max-Age=3600; HttpOnly; Secure; SameSite=Lax")
	testing.expect_value(t, second_cookie, "theme=dark; Path=/")

	// set_header replaces case-insensitively without mutating the old slice.
	old_headers := []server.Header{{name = "content-type", value = "text/plain"}}
	res3: server.Response
	res3.headers = old_headers
	server.set_header(&res3, "Content-Type", "application/json")
	defer delete(res3.headers)
	testing.expect_value(t, len(res3.headers), 1)
	testing.expect_value(t, res3.headers[0].value, "application/json")
	testing.expect_value(t, old_headers[0].value, "text/plain")
}

@(test)
test_server_signed_cookie :: proc(t: ^testing.T) {
	res: server.Response
	server.cookie_set_signed(&res, "session", "user=ada@huginn.dev", "s3cret", server.Cookie_Options{
		path      = "/",
		max_age   = 3600,
		http_only = true,
		same_site = "Lax",
	})
	defer {
		for h in res.headers {
			if h.name == "Set-Cookie" do delete(h.value)
		}
		delete(res.headers)
	}
	cookie_value := ""
	found := false
	for h in res.headers {
		if h.name == "Set-Cookie" {
			prefix := "session="
			if strings.has_prefix(h.value, prefix) {
				rest := h.value[len(prefix):]
				semi := strings.index_byte(rest, ';')
				cookie_value = semi >= 0 ? rest[:semi] : rest
				found = true
				break
			}
		}
	}
	expect_true(t, found)
	expect_true(t, strings.contains(cookie_value, "."))
	expect_true(t, !strings.contains(cookie_value, "ada@huginn.dev"))

	req := server.Request{headers = []server.Header{{name = "Cookie", value = strings.concatenate([]string{"session=", cookie_value})}}}
	val, ok := server.cookie_get_signed(&req, "session", "s3cret")
	expect_true(t, ok)
	testing.expect_value(t, val, "user=ada@huginn.dev")
	delete(val)

	bad, bad_ok := server.cookie_get_signed(&req, "session", "wrong-secret")
	expect_true(t, !bad_ok)
	testing.expect_value(t, bad, "")
	delete(bad)

	// Tamper with one hex character in the signature.
	last := cookie_value[len(cookie_value) - 1]
	replacement := last == '0' ? "1" : "0"
	tampered := strings.concatenate([]string{cookie_value[:len(cookie_value) - 1], replacement})
	req2 := server.Request{headers = []server.Header{{name = "Cookie", value = strings.concatenate([]string{"session=", tampered})}}}
	tv, tok := server.cookie_get_signed(&req2, "session", "s3cret")
	expect_true(t, !tok)
	testing.expect_value(t, tv, "")
	delete(tv)

	// Missing cookie.
	req3 := server.Request{}
	mv, mok := server.cookie_get_signed(&req3, "session", "s3cret")
	expect_true(t, !mok)
	testing.expect_value(t, mv, "")
	delete(mv)
}

@(test)
test_server_session_expiry_and_key_rotation :: proc(t: ^testing.T) {
	res: server.Response
	server.session_set(&res, "sid", "user=ada@huginn.dev", "current", 3600, server.Cookie_Options{
		http_only = true,
		same_site = "Lax",
	})
	defer {
		for h in res.headers {
			if h.name == "Set-Cookie" do delete(h.value)
		}
		delete(res.headers)
	}
	cookie_value := ""
	found := false
	for h in res.headers {
		if h.name == "Set-Cookie" {
			prefix := "sid="
			if strings.has_prefix(h.value, prefix) {
				rest := h.value[len(prefix):]
				semi := strings.index_byte(rest, ';')
				cookie_value = semi >= 0 ? rest[:semi] : rest
				found = true
			}
		}
	}
	expect_true(t, found)
	// token = hex(value) "." expiry "." hex(tag)
	dot1 := strings.index_byte(cookie_value, '.')
	expect_true(t, dot1 > 0)
	rest := cookie_value[dot1 + 1:]
	dot2 := strings.index_byte(rest, '.')
	expect_true(t, dot2 > 0)
	expect_true(t, !strings.contains(cookie_value, "ada@huginn.dev"))

	cookie_header := strings.concatenate([]string{"sid=", cookie_value})
	req := server.Request{headers = []server.Header{{name = "Cookie", value = cookie_header}}}
	val, ok := server.session_get(&req, "sid", "current")
	expect_true(t, ok)
	testing.expect_value(t, val, "user=ada@huginn.dev")
	delete(val)

	// Wrong secret fails.
	bad, bad_ok := server.session_get(&req, "sid", "wrong")
	expect_true(t, !bad_ok)
	testing.expect_value(t, bad, "")
	delete(bad)

	// Key rotation: current + previous secrets both verified.
	secrets := [3]string{"new-current", "current", "old"}
	rot_val, rot_ok := server.session_get_any(&req, "sid", secrets[:])
	expect_true(t, rot_ok)
	testing.expect_value(t, rot_val, "user=ada@huginn.dev")
	delete(rot_val)

	// Expired token fails even with the right secret.
	expired_res: server.Response
	server.session_set(&expired_res, "sid", "user=ada@huginn.dev", "current", -10)
	defer {
		for h in expired_res.headers {
			if h.name == "Set-Cookie" do delete(h.value)
		}
		delete(expired_res.headers)
	}
	expired_cookie := ""
	for h in expired_res.headers {
		if h.name == "Set-Cookie" {
			rest2 := h.value[len("sid="):]
			semi2 := strings.index_byte(rest2, ';')
			expired_cookie = semi2 >= 0 ? rest2[:semi2] : rest2
		}
	}
	exp_req := server.Request{headers = []server.Header{{name = "Cookie", value = strings.concatenate([]string{"sid=", expired_cookie})}}}
	exp_val, exp_ok := server.session_get(&exp_req, "sid", "current")
	expect_true(t, !exp_ok)
	testing.expect_value(t, exp_val, "")
	delete(exp_val)

	// Tampering with expiry fails signature verification.
	tampered := cookie_value
	// flip a character in the expiry digits between the two dots
	exp_start := dot1 + 1
	ch := tampered[exp_start]
	repl := ch == '9' ? "8" : "9"
	tampered = strings.concatenate([]string{tampered[:exp_start], repl, tampered[exp_start + 1:]})
	tr_req := server.Request{headers = []server.Header{{name = "Cookie", value = strings.concatenate([]string{"sid=", tampered})}}}
	tr_val, tr_ok := server.session_get(&tr_req, "sid", "current")
	expect_true(t, !tr_ok)
	testing.expect_value(t, tr_val, "")
	delete(tr_val)
}

@(test)
test_server_cookie_clear_and_logout_redirect :: proc(t: ^testing.T) {
	res: server.Response
	server.respond_redirect(&res, "/", 303)
	server.cookie_clear(&res, "subscribed_email", server.Cookie_Options{
		path      = "/",
		http_only = true,
		same_site = "Lax",
	})
	defer {
		for h in res.headers {
			if h.name == "Set-Cookie" do delete(h.value)
		}
		delete(res.headers)
	}
	testing.expect_value(t, res.status, 303)
	loc, loc_ok := server.header_get(res.headers, "Location")
	expect_true(t, loc_ok)
	testing.expect_value(t, loc, "/")
	cookie := ""
	for h in res.headers {
		if h.name == "Set-Cookie" do cookie = h.value
	}
	testing.expect_value(t, cookie, "subscribed_email=; Path=/; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; HttpOnly; SameSite=Lax")
}

@(test)
test_server_request_locals_and_rewrite :: proc(t: ^testing.T) {
	req := server.Request{path = "/old", query = "a=1"}
	server.set_local(&req, "slug", "hello-world")
	testing.expect_value(t, server.get_local(&req, "slug"), "hello-world")
	testing.expect_value(t, server.get_local(&req, "missing"), "")

	server.rewrite_path(&req, "/new?b=2")
	testing.expect_value(t, req.path, "/new")
	testing.expect_value(t, req.query, "b=2")
	server.rewrite_path(&req, "/plain")
	testing.expect_value(t, req.path, "/plain")
	testing.expect_value(t, req.query, "b=2")

	lreq := hg.Load_Request{path = "/new", query = req.query, locals = req.locals}
	testing.expect_value(t, hg.load_local(&lreq, "slug"), "hello-world")
	testing.expect_value(t, hg.load_local(&lreq, "missing"), "")
	delete(req.locals)
}

@(test)
test_server_csrf_same_origin :: proc(t: ^testing.T) {
	// Safe methods ignore Origin.
	safe := server.Request{method = .GET, headers = []server.Header{
		{name = "Host", value = "example.com"},
		{name = "Origin", value = "https://evil.test"},
	}}
	expect_true(t, server.check_same_origin(&safe))

	// Matching Host/Origin authority passes (http or https).
	same1 := server.Request{method = .POST, headers = []server.Header{
		{name = "Host", value = "example.com:8080"},
		{name = "Origin", value = "http://example.com:8080"},
	}}
	expect_true(t, server.check_same_origin(&same1))
	same2 := server.Request{method = .POST, headers = []server.Header{
		{name = "Host", value = "example.com"},
		{name = "Origin", value = "https://example.com"},
	}}
	expect_true(t, server.check_same_origin(&same2))

	// Cross-origin rejected.
	bad := server.Request{method = .POST, headers = []server.Header{
		{name = "Host", value = "example.com"},
		{name = "Origin", value = "https://evil.test"},
	}}
	expect_true(t, !server.check_same_origin(&bad))

	// Null Origin rejected.
	null_origin := server.Request{method = .POST, headers = []server.Header{
		{name = "Host", value = "example.com"},
		{name = "Origin", value = "null"},
	}}
	expect_true(t, !server.check_same_origin(&null_origin))

	// No Origin: non-browser client allowed; cross-site fetch metadata rejected.
	no_origin := server.Request{method = .POST, headers = []server.Header{
		{name = "Host", value = "example.com"},
	}}
	expect_true(t, server.check_same_origin(&no_origin))
	cross_site := server.Request{method = .POST, headers = []server.Header{
		{name = "Host", value = "example.com"},
		{name = "Sec-Fetch-Site", value = "cross-site"},
	}}
	expect_true(t, !server.check_same_origin(&cross_site))

	// Trusted origins allow explicit cross-origin callers.
	trusted := []string{"https://app.trusted.test"}
	trusted_req := server.Request{method = .POST, headers = []server.Header{
		{name = "Host", value = "api.example.com"},
		{name = "Origin", value = "https://app.trusted.test"},
	}}
	expect_true(t, server.check_same_origin(&trusted_req, trusted))

	// Guard helper writes 403 on failure.
	res: server.Response
	ok := server.guard_same_origin(&bad, &res)
	expect_true(t, !ok)
	defer delete(res.headers)
	testing.expect_value(t, res.status, 403)
	testing.expect_value(t, string(res.body), "cross-site request forbidden")
}

@(test)
test_server_session_store_lifecycle :: proc(t: ^testing.T) {
	store: server.Session_Store
	server.session_store_init(&store, context.allocator)
	defer server.session_store_destroy(&store)

	id1 := server.session_store_create(&store, "user=ada@huginn.dev", 3600)
	expect_true(t, len(id1) == 64)
	expect_true(t, !strings.contains(id1, "ada"))
	id2 := server.session_store_create(&store, "user=grace@huginn.dev", 3600)
	expect_true(t, id1 != id2)

	v1, ok1 := server.session_store_get_value(&store, id1)
	expect_true(t, ok1)
	testing.expect_value(t, v1, "user=ada@huginn.dev")
	delete(v1)
	v2, ok2 := server.session_store_get_value(&store, id2)
	expect_true(t, ok2)
	testing.expect_value(t, v2, "user=grace@huginn.dev")
	delete(v2)

	// Revoke session 1 only; replaying its old ID fails, session 2 remains.
	expect_true(t, server.session_store_revoke(&store, id1))
	rv, rok := server.session_store_get_value(&store, id1)
	expect_true(t, !rok)
	testing.expect_value(t, rv, "")
	delete(rv)
	v2b, ok2b := server.session_store_get_value(&store, id2)
	expect_true(t, ok2b)
	testing.expect_value(t, v2b, "user=grace@huginn.dev")
	delete(v2b)
	expect_true(t, !server.session_store_revoke(&store, id1))

	// Expired session fails and is removed.
	exp_id := server.session_store_create(&store, "expired", -10)
	ev, eok := server.session_store_get_value(&store, exp_id)
	expect_true(t, !eok)
	testing.expect_value(t, ev, "")
	delete(ev)
}

@(test)
test_server_session_store_rotate_and_prune :: proc(t: ^testing.T) {
	store: server.Session_Store
	server.session_store_init(&store, context.allocator)
	defer server.session_store_destroy(&store)

	old_id := server.session_store_create(&store, "old-session", 3600)
	old_copy := strings.clone(old_id)
	defer delete(old_copy)
	req := server.Request{headers = []server.Header{
		{name = "Cookie", value = strings.concatenate([]string{"sid=", old_copy})},
	}}
	res: server.Response
	new_id := server.session_store_rotate(&store, &req, &res, "sid", "new-session", 3600, server.Cookie_Options{
		path      = "/",
		http_only = true,
		same_site = "Lax",
	})
	defer {
		for h in res.headers {
			if h.name == "Set-Cookie" do delete(h.value)
		}
		delete(res.headers)
	}
	expect_true(t, len(new_id) == 64)

	// Old session is revoked; new session works.
	ov, ook := server.session_store_get_value(&store, old_copy)
	expect_true(t, !ook)
	testing.expect_value(t, ov, "")
	delete(ov)
	nv, nok := server.session_store_get_value(&store, new_id)
	expect_true(t, nok)
	testing.expect_value(t, nv, "new-session")
	delete(nv)

	// Set-Cookie contains the new opaque ID and attributes.
	cookie := ""
	for h in res.headers {
		if h.name == "Set-Cookie" do cookie = h.value
	}
	expect_true(t, strings.has_prefix(cookie, strings.concatenate([]string{"sid=", new_id})))
	expect_true(t, strings.contains(cookie, "Path=/"))
	expect_true(t, strings.contains(cookie, "Max-Age=3600"))
	expect_true(t, strings.contains(cookie, "HttpOnly"))
	expect_true(t, strings.contains(cookie, "SameSite=Lax"))

	// Prune removes expired records but keeps valid ones.
	exp_id := server.session_store_create(&store, "expired", -10)
	_ = exp_id
	server.session_store_prune(&store)
	ev, eok := server.session_store_get_value(&store, exp_id)
	expect_true(t, !eok)
	testing.expect_value(t, ev, "")
	delete(ev)
	nv2, nok2 := server.session_store_get_value(&store, new_id)
	expect_true(t, nok2)
	testing.expect_value(t, nv2, "new-session")
	delete(nv2)
}

@(test)
test_server_session_store_persist_and_periodic_prune :: proc(t: ^testing.T) {
	path := "/tmp/huginn_session_store_test.tsv"
	_ = os.remove(path)
	defer os.remove(path)

	store1: server.Session_Store
	server.session_store_init_file(&store1, path, context.allocator)
	id := server.session_store_create(&store1, "persisted-user", 3600)
	id_copy := strings.clone(id)
	defer delete(id_copy)
	expect_true(t, len(id_copy) == 64)
	server.session_store_destroy(&store1)

	// Reopen from file: session survives a store restart.
	store2: server.Session_Store
	server.session_store_init_file(&store2, path, context.allocator)
	val, ok := server.session_store_get_value(&store2, id_copy)
	expect_true(t, ok)
	testing.expect_value(t, val, "persisted-user")
	delete(val)
	// Revoking persists as well.
	expect_true(t, server.session_store_revoke(&store2, id_copy))
	server.session_store_destroy(&store2)

	store3: server.Session_Store
	server.session_store_init_file(&store3, path, context.allocator)
	rv, rok := server.session_store_get_value(&store3, id_copy)
	expect_true(t, !rok)
	testing.expect_value(t, rv, "")
	delete(rv)
	server.session_store_destroy(&store3)

	// Periodic prune runs on access once the interval has elapsed.
	store: server.Session_Store
	server.session_store_init(&store, context.allocator)
	defer server.session_store_destroy(&store)
	store.prune_interval = 1
	expired_id := server.session_store_create(&store, "expired", -10)
	_ = expired_id
	store.last_prune = 0
	missing, mok := server.session_store_get_value(&store, "does-not-exist")
	expect_true(t, !mok)
	testing.expect_value(t, missing, "")
	delete(missing)
	testing.expect_value(t, len(store.entries), 0)
}

@(test)
test_server_form_fail_and_locals :: proc(t: ^testing.T) {
	req := server.Request{}
	res := server.Response{status = 200}
	server.form_fail(&req, &res, 422, "email is required")
	testing.expect_value(t, res.status, 422)
	testing.expect_value(t, server.get_local(&req, "form_error"), "email is required")

	lreq := hg.Load_Request{locals = req.locals}
	testing.expect_value(t, hg.load_form_error(&lreq), "email is required")
	v, ok := hg.load_local_ok(&lreq, "email")
	expect_true(t, !ok)
	testing.expect_value(t, v, "")
	server.set_local(&req, "email", "")
	v2, ok2 := hg.load_local_ok(&lreq, "email")
	expect_true(t, ok2)
	testing.expect_value(t, v2, "")
	delete(req.locals)
}

@(test)
test_server_apply_form_result :: proc(t: ^testing.T) {
	req := server.Request{}
	res := server.Response{status = 200}
	result := server.Form_Result{
		status  = 422,
		message = "please fix the form",
		errors  = []server.Form_Field_Error{{field = "email", message = "missing email"}},
		values  = []server.Form_Value{{name = "email", value = ""}},
	}
	handled := server.apply_form_result(&req, &res, result)
	expect_true(t, !handled)
	testing.expect_value(t, res.status, 422)
	testing.expect_value(t, server.get_local(&req, "form_error"), "please fix the form")
	testing.expect_value(t, server.get_local(&req, "form_error:email"), "missing email")
	testing.expect_value(t, server.get_local(&req, "form_value:email"), "")

	lreq := hg.Load_Request{locals = req.locals}
	testing.expect_value(t, hg.load_form_error(&lreq), "please fix the form")
	testing.expect_value(t, hg.load_field_error(&lreq, "email"), "missing email")
	ev, eok := hg.load_form_value(&lreq, "email")
	expect_true(t, eok)
	testing.expect_value(t, ev, "")
	mv, mok := hg.load_form_value(&lreq, "missing")
	expect_true(t, !mok)
	testing.expect_value(t, mv, "")

	// Redirect result takes precedence and returns handled=true.
	res2 := server.Response{status = 200}
	redir := server.apply_form_result(&req, &res2, server.Form_Result{redirect = "/next"})
	expect_true(t, redir)
	testing.expect_value(t, res2.status, 303)
	loc, lok := server.header_get(res2.headers, "Location")
	expect_true(t, lok)
	testing.expect_value(t, loc, "/next")
	delete(res2.headers)

	// Clean heap-prefixed keys allocated during this unit test.
	for k in req.locals {
		if strings.has_prefix(k, "form_error:") || strings.has_prefix(k, "form_value:") do delete(k)
	}
	delete(req.locals)
}

@(test)
test_server_asset_url_versioning :: proc(t: ^testing.T) {
	server.asset_register("/test-asset.js", "abc123")
	testing.expect_value(t, server.asset_url("/test-asset.js"), "/test-asset.js?v=abc123")
	testing.expect_value(t, server.asset_url("/test-asset.js#frag"), "/test-asset.js?v=abc123#frag")
	testing.expect_value(t, server.asset_url("/test-asset.js?other=1"), "/test-asset.js?other=1")
	testing.expect_value(t, server.asset_url("/not-registered.js"), "/not-registered.js")
	testing.expect(t, server.asset_version_matches("/test-asset.js", "v=abc123&x=1"))
	testing.expect(t, !server.asset_version_matches("/test-asset.js", "v=wrong"))
	testing.expect(t, !server.asset_version_matches("/test-asset.js", ""))
	testing.expect(t, !server.asset_version_matches("/not-registered.js", "v=abc123"))
}


@(test)
test_response_header_sanitizes_newlines :: proc(t: ^testing.T) {
	res: server.Response
	server.set_header(&res, "Location", "/ok\r\nSet-Cookie: evil=1")
	server.add_header(&res, "X-Test\r\nInjected", "line1\nline2")
	testing.expect_value(t, len(res.headers), 2)
	testing.expect_value(t, res.headers[0].name, "Location")
	testing.expect(t, !strings.contains(res.headers[0].value, "\r") && !strings.contains(res.headers[0].value, "\n"))
	testing.expect(t, !strings.contains(res.headers[1].name, "\r") && !strings.contains(res.headers[1].name, "\n"))
	testing.expect(t, !strings.contains(res.headers[1].value, "\r") && !strings.contains(res.headers[1].value, "\n"))
}
