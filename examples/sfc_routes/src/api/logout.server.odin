handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = req
	_ = params
	server.respond_redirect(res, "/")
	server.cookie_clear(res, "subscribed_email", server.Cookie_Options{
		path      = "/",
		http_only = true,
		same_site = "Lax",
	})
}
