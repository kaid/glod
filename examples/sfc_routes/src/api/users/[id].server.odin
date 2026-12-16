package api_users

import "core:strings"
import hg "huginn:core"
import server "huginn:server"


handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = req
	lreq := hg.Load_Request{params = params}
	id := hg.load_param(&lreq, "id")
	b := strings.builder_make()
	strings.write_string(&b, `{"id":"`)
	strings.write_string(&b, id)
	strings.write_string(&b, `"}`)
	server.respond_json(res, 200, strings.to_string(b))
}
