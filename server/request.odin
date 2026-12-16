// Request-scoped locals and URL rewriting for middleware.
package server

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
