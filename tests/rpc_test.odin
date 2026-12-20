package tests

import "core:mem"
import "core:strings"
import "core:testing"
import hg "../core"
import server "../server"

rpc_out: [8]u8

rpc_double_action :: proc(user: rawptr, req: ^server.Request, res: ^server.Response, body: []u8, allocator: mem.Allocator) -> ([]u8, bool) {
	_ = user
	_ = req
	_ = res
	_ = allocator
	v, ok := hg.decode_i64_le(body)
	if !ok do return nil, false
	raw := hg.encode_i64_le(v * 2)
	copy(rpc_out[:], raw[:])
	return rpc_out[:], true
}

RPC_Test_State :: struct {
	table: ^server.Action_Table,
}

rpc_test_handler :: proc(user: rawptr, req: ^server.Request, res: ^server.Response) {
	st := cast(^RPC_Test_State)user
	if server.action_table_dispatch(st.table, req, res) do return
	res.status = 404
	res.body = transmute([]u8)string("not found")
}

@(test)
test_server_action_dispatch_binary_roundtrip :: proc(t: ^testing.T) {
	table: server.Action_Table
	server.action_table_init(&table)
	defer server.action_table_destroy(&table)
	server.action_table_add(&table, "double", nil, rpc_double_action)

	ma: server.Memory_Adapter
	server.memory_adapter_init(&ma)
	defer server.memory_adapter_destroy(&ma)
	st := RPC_Test_State{table = &table}
	ap := server.memory_adapter(&ma)
	expect_true(t, ap->start(rpc_test_handler, rawptr(&st)))

	head := "POST /__huginn/action/double HTTP/1.1\r\nContent-Length: 8\r\n\r\n"
	body8 := hg.encode_i64_le(7)
	req := make([]u8, len(head) + 8)
	defer delete(req)
	copy(req[:len(head)], transmute([]u8)string(head))
	copy(req[len(head):], body8[:])

	out := server.memory_adapter_exchange(&ma, req)
	defer delete(out)
	resp := string(out)
	expect_true(t, strings.has_prefix(resp, "HTTP/1.1 200 OK\r\n"))
	expect_true(t, strings.contains(resp, "Content-Type: application/octet-stream\r\n"))

	sep := strings.index(resp, "\r\n\r\n")
	expect_true(t, sep >= 0)
	resp_body := resp[sep + 4:]
	expect_true(t, len(resp_body) >= 8)
	v, ok := hg.decode_i64_le(transmute([]u8)resp_body)
	expect_true(t, ok)
	testing.expect_value(t, v, i64(14))

	// Unknown action -> 404.
	unk := "POST /__huginn/action/nope HTTP/1.1\r\nContent-Length: 0\r\n\r\n"
	out2 := server.memory_adapter_exchange(&ma, transmute([]u8)string(unk))
	defer delete(out2)
	expect_true(t, strings.has_prefix(string(out2), "HTTP/1.1 404 Not Found\r\n"))

	// Wrong method -> 405.
	get := "GET /__huginn/action/double HTTP/1.1\r\n\r\n"
	out3 := server.memory_adapter_exchange(&ma, transmute([]u8)string(get))
	defer delete(out3)
	expect_true(t, strings.has_prefix(string(out3), "HTTP/1.1 405 Method Not Allowed\r\n"))
	ap->stop()
}
