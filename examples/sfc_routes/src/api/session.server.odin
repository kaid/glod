handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	secrets := [2]string{"dev-secret", "previous-secret"}
	email, ok := server.session_get_any(req, "subscribed_email", secrets[:])
	if !ok || len(email) == 0 {
		server.respond_text(res, 200, "anonymous")
		return
	}
	server.respond_text(res, 200, email)
}
