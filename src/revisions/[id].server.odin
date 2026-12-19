package revisions_id

import hg "huginn:core"
import "core:fmt"
import "core:strings"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = req
	lreq := hg.Load_Request{params = params}
	id := hg.load_param(&lreq, "id")
	id = strings.trim_space(id)
	if len(id) == 0 {
		server.respond_text(res, 404, "not found")
		return
	}
	server.respond_redirect(res, fmt.tprintf("/workspace/story/%s/revisions", id), 302)
}
