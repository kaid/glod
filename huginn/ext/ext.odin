// Generic compile-time extension hooks for Huginn applications.
//
// Extensions are regular Odin packages linked into the generated app binary by
// `huginc build` (see [extensions] in huginn.toml / --ext). Each extension
// package exports `register()`, which is called once during startup and may
// register middleware hooks (and application-specific extensions, e.g. Muninn
// content modules) through this package or its own registry.
package huginn_ext

import "core:slice"
import server "../server"

Before_Proc :: #type proc(req: ^server.Request, res: ^server.Response) -> bool
After_Proc :: #type proc(req: ^server.Request, res: ^server.Response)

// A hook registered by an extension. Before hooks run before the app's own
// middleware (returning true short-circuits the request); After hooks run after
// routing and after the app's after_response hook. Lower `order` runs first.
Hook_Def :: struct {
	name:   string,
	order:  int,
	before: Before_Proc,
	after:  After_Proc,
}

@(private = "file")
g_hooks: [dynamic]Hook_Def

register_hook :: proc(h: Hook_Def) {
	if len(h.name) > 0 {
		for existing in g_hooks {
			if existing.name == h.name do return
		}
	}
	append(&g_hooks, h)
	slice.sort_by(g_hooks[:], proc(a, b: Hook_Def) -> bool {
		if a.order != b.order do return a.order < b.order
		return a.name < b.name
	})
}

hook_count :: proc() -> int {
	return len(g_hooks)
}

// Runs registered before hooks in order. Returns true when a hook handled or
// short-circuited the request.
before_request :: proc(req: ^server.Request, res: ^server.Response) -> bool {
	for h in g_hooks {
		if h.before != nil && h.before(req, res) do return true
	}
	return false
}

after_response :: proc(req: ^server.Request, res: ^server.Response) {
	for i := len(g_hooks) - 1; i >= 0; i -= 1 {
		h := g_hooks[i]
		if h.after != nil do h.after(req, res)
	}
}
