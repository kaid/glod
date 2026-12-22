package tests

import "core:mem"
import "core:testing"
import hg "../core"

// ---------------------------------------------------------------- helpers -

Cleanup_Hook_Data :: struct {
	log:    ^[2]int,
	value:  int,
	cursor: ^int,
}

cleanup_hook_fn :: proc(ptr: rawptr) {
	d := cast(^Cleanup_Hook_Data)ptr
	d.log[d.cursor^] = d.value
	d.cursor^ += 1
}

@(test)
test_scope_arena_no_copy_and_cleanup_order :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	env: hg.Runtime_Env
	hg.env_init(&env, context.allocator)
	defer hg.env_destroy(&env)

	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	root := hg.create_scope(nil, backing)
	testing.expect(t, root != nil)
	env.current_scope = root

	// Cleanup hooks run LIFO.
	log: [2]int
	cursor := 0
	h1 := Cleanup_Hook_Data{log = &log, value = 1, cursor = &cursor}
	h2 := Cleanup_Hook_Data{log = &log, value = 2, cursor = &cursor}
	expect_true(t, hg.on_cleanup(root, cleanup_hook_fn, &h1))
	expect_true(t, hg.on_cleanup(root, cleanup_hook_fn, &h2))

	child := hg.create_scope(root)
	testing.expect(t, child != nil)
	testing.expect_value(t, root.children[0], child)

	env.current_scope = child
	s1 := hg.create_signal(123)
	s2 := hg.create_signal("hello")
	testing.expect_value(t, hg.get_untracked(s1), 123)
	testing.expect_value(t, hg.get_untracked(s2), "hello")

	// Creating more signals must not overwrite parent.children (the arena-copy bug).
	testing.expect_value(t, root.children[0], child)

	hg.destroy_scope(root)

	testing.expect_value(t, log[0], 2)
	testing.expect_value(t, log[1], 1)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// ---------------------------------------------------- effect dependencies -

Effect_Probe :: struct {
	a:      ^hg.Signal(int),
	b:      ^hg.Signal(int),
	want_b: bool,
	runs:   int,
	last:   int,
}

effect_probe_fn :: proc(p: ^Effect_Probe) {
	p.runs += 1
	total := hg.get(p.a)
	if p.want_b {
		total += hg.get(p.b)
	}
	p.last = total
}

@(test)
test_effect_dependency_diff_and_dispose :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)

	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	root := hg.create_scope(nil, backing)
	env.current_scope = root

	a := hg.create_signal(1)
	b := hg.create_signal(10)
	probe := Effect_Probe{a = a, b = b}
	eff := hg.create_effect(&probe, effect_probe_fn)

	testing.expect_value(t, probe.runs, 1)
	testing.expect_value(t, probe.last, 1)
	testing.expect_value(t, len(eff.deps), 1)

	hg.set(a, 2)
	testing.expect_value(t, probe.runs, 2)
	testing.expect_value(t, probe.last, 2)

	// b is not a dependency yet.
	hg.set(b, 11)
	testing.expect_value(t, probe.runs, 2)

	// Now start reading b: rerun on a, then b becomes a dependency.
	probe.want_b = true
	hg.set(a, 3)
	testing.expect_value(t, probe.runs, 3)
	testing.expect_value(t, probe.last, 14)
	testing.expect_value(t, len(eff.deps), 2)

	hg.set(b, 20)
	testing.expect_value(t, probe.runs, 4)
	testing.expect_value(t, probe.last, 23)

	// Stop reading b: the old subscription must be dropped.
	probe.want_b = false
	hg.set(a, 4)
	testing.expect_value(t, probe.runs, 5)
	testing.expect_value(t, len(eff.deps), 1)

	hg.set(b, 30)
	testing.expect_value(t, probe.runs, 5)

	hg.destroy_scope(root)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

// --------------------------------------------------- child scope closing -

Child_Effect_State :: struct {
	sig:  ^hg.Signal(int),
	runs: int,
}

child_effect_fn :: proc(p: ^Child_Effect_State) {
	p.runs += 1
	_ = hg.get(p.sig)
}

@(test)
test_child_scope_close_disposes_outer_subscription :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)

	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	root := hg.create_scope(nil, backing)
	env.current_scope = root
	root_sig := hg.create_signal(5)

	child := hg.create_scope(root)
	env.current_scope = child

	state := Child_Effect_State{sig = root_sig}
	_ = hg.create_effect(&state, child_effect_fn)
	testing.expect_value(t, state.runs, 1)

	hg.close(child)
	env.current_scope = root

	// The effect from the closed child must no longer be subscribed to the outer signal.
	hg.set(root_sig, 6)
	testing.expect_value(t, state.runs, 1)

	hg.destroy_scope(root)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

// --------------------------------------------------------- signal detach -

Root_Reads_Child_State :: struct {
	sig:  ^hg.Signal(int),
	runs: int,
}

root_reads_child_fn :: proc(p: ^Root_Reads_Child_State) {
	p.runs += 1
	_ = hg.get(p.sig)
}

@(test)
test_child_signal_close_detaches_from_outer_effect :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)

	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	root := hg.create_scope(nil, backing)
	env.current_scope = root

	child := hg.create_scope(root)
	env.current_scope = child
	child_sig := hg.create_signal(7)

	env.current_scope = root
	state := Root_Reads_Child_State{sig = child_sig}
	eff := hg.create_effect(&state, root_reads_child_fn)
	testing.expect_value(t, state.runs, 1)
	testing.expect_value(t, len(eff.deps), 1)

	// Closing the child must remove its signal from the outer effect's deps.
	hg.close(child)
	testing.expect_value(t, len(eff.deps), 0)

	hg.destroy_scope(root)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

// --------------------------------------------------------------- batching -

Batch_Probe :: struct {
	a:    ^hg.Signal(int),
	b:    ^hg.Signal(int),
	runs: int,
	sum:  int,
}

batch_probe_fn :: proc(p: ^Batch_Probe) {
	p.runs += 1
	p.sum = hg.get(p.a) + hg.get(p.b)
}

@(test)
test_batch_coalesces_notifications :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)

	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	root := hg.create_scope(nil, backing)
	env.current_scope = root

	a := hg.create_signal(1)
	b := hg.create_signal(2)
	probe := Batch_Probe{a = a, b = b}
	_ = hg.create_effect(&probe, batch_probe_fn)
	testing.expect_value(t, probe.runs, 1)
	testing.expect_value(t, probe.sum, 3)

	hg.batch_begin()
	hg.set(a, 10)
	hg.set(b, 20)
	// No effect has run yet.
	testing.expect_value(t, probe.runs, 1)
	hg.batch_end()

	testing.expect_value(t, probe.runs, 2)
	testing.expect_value(t, probe.sum, 30)

	hg.destroy_scope(root)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

// ------------------------------------------------------------------- memo -

Memo_Probe :: struct {
	src:  ^hg.Signal(int),
	runs: int,
}

memo_probe_fn :: proc(p: ^Memo_Probe) -> int {
	p.runs += 1
	return hg.get(p.src) * 2
}

Memo_Observer :: struct {
	memo: ^hg.Signal(int),
	runs: int,
	seen: int,
}

memo_observer_fn :: proc(p: ^Memo_Observer) {
	p.runs += 1
	p.seen = hg.get(p.memo)
}

@(test)
test_memo_caches_and_propagates :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)

	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	root := hg.create_scope(nil, backing)
	env.current_scope = root

	src := hg.create_signal(3)
	mp := Memo_Probe{src = src}
	doubled := hg.create_memo(&mp, memo_probe_fn)

	testing.expect_value(t, hg.get_untracked(doubled), 6)
	testing.expect_value(t, mp.runs, 1)

	obs := Memo_Observer{memo = doubled}
	_ = hg.create_effect(&obs, memo_observer_fn)
	testing.expect_value(t, obs.runs, 1)
	testing.expect_value(t, obs.seen, 6)

	hg.set(src, 5)
	testing.expect_value(t, mp.runs, 2)
	testing.expect_value(t, hg.get_untracked(doubled), 10)
	testing.expect_value(t, obs.runs, 2)
	testing.expect_value(t, obs.seen, 10)

	// Setting the same source value is a no-op.
	hg.set(src, 5)
	testing.expect_value(t, mp.runs, 2)
	testing.expect_value(t, obs.runs, 2)

	hg.destroy_scope(root)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

// ---------------------------------------------------------------- resource -

Mock_Request :: struct {
	cb:        hg.Fetch_Callback,
	user_data: rawptr,
	options:   hg.Fetch_Options,
	id:        hg.Task_Handle,
	cancelled: bool,
}

Mock_Net :: struct {
	requests:     [dynamic]Mock_Request,
	next_id:      u64,
	cancel_count: int,
}

mock_fetch :: proc(
	cap: ^hg.Net_Capability,
	scope: ^hg.Scope,
	options: hg.Fetch_Options,
	cb: hg.Fetch_Callback,
	user_data: rawptr,
) -> hg.Task_Handle {
	_ = scope
	m := cast(^Mock_Net)cap.data
	m.next_id += 1
	id := hg.Task_Handle(m.next_id)
	append(&m.requests, Mock_Request{cb = cb, user_data = user_data, options = options, id = id})
	return id
}

mock_cancel :: proc(cap: ^hg.Net_Capability, handle: hg.Task_Handle) {
	m := cast(^Mock_Net)cap.data
	m.cancel_count += 1
	for i := 0; i < len(m.requests); i += 1 {
		if m.requests[i].id == handle {
			m.requests[i].cancelled = true
		}
	}
}

mock_complete :: proc(m: ^Mock_Net, idx: int, body: []byte, err: string) {
	r := m.requests[idx]
	if r.cb != nil {
		r.cb(body, err, r.user_data)
	}
}

Item :: struct {
	id:   int,
	name: string,
}

parse_item :: proc(body: []byte) -> (Item, string) {
	colon := -1
	for i := 0; i < len(body); i += 1 {
		if body[i] == ':' {
			colon = i
			break
		}
	}
	if colon < 0 do return {}, "parse: missing ':'"
	id := 0
	for i := 0; i < colon; i += 1 {
		c := body[i]
		if c < '0' || c > '9' do return {}, "parse: bad id"
		id = id * 10 + int(c - '0')
	}
	return Item{id = id, name = string(body[colon + 1:])}, ""
}

build_item_request :: proc(id: int) -> hg.Fetch_Options {
	_ = id
	return hg.Fetch_Options{url = "mock://item", method = hg.Http_Method.GET}
}

@(test)
test_resource_fetch_stale_completion_and_scope_cancel :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)

	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	mock := Mock_Net{}
	defer delete(mock.requests)

	net: hg.Net_Capability
	net.data = &mock
	net.fetch = mock_fetch
	net.cancel = mock_cancel
	env.net = &net

	root := hg.create_scope(nil, backing)
	env.current_scope = root

	source := hg.create_signal(1)
	res := hg.create_resource(source, build_item_request, parse_item)

	testing.expect_value(t, len(mock.requests), 1)
	testing.expect_value(t, hg.get_untracked(res.loading), true)
	testing.expect_value(t, res.version, u32(1))

	// Source changes before request 0 completes: request 0 is cancelled.
	hg.set(source, 2)
	testing.expect_value(t, len(mock.requests), 2)
	testing.expect_value(t, mock.cancel_count, 1)
	testing.expect_value(t, mock.requests[0].cancelled, true)
	testing.expect_value(t, res.version, u32(2))
	testing.expect_value(t, hg.get_untracked(res.loading), true)

	// A late completion of the cancelled request must be ignored and must not crash.
	mock_complete(&mock, 0, transmute([]byte)string("1:stale"), "")
	testing.expect_value(t, hg.get_untracked(res.loading), true)
	testing.expect_value(t, hg.get_untracked(res.error), "")

	// The current request completes and updates the resource.
	mock_complete(&mock, 1, transmute([]byte)string("2:bob"), "")
	testing.expect_value(t, hg.get_untracked(res.loading), false)
	testing.expect_value(t, hg.get_untracked(res.error), "")
	testing.expect_value(t, hg.get_untracked(res.data).id, 2)
	testing.expect_value(t, hg.get_untracked(res.data).name, "bob")

	// Start another request, then close the scope before it completes.
	hg.set(source, 3)
	testing.expect_value(t, len(mock.requests), 3)
	testing.expect_value(t, mock.cancel_count, 1)
	testing.expect_value(t, hg.get_untracked(res.loading), true)

	hg.close(root)
	env.current_scope = nil
	testing.expect_value(t, mock.cancel_count, 2)
	testing.expect_value(t, mock.requests[2].cancelled, true)

	// A callback arriving after the scope (and its arena) is gone must be safe.
	mock_complete(&mock, 2, transmute([]byte)string("3:carol"), "")

	hg.destroy_scope(root)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(test)
test_resource_pending_and_refresh_stale_value :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)

	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	mock := Mock_Net{}
	defer delete(mock.requests)
	net: hg.Net_Capability
	net.data = &mock
	net.fetch = mock_fetch
	net.cancel = mock_cancel
	env.net = &net

	root := hg.create_scope(nil, backing)
	env.current_scope = root
	source := hg.create_signal(1)
	res := hg.create_resource(source, build_item_request, parse_item)

	testing.expect_value(t, hg.get_untracked(res.pending), true)
	testing.expect_value(t, hg.get_untracked(res.has_data), false)
	testing.expect_value(t, hg.is_pending(res), true)
	mock_complete(&mock, 0, transmute([]byte)string("1:ada"), "")
	testing.expect_value(t, hg.is_pending(res), false)
	testing.expect_value(t, hg.get_untracked(res.has_data), true)
	testing.expect_value(t, hg.get_untracked(res.data).name, "ada")

	hg.refresh(res)
	testing.expect_value(t, len(mock.requests), 2)
	testing.expect_value(t, hg.get_untracked(res.pending), true)
	testing.expect_value(t, hg.get_untracked(res.loading), true)
	testing.expect_value(t, hg.get_untracked(res.has_data), true)
	// Stale-while-revalidate keeps the previous value readable while pending.
	testing.expect_value(t, hg.get_untracked(res.data).name, "ada")

	mock_complete(&mock, 1, transmute([]byte)string("1:grace"), "")
	testing.expect_value(t, hg.is_pending(res), false)
	testing.expect_value(t, hg.get_untracked(res.data).name, "grace")
	testing.expect_value(t, hg.get_untracked(res.has_data), true)

	hg.destroy_scope(root)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(test)
test_optimistic_overlay_commit_rollback :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)
	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	root := hg.create_scope(nil, backing)
	env.current_scope = root
	base := hg.create_signal(10)
	opt := hg.create_optimistic(base)
	testing.expect_value(t, hg.optimistic_value(opt), 10)
	testing.expect_value(t, hg.optimistic_pending(opt), false)

	hg.set(base, 12)
	testing.expect_value(t, hg.optimistic_value(opt), 12)

	hg.optimistic_set(opt, 99)
	testing.expect_value(t, hg.optimistic_value(opt), 99)
	testing.expect_value(t, hg.optimistic_pending(opt), true)
	testing.expect_value(t, hg.get_untracked(base), 12)

	// Base updates while pending do not clobber the optimistic overlay.
	hg.set(base, 13)
	testing.expect_value(t, hg.optimistic_value(opt), 99)

	hg.optimistic_rollback(opt)
	testing.expect_value(t, hg.optimistic_value(opt), 13)
	testing.expect_value(t, hg.optimistic_pending(opt), false)

	hg.optimistic_set(opt, 77)
	hg.optimistic_commit(opt, 15)
	testing.expect_value(t, hg.get_untracked(base), 15)
	testing.expect_value(t, hg.optimistic_value(opt), 15)
	testing.expect_value(t, hg.optimistic_pending(opt), false)

	hg.destroy_scope(root)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

// ---------------------------------------------------------------- passing -

expect_true :: proc(t: ^testing.T, ok: bool, loc := #caller_location) {
	if !ok {
		testing.expect(t, false, loc = loc)
	}
}

@(test)
test_resource_without_net_stays_loading_for_ssr :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	env: hg.Runtime_Env
	hg.env_init(&env)
	defer hg.env_destroy(&env)

	prev_user_ptr := context.user_ptr
	context.user_ptr = &env
	defer context.user_ptr = prev_user_ptr

	root := hg.create_scope(nil, backing)
	env.current_scope = root
	source := hg.create_signal(1)
	res := hg.create_resource(source, build_item_request, parse_item)

	// No net capability (native SSR shell): keep loading=true so hydration can
	// fetch and SSR renders the loading branch.
	testing.expect_value(t, hg.get_untracked(res.loading), true)
	testing.expect_value(t, hg.get_untracked(res.error), "")
	testing.expect_value(t, res.version, u32(1))

	hg.destroy_scope(root)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}
