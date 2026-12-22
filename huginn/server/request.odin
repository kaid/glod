// Request-scoped locals and URL rewriting for middleware.
package server

import "core:strings"

// Store a request-scoped local value (allocated in the current request arena).
set_local :: proc(req: ^Request, key, value: string) {
	if req == nil do return
	if req.locals == nil do req.locals = make(map[string]string)
	req.locals[key] = value
}

get_local :: proc(req: ^Request, key: string) -> string {
	if req == nil do return ""
	v, ok := req.locals[key]
	if !ok do return ""
	return v
}

// Mark a form action as failed: record status + message, then the action
// should return false so the route re-renders with locals still available.
form_fail :: proc(req: ^Request, res: ^Response, status: int, message: string) {
	if res != nil do res.status = status
	set_local(req, "form_error", message)
}

// Rewrite the routing path before route dispatch. An optional "?query" in
// new_path replaces req.query; otherwise the existing query is preserved.
rewrite_path :: proc(req: ^Request, new_path: string) {
	if req == nil do return
	q := -1
	for i in 0..<len(new_path) {
		if new_path[i] == '?' {
			q = i
			break
		}
	}
	if q >= 0 {
		req.path = new_path[:q]
		req.query = new_path[q + 1:]
	} else {
		req.path = new_path
	}
}

@(private = "file")
_origin_authority :: proc(origin: string) -> string {
	rest := origin
	if strings.has_prefix(rest, "http://") {
		rest = rest[7:]
	} else if strings.has_prefix(rest, "https://") {
		rest = rest[8:]
	}
	if len(rest) > 0 && rest[len(rest) - 1] == '/' do rest = rest[:len(rest) - 1]
	return rest
}

// CSRF check for unsafe methods: compares Origin authority against Host and
// optional trusted_origins. Safe methods (GET/HEAD/OPTIONS) always pass.
// Requests without Origin are allowed unless Sec-Fetch-Site is "cross-site"
// (covers non-browser clients like curl while still rejecting browser CSRF).
check_same_origin :: proc(req: ^Request, trusted_origins: []string = nil) -> bool {
	if req == nil do return true
	#partial switch req.method {
	case .GET, .HEAD, .OPTIONS:
		return true
	}
	if origin, has_origin := header_get(req.headers, "Origin"); has_origin {
		if len(origin) == 0 || eq_ignore_case(origin, "null") do return false
		for t in trusted_origins {
			if eq_ignore_case(origin, t) do return true
		}
		host, has_host := header_get(req.headers, "Host")
		if !has_host || len(host) == 0 do return false
		return eq_ignore_case(_origin_authority(origin), host)
	}
	if site, has_site := header_get(req.headers, "Sec-Fetch-Site"); has_site {
		if eq_ignore_case(site, "cross-site") do return false
	}
	return true
}

// Guard helper for middleware: sends 403 text response and returns false when
// the request fails the same-origin CSRF check.
guard_same_origin :: proc(req: ^Request, res: ^Response, trusted_origins: []string = nil) -> bool {
	if check_same_origin(req, trusted_origins) do return true
	respond_text(res, 403, "cross-site request forbidden")
	return false
}
