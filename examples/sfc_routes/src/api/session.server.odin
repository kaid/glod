handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	email, ok := server.cookie_get_signed(req, "subscribed_email", "dev-secret")
	if !ok || len(email) == 0 {
		server.respond_text(res, 200, "anonymous")
		return
	}
	server.respond_text(res, 200, email)
}
