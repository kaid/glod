import "core:strings"

// Runs before routing. Return true to stop further routing.
before_request :: proc(req: ^server.Request, res: ^server.Response) -> bool {
	if strings.has_prefix(req.path, "/admin") {
		server.respond_redirect(res, "/")
		return true
	}
	return false
}

// Runs after routing (also after a short-circuited before_request).
after_response :: proc(req: ^server.Request, res: ^server.Response) {
	_ = req
	server.add_header(res, "X-Huginn-Middleware", "on")
}
