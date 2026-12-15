package core

import "core:mem"

Task_Handle :: distinct u64
Timer_Handle :: distinct u64

Fetch_Callback :: proc(body: []byte, err: string, user_data: rawptr)

Http_Method :: enum {
	GET,
	POST,
	PUT,
	DELETE,
	PATCH,
}

Http_Header :: struct {
	name:  string,
	value: string,
}

Fetch_Options :: struct {
	url:     string,
	method:  Http_Method,
	headers: []Http_Header,
	body:    []byte,
	timeout: u64,
}

// Capabilities are structs of procedure pointers plus an opaque `data` pointer.
// Drivers fill both; tests inject mocks. The sans-io core never calls these.
Net_Capability :: struct {
	data:   rawptr,
	fetch:  proc(
		data: rawptr,
		scope: ^Scope,
		options: Fetch_Options,
		callback: Fetch_Callback,
		user_data: rawptr,
	) -> Task_Handle,
	cancel: proc(data: rawptr, handle: Task_Handle),
}

Clock_Capability :: struct {
	data:          rawptr,
	set_timeout:   proc(
		data: rawptr,
		scope: ^Scope,
		delay_ns: i64,
		callback: proc(user_data: rawptr),
		user_data: rawptr,
	) -> Timer_Handle,
	clear_timeout: proc(data: rawptr, handle: Timer_Handle),
}

Runtime_Env :: struct {
	net:              ^Net_Capability,
	clock:            ^Clock_Capability,
	current_scope:    ^Scope,
	current_observer: ^Effect,

	// batching state
	batch_depth:     int,
	pending_effects: [dynamic]^Effect,

	allocator:   mem.Allocator,
	initialized: bool,
}

// Initialize an env. Must be called before using batch operations.
env_init :: proc(env: ^Runtime_Env, allocator := context.allocator) {
	env.allocator = allocator
	env.pending_effects = make([dynamic]^Effect, allocator)
	env.initialized = true
}

env_destroy :: proc(env: ^Runtime_Env) {
	if env == nil do return
	delete(env.pending_effects)
	env^ = {}
}

ensure_env_initialized :: proc(env: ^Runtime_Env) {
	if env.initialized do return
	env_init(env)
}

env_allocator :: proc(env: ^Runtime_Env) -> mem.Allocator {
	ensure_env_initialized(env)
	return env.allocator
}

get_env :: proc() -> ^Runtime_Env {
	assert(context.user_ptr != nil, "Huginn: Runtime_Env is not set in context.user_ptr")
	return cast(^Runtime_Env)context.user_ptr
}
