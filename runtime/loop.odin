package hgrt

import "sansio"

// Driver adapts the sans-io core to one real host (native nbio, browser
// fetch/timers, an in-memory test driver, ...).
//
// Contract:
// Driver is an Odin vtable: procedures receive `drv: ^Driver` so callers use
// selector call syntax (`drv->submit(loop, op)` == `drv.submit(drv, loop, op)`).
//
//   - submit is called once for each live I/O op (Read/Write/Recv/Send/Accept)
//     after the core accepted it. Return false to fail the op immediately.
//   - on_nursery_cancel is called BEFORE the core marks the subtree cancelled,
//     so the driver can inspect still-pending ops and release/cancel its own
//     resources. It must not call back into the loop synchronously.
//   - The driver reports completions through runtime.loop_complete(...), which
//     calls sansio.complete exactly once; late/duplicate completions are no-ops.
//   - Timeouts are driven by the host calling loop_tick(now_ns); drivers do
//     not need to implement timers themselves.
Driver :: struct {
	data:              rawptr,
	submit:            proc(drv: ^Driver, loop: ^Loop, op: sansio.Op_Handle) -> bool,
	on_nursery_cancel: proc(drv: ^Driver, loop: ^Loop, nursery: sansio.Nursery_Handle),
	wakeup_fd:         proc(drv: ^Driver) -> i32,
	destroy:           proc(drv: ^Driver),
}

// Loop couples a sans-io Engine with a Driver. It is single-threaded and
// owns no locks; create one per shard/thread/test.
Loop :: struct {
	engine:      sansio.Engine,
	driver:      Driver,
	initialized: bool,
}

loop_init :: proc(loop: ^Loop, driver: Driver = {}) {
	loop.driver = driver
	sansio.engine_init(&loop.engine)
	loop.initialized = true
}

loop_destroy :: proc(loop: ^Loop) {
	if !loop.initialized do return
	drv := &loop.driver
	if drv.destroy != nil {
		drv->destroy()
	}
	loop.driver = {}
	loop.initialized = false
}

loop_nursery_spawn :: proc(loop: ^Loop, parent: sansio.Nursery_Handle, exit_user: rawptr = nil) -> (sansio.Nursery_Handle, sansio.Err) {
	return sansio.nursery_spawn(&loop.engine, parent, exit_user)
}

loop_nursery_done :: proc(loop: ^Loop, nursery: sansio.Nursery_Handle) {
	sansio.nursery_done(&loop.engine, nursery)
}

loop_submit :: proc(loop: ^Loop, sub: sansio.Submission) -> (sansio.Op_Handle, sansio.Err) {
	h, err := sansio.submit(&loop.engine, sub)
	if err != .None do return h, err

	// The core may already have completed the op if its nursery was cancelled.
	if sansio.op_pending(&loop.engine, h) {
		#partial switch sub.kind {
		case .Read, .Write, .Recv, .Send, .Accept:
			drv := &loop.driver
			if drv.submit == nil {
				sansio.complete(&loop.engine, h, i32(sansio.Err.Bad_State))
			} else if !drv->submit(loop, h) {
				sansio.complete(&loop.engine, h, i32(sansio.Err.Bad_State))
			}
		case .Timeout, .Nursery_Wait:
			// handled by engine tick / nursery exit
		}
	}
	return h, err
}

loop_complete :: proc(loop: ^Loop, op: sansio.Op_Handle, res: i32) -> bool {
	return sansio.complete(&loop.engine, op, res)
}

loop_cancel :: proc(loop: ^Loop, nursery: sansio.Nursery_Handle, reason: i32 = i32(sansio.Err.Cancelled)) {
	// Let the driver release its real resources while the engine still shows
	// the pending ops in this subtree.
	drv := &loop.driver
	if drv.on_nursery_cancel != nil {
		drv->on_nursery_cancel(loop, nursery)
	}
	sansio.nursery_cancel(&loop.engine, nursery, reason)
}

loop_tick :: proc(loop: ^Loop, now_ns: i64) -> int {
	return sansio.tick(&loop.engine, now_ns)
}

loop_next_deadline :: proc(loop: ^Loop) -> i64 {
	return sansio.next_deadline(&loop.engine)
}

loop_drain :: proc(loop: ^Loop, out: []sansio.Completion) -> int {
	return sansio.drain(&loop.engine, out)
}

loop_pending_of :: proc(loop: ^Loop, nursery: sansio.Nursery_Handle) -> (int, sansio.Err) {
	return sansio.pending_of(&loop.engine, nursery)
}

loop_wakeup_fd :: proc(loop: ^Loop) -> i32 {
	drv := &loop.driver
	if drv.wakeup_fd == nil do return -1
	return drv->wakeup_fd()
}
