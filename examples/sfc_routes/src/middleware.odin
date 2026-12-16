package app

import "core:strings"
import server "huginn:server"


// Runs before routing. Return true to stop further routing.
before_request :: proc(req: ^server.Request, res: ^server.Response) -> bool {
	if !server.guard_same_origin(req, res) {
		return true
	}
	if strings.has_prefix(req.path, "/admin") {
		server.respond_redirect(res, "/")
		return true
	}
	// Custom slug/alias rewriting: map external URL to an internal route and
	// pass the original slug through request locals.
	if req.path == "/hello-world" {
		server.set_local(req, "slug", "hello-world")
		server.rewrite_path(req, "/post/42")
		return false
	}
	if req.path == "/api/alias" {
		server.set_local(req, "slug", "aliased-slug")
		server.rewrite_path(req, "/api/local")
		return false
	}
	return false
}

// Runs after routing (also after a short-circuited before_request).
after_response :: proc(req: ^server.Request, res: ^server.Response) {
	_ = req
	server.add_header(res, "X-Huginn-Middleware", "on")
}
