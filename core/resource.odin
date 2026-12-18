package core
import "core:mem"


Resource :: struct($T: typeid) {
	data:     ^Signal(T),
	loading:  ^Signal(bool),
	pending:  ^Signal(bool),
	has_data: ^Signal(bool),
	tick:     ^Signal(u32),
	error:    ^Signal(string),
	version:  u32,
}

create_resource :: proc(
	source: ^Signal($S),
	$req_builder: proc(src: S) -> Fetch_Options,
	$parser: proc(body: []byte) -> ($T, string),
) -> ^Resource(T) {
	env := get_env()
	scope := env.current_scope
	assert(scope != nil && !scope.is_cancelled, "Huginn: create_resource requires an open current scope")
	ensure_env_initialized(env)

	alloc := allocator(scope)

	res := new(Resource(T), alloc)
	res.data = create_signal(T{})
	res.loading = create_signal(true)
	res.pending = create_signal(false)
	res.has_data = create_signal(false)
	res.tick = create_signal(u32(0))
	res.error = create_signal("")
	res.version = 0

	// In-flight request record lives outside the scope arena: a late callback after
	// the scope closed must be able to inspect `cancelled` and free itself safely.
	Request :: struct {
		state:     rawptr, // ^State, nulled on cancel
		res:       ^Resource(T),
		env:       ^Runtime_Env,
		version:   u32,
		handle:    Task_Handle,
		cancelled: bool,
		in_fetch:  bool,
		done:      bool,
		allocator: mem.Allocator,
	}

	State :: struct {
		res:         ^Resource(T),
		src:         ^Signal(S),
		env:         ^Runtime_Env,
		scope:       ^Scope,
		req_builder: proc(src: S) -> Fetch_Options,
		parser:      proc(body: []byte) -> (T, string),
		current_req: ^Request,
	}

	on_fetch_done :: proc(body: []byte, err: string, user_data: rawptr) {
		req := cast(^Request)user_data
		if req == nil do return
		req_env := req.env
		if req_env != nil && req_env.pending_fetches > 0 do req_env.pending_fetches -= 1
		prev_user_ptr := context.user_ptr
		context.user_ptr = rawptr(req_env)
		defer {
			context.user_ptr = prev_user_ptr
			if req.in_fetch {
				req.done = true
			} else {
				free(req, req.allocator)
			}
		}

		if req.cancelled do return

		res := req.res
		if res == nil || req.version != res.version do return

		st := cast(^State)req.state
		if st != nil && st.current_req == req {
			st.current_req = nil
		}

		batch_begin()
		if err != "" {
			set(res.error, err)
			set(res.loading, false)
			set(res.pending, false)
		} else {
			val, perr := st.parser(body)
			if perr != "" {
				set(res.error, perr)
				set(res.loading, false)
				set(res.pending, false)
			} else {
				set(res.error, "")
				set(res.data, val)
				set(res.loading, false)
				set(res.pending, false)
				set(res.has_data, true)
			}
		}
		batch_end()
	}

	cancel_current :: proc(st: ^State) {
		req := st.current_req
		if req == nil do return
		st.current_req = nil

		req.cancelled = true
		req.state = nil
		req.res = nil

		h := req.handle
		net := st.env.net
		if net != nil && net.cancel != nil && h != 0 {
			// Contract: after cancel the driver may still invoke the callback; the
			// callback sees `cancelled` and frees the request without touching state.
			// Do not touch `req` after this call.
			net->cancel(h)
		}
	}

	trigger :: proc(st: ^State, src_val: S) {
		env := st.env
		res := st.res

		cancel_current(st)
		res.version += 1
		ver := res.version

		batch_begin()
		set(res.loading, true)
		set(res.pending, true)
		set(res.error, "")
		batch_end()

		if env.net == nil || env.net.fetch == nil {
			// No network capability in this environment (e.g. native SSR shell).
			// Keep the resource in its loading state; browser hydration will
			// install a net capability and start the fetch there.
			return
		}

		opts := st.req_builder(src_val)
		req := new(Request, env_allocator(env))
		req^ = {
			state     = rawptr(st),
			res       = res,
			env       = env,
			version   = ver,
			handle    = 0,
			cancelled = false,
			in_fetch  = true,
			done      = false,
			allocator = env_allocator(env),
		}
		st.current_req = req

		// A driver may complete synchronously (e.g. native blocking SSR fetch).
		env.pending_fetches += 1
		h := env.net->fetch(st.scope, opts, on_fetch_done, req)
		if req.done {
			free(req, req.allocator)
			return
		}
		req.in_fetch = false
		req.handle = h
	}

	on_scope_close :: proc(ptr: rawptr) {
		st := cast(^State)ptr
		if st == nil do return
		cancel_current(st)
	}

	st := new(State, alloc)
	st^ = {
		res         = res,
		src         = source,
		env         = env,
		scope       = scope,
		req_builder = req_builder,
		parser      = parser,
		current_req = nil,
	}

	on_cleanup(scope, on_scope_close, st)

	// The source effect re-triggers on every source change (and runs once now).
	create_effect(st, proc(s: ^State) {
		src_val := get(s.src)
		_ = get(s.res.tick)
		trigger(s, src_val)
	})

	return res
}

// Stale-while-revalidate indicator: true while a resource request is pending.
is_pending :: proc(res: ^Resource($T)) -> bool {
	if res == nil || res.pending == nil do return false
	return get(res.pending)
}

// Manually revalidate the resource using the current source value.
refresh :: proc(res: ^Resource($T)) {
	if res == nil || res.tick == nil do return
	set(res.tick, get_untracked(res.tick) + 1)
}
