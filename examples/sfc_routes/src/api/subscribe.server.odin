import "core:strings"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = params
	if req.method != .POST {
		server.respond_text(res, 405, "method not allowed")
		return
	}
	fd := hg.parse_form(req.body)
	email := hg.form_get(&fd, "email")
	if len(email) == 0 {
		server.respond_text(res, 400, "missing email")
		return
	}
	msg := strings.concatenate([]string{"subscribed: ", email})
	server.respond_text(res, 200, msg)
	server.cookie_set_signed(res, "subscribed_email", email, "dev-secret", server.Cookie_Options{
		path      = "/",
		max_age   = 3600,
		http_only = true,
		same_site = "Lax",
	})
}
