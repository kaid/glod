package core

import "core:mem"

Cleanup_Hook :: struct {
	fn:   proc(_: rawptr),
	data: rawptr,
}

// A Scope is a structured lifetime domain:
//   - every object created while it is the current scope is allocated from its arena
//   - closing it closes children first, then runs cleanup hooks LIFO, then destroys the arena
//
// A child's Scope header is allocated in the parent's arena, so a closed child stays
// marked as closed (and safe to close again) until the parent itself is closed.
// A root Scope header is allocated from the backing allocator; after `close`, its
// header stays valid until `destroy_scope` frees it.
Scope :: struct {
	parent:            ^Scope,
	children:          [dynamic]^Scope,
	cleanups:          [dynamic]Cleanup_Hook,
	is_cancelled:      bool,
	arena:             mem.Dynamic_Arena,
	backing_allocator: mem.Allocator,
	owns_header:       bool,
}

// Create a scope. If `parent` is non-nil the new scope is attached to the parent
// and uses the parent's backing allocator; if the parent is already closed, nil
// is returned.
create_scope :: proc(parent: ^Scope = nil, backing_allocator := context.allocator) -> ^Scope {
	if parent != nil && parent.is_cancelled do return nil

	backing := backing_allocator
	if parent != nil do backing = parent.backing_allocator

	s: ^Scope
	if parent != nil {
		// Header lives in the parent's arena: freed when the parent is closed,
		// but valid (marked closed) in between.
		s = new(Scope, allocator(parent))
	} else {
		s = new(Scope, backing)
	}

	s.parent = parent
	s.backing_allocator = backing
	s.owns_header = parent == nil

	// Initialize the dynamic arena IN PLACE. Never copy a Dynamic_Arena by value:
	// its internal cursor/block lists are mutated by every allocation.
	mem.dynamic_arena_init(&s.arena, backing, backing)
	arena_alloc := allocator(s)

	s.children = make([dynamic]^Scope, arena_alloc)
	s.cleanups = make([dynamic]Cleanup_Hook, arena_alloc)

	if parent != nil {
		append(&parent.children, s)
	}

	return s
}

// Allocator tied to the scope's arena. Valid until `close` returns.
allocator :: proc(s: ^Scope) -> mem.Allocator {
	assert(s != nil, "Huginn: nil scope")
	return mem.dynamic_arena_allocator(&s.arena)
}

// Register a cleanup hook. Returns false if the scope is already closed.
on_cleanup :: proc(s: ^Scope, fn: proc(_: rawptr), data: rawptr = nil) -> bool {
	if s == nil || s.is_cancelled do return false
	append(&s.cleanups, Cleanup_Hook{fn = fn, data = data})
	return true
}

// Close a scope (idempotent while the header is alive).
close :: proc(s: ^Scope) {
	if s == nil || s.is_cancelled do return
	s.is_cancelled = true

	// Close children first (headers stay valid in this scope's arena until the end).
	for i := 0; i < len(s.children); i += 1 {
		close(s.children[i])
	}

	#reverse for hook in s.cleanups {
		if hook.fn != nil {
			hook.fn(hook.data)
		}
	}

	mem.dynamic_arena_destroy(&s.arena)
}

// Close and free a root scope's header. Safe to call on a child scope (its header
// is owned by the parent arena; only close runs).
destroy_scope :: proc(s: ^Scope) {
	if s == nil do return
	close(s)
	if s.owns_header {
		free(s, s.backing_allocator)
	}
}

// Bind a scope as the current scope. Returns the previous scope so the caller can
// restore it after leaving the lexical region.
bind_scope :: proc(env: ^Runtime_Env, s: ^Scope) -> (previous: ^Scope) {
	previous = env.current_scope
	env.current_scope = s
	return previous
}

restore_scope :: proc(env: ^Runtime_Env, previous: ^Scope) {
	env.current_scope = previous
}
