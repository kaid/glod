handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	email := server.cookie_get(req, "subscribed_email")
	if len(email) == 0 {
		server.respond_text(res, 200, "anonymous")
		return
	}
	server.respond_text(res, 200, email)
}
