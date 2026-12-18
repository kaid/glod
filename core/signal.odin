package core

import "base:intrinsics"

Effect_Fn :: #type proc(_: rawptr)

// Shared type-erased part of every Signal(T).
Signal_Node :: struct {
	subscribers: [dynamic]^Effect,
}

Effect :: struct {
	fn:       Effect_Fn,
	data:     rawptr,
	env:      ^Runtime_Env,
	deps:     [dynamic]^Signal_Node,
	disposed: bool,
	running:  bool,
	rerun:    bool,
	queued:   bool,
}

Signal :: struct($T: typeid) {
	value: T,
	node:  Signal_Node,
}

create_signal :: proc(initial: $T) -> ^Signal(T) {
	env := get_env()
	scope := env.current_scope
	assert(scope != nil && !scope.is_cancelled, "Huginn: create_signal requires an open current scope")

	alloc := allocator(scope)
	sig := new(Signal(T), alloc)
	sig.value = initial
	sig.node.subscribers = make([dynamic]^Effect, alloc)

	// When the owning scope dies, detach this node from any surviving effects
	// (e.g. effects owned by an outer scope).
	on_cleanup(scope, detach_signal_node, &sig.node)

	return sig
}

get :: proc(sig: ^Signal($T)) -> T {
	env := get_env()
	if obs := env.current_observer; obs != nil {
		node_add_subscriber(&sig.node, obs)
	}
	return sig.value
}

get_untracked :: proc(sig: ^Signal($T)) -> T {
	return sig.value
}

set :: proc(sig: ^Signal($T), new_val: T) {
	when intrinsics.type_is_comparable(T) {
		if sig.value == new_val do return
	}

	sig.value = new_val
	env := get_env()
	notify_signal_node(env, &sig.node)
}

// ---------------------------------------------------------------- graph -

node_add_subscriber :: proc(node: ^Signal_Node, eff: ^Effect) {
	for sub in node.subscribers {
		if sub == eff do return
	}
	append(&node.subscribers, eff)
	append(&eff.deps, node)
}

node_remove_subscriber :: proc(node: ^Signal_Node, eff: ^Effect) {
	for i := 0; i < len(node.subscribers); i += 1 {
		if node.subscribers[i] == eff {
			last := len(node.subscribers) - 1
			node.subscribers[i] = node.subscribers[last]
			pop(&node.subscribers)
			return
		}
	}
}

remove_node_from_effect :: proc(eff: ^Effect, node: ^Signal_Node) {
	for i := 0; i < len(eff.deps); i += 1 {
		if eff.deps[i] == node {
			last := len(eff.deps) - 1
			eff.deps[i] = eff.deps[last]
			pop(&eff.deps)
			return
		}
	}
}

unsubscribe_all :: proc(eff: ^Effect) {
	for node in eff.deps {
		node_remove_subscriber(node, eff)
	}
	clear(&eff.deps)
}

detach_signal_node :: proc(ptr: rawptr) {
	node := cast(^Signal_Node)ptr
	if node == nil do return
	for i := 0; i < len(node.subscribers); i += 1 {
		eff := node.subscribers[i]
		if eff != nil {
			remove_node_from_effect(eff, node)
		}
	}
	clear(&node.subscribers)
}

notify_signal_node :: proc(env: ^Runtime_Env, node: ^Signal_Node) {
	n := len(node.subscribers)
	if n == 0 do return

	// Snapshot: running an effect may subscribe/unsubscribe (mutating node.subscribers).
	snapshot := make([]^Effect, n)
	defer delete(snapshot)
	copy(snapshot, node.subscribers[:])

	for eff in snapshot {
		if eff != nil && !eff.disposed {
			schedule_effect(env, eff)
		}
	}
}

// --------------------------------------------------------------- effects -

create_effect :: proc(ctx: $C, $fn: proc(_: C)) -> ^Effect {
	env := get_env()
	scope := env.current_scope
	assert(scope != nil && !scope.is_cancelled, "Huginn: create_effect requires an open current scope")

	alloc := allocator(scope)

	Wrapper :: struct {
		user_ctx: C,
	}
	w := new(Wrapper, alloc)
	w.user_ctx = ctx

	eff := new(Effect, alloc)
	eff.data = rawptr(w)
	eff.env = env
	eff.fn = proc(ptr: rawptr) {
		wrap := cast(^Wrapper)ptr
		fn(wrap.user_ctx)
	}
	eff.deps = make([dynamic]^Signal_Node, alloc)

	on_cleanup(scope, dispose_effect_hook, eff)
	run_effect(eff)
	return eff
}

dispose_effect_hook :: proc(ptr: rawptr) {
	dispose_effect(cast(^Effect)ptr)
}

dispose_effect :: proc(eff: ^Effect) {
	if eff == nil || eff.disposed do return
	eff.disposed = true
	unsubscribe_all(eff)
	if eff.env != nil {
		remove_pending_effect(eff.env, eff)
	}
}

run_effect :: proc(eff: ^Effect) {
	if eff == nil || eff.disposed do return

	if eff.running {
		eff.rerun = true
		return
	}

	env := eff.env
	prev := env.current_observer
	defer env.current_observer = prev

	for {
		if eff.disposed do break

		eff.rerun = false
		// Drop old dependencies, then collect the current run's dependencies.
		unsubscribe_all(eff)

		env.current_observer = eff
		eff.running = true
		eff.fn(eff.data)
		eff.running = false

		if !eff.rerun || eff.disposed do break
	}
}

schedule_effect :: proc(env: ^Runtime_Env, eff: ^Effect) {
	if eff == nil || eff.disposed do return

	if env.batch_depth > 0 {
		if !eff.queued {
			eff.queued = true
			append(&env.pending_effects, eff)
		}
		return
	}

	run_effect(eff)
}

remove_pending_effect :: proc(env: ^Runtime_Env, eff: ^Effect) {
	if !eff.queued do return
	eff.queued = false
	for i := 0; i < len(env.pending_effects); i += 1 {
		if env.pending_effects[i] == eff {
			last := len(env.pending_effects) - 1
			env.pending_effects[i] = env.pending_effects[last]
			pop(&env.pending_effects)
			return
		}
	}
}

batch_begin :: proc() {
	env := get_env()
	ensure_env_initialized(env)
	env.batch_depth += 1
}

batch_end :: proc() {
	env := get_env()
	assert(env.batch_depth > 0, "Huginn: batch_end without batch_begin")
	env.batch_depth -= 1
	if env.batch_depth > 0 do return

	for len(env.pending_effects) > 0 {
		// Take ownership of the current queue; effects scheduled during this
		// drain go either directly (depth 0) or into a fresh queue.
		n := len(env.pending_effects)
		pending := make([]^Effect, n)
		copy(pending, env.pending_effects[:])
		clear(&env.pending_effects)

		for eff in pending {
			if eff == nil do continue
			eff.queued = false
			if !eff.disposed {
				run_effect(eff)
			}
		}
		delete(pending)
	}
}

// ----------------------------------------------------------------- memo -

create_memo :: proc(ctx: $C, fn: proc(_: C) -> $T) -> ^Signal(T) {
	env := get_env()
	scope := env.current_scope
	assert(scope != nil && !scope.is_cancelled, "Huginn: create_memo requires an open current scope")

	out := create_signal(T{})

	Memo_Ctx :: struct {
		out: ^Signal(T),
		ctx: C,
		fn:  proc(_: C) -> T,
	}
	mc := new(Memo_Ctx, allocator(scope))
	mc^ = {out = out, ctx = ctx, fn = fn}

	create_effect(mc, proc(m: ^Memo_Ctx) {
		v := m.fn(m.ctx)
		set(m.out, v)
	})

	return out
}

// ---------------------------------------------------------- optimistic -

// Optimistic overlay over a committed signal. Reads mirror the effective value
// without mutating the source of truth until the server confirms it.
Optimistic :: struct($T: typeid) {
	base:    ^Signal(T),
	overlay: ^Signal(T),
	active:  ^Signal(bool),
}

create_optimistic :: proc(base: ^Signal($T)) -> ^Optimistic(T) {
	env := get_env()
	scope := env.current_scope
	assert(scope != nil && !scope.is_cancelled, "Huginn: create_optimistic requires an open current scope")
	assert(base != nil, "Huginn: create_optimistic requires a base signal")
	opt := new(Optimistic(T), allocator(scope))
	opt.base = base
	opt.overlay = create_signal(T{})
	opt.active = create_signal(false)
	return opt
}

// Read the effective (optimistic or committed) value and subscribe to changes.
optimistic_value :: proc(opt: ^Optimistic($T)) -> T {
	base_value := get(opt.base)
	if get(opt.active) {
		return get(opt.overlay)
	}
	return base_value
}

// True while an optimistic override is displayed.
optimistic_pending :: proc(opt: ^Optimistic($T)) -> bool {
	return get(opt.active)
}

// Show an optimistic value immediately; base remains untouched.
optimistic_set :: proc(opt: ^Optimistic($T), value: T) {
	batch_begin()
	set(opt.overlay, value)
	set(opt.active, true)
	batch_end()
}

// Discard the optimistic override and return to the committed base value.
optimistic_rollback :: proc(opt: ^Optimistic($T)) {
	set(opt.active, false)
}

// Apply the server-confirmed value and clear the optimistic override atomically.
optimistic_commit :: proc(opt: ^Optimistic($T), value: T) {
	batch_begin()
	set(opt.base, value)
	set(opt.active, false)
	batch_end()
}
