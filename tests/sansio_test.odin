package tests

import "core:testing"
import hgrt "../runtime"
import sansio "../runtime/sansio"

@(test)
test_sansio_io_completion_and_nursery_exit :: proc(t: ^testing.T) {
	loop: hgrt.Loop
	drv: hgrt.Memory_Driver
	hgrt.memory_driver_init(&drv)
	defer hgrt.memory_driver_destroy(&drv)
	hgrt.loop_init(&loop, hgrt.memory_driver(&drv))
	defer hgrt.loop_destroy(&loop)

	exit_token: int = 7
	root, err := hgrt.loop_nursery_spawn(&loop, sansio.NO_NURSERY, rawptr(&exit_token))
	expect_true(t, err == .None)
	expect_true(t, root != sansio.NO_NURSERY)

	buf: [8]u8
	io_token: int = 42
	op, serr := hgrt.loop_submit(&loop, sansio.make_recv(root, 5, buf[:], rawptr(&io_token)))
	expect_true(t, serr == .None)
	testing.expect_value(t, len(drv.pending), 1)
	testing.expect_value(t, drv.pending[0].fd, i32(5))
	testing.expect_value(t, len(drv.pending[0].buf), 8)
	testing.expect_value(t, drv.pending[0].user, rawptr(&io_token))

	expect_true(t, hgrt.memory_driver_complete(&drv, &loop, op, 4))
	testing.expect_value(t, len(drv.pending), 0)
	// Duplicate / late completion is a no-op.
	expect_true(t, !hgrt.memory_driver_complete(&drv, &loop, op, 1))

	cq: [8]sansio.Completion
	n := hgrt.loop_drain(&loop, cq[:])
	testing.expect_value(t, n, 1)
	testing.expect_value(t, cq[0].op, op)
	testing.expect_value(t, cq[0].kind, sansio.Op_Kind.Recv)
	testing.expect_value(t, cq[0].res, i32(4))
	testing.expect_value(t, cq[0].user, rawptr(&io_token))
	testing.expect_value(t, cq[0].nursery, root)

	// The owner task holds the nursery open until nursery_done.
	p, perr := hgrt.loop_pending_of(&loop, root)
	expect_true(t, perr == .None)
	testing.expect_value(t, p, 1)

	hgrt.loop_nursery_done(&loop, root)
	n = hgrt.loop_drain(&loop, cq[:])
	testing.expect_value(t, n, 1)
	testing.expect_value(t, cq[0].kind, sansio.Op_Kind.Nursery_Exit)
	testing.expect_value(t, cq[0].nursery, root)
	testing.expect_value(t, cq[0].user, rawptr(&exit_token))
	testing.expect_value(t, cq[0].reason, i32(0))
}

@(test)
test_sansio_timeout_tick_and_next_deadline :: proc(t: ^testing.T) {
	loop: hgrt.Loop
	drv: hgrt.Memory_Driver
	hgrt.memory_driver_init(&drv)
	defer hgrt.memory_driver_destroy(&drv)
	hgrt.loop_init(&loop, hgrt.memory_driver(&drv))
	defer hgrt.loop_destroy(&loop)

	root, _ := hgrt.loop_nursery_spawn(&loop, sansio.NO_NURSERY)
	token: int = 1

	op, err := hgrt.loop_submit(&loop, sansio.make_timeout(root, 1000, rawptr(&token)))
	expect_true(t, err == .None)
	testing.expect_value(t, len(drv.pending), 0) // timers live in the engine

	testing.expect_value(t, hgrt.loop_next_deadline(&loop), i64(1000))
	testing.expect_value(t, hgrt.loop_tick(&loop, 999), 0)

	cq: [4]sansio.Completion
	testing.expect_value(t, hgrt.loop_drain(&loop, cq[:]), 0)

	testing.expect_value(t, hgrt.loop_tick(&loop, 1000), 1)
	n := hgrt.loop_drain(&loop, cq[:])
	testing.expect_value(t, n, 1)
	testing.expect_value(t, cq[0].op, op)
	testing.expect_value(t, cq[0].kind, sansio.Op_Kind.Timeout)
	testing.expect_value(t, cq[0].res, i32(0))
	testing.expect_value(t, cq[0].user, rawptr(&token))
	testing.expect_value(t, hgrt.loop_next_deadline(&loop), i64(0))

	hgrt.loop_nursery_done(&loop, root)
	testing.expect_value(t, hgrt.loop_drain(&loop, cq[:]), 1)
}

@(test)
test_sansio_cancel_cascades_subtree_and_is_late_safe :: proc(t: ^testing.T) {
	loop: hgrt.Loop
	drv: hgrt.Memory_Driver
	hgrt.memory_driver_init(&drv)
	defer hgrt.memory_driver_destroy(&drv)
	hgrt.loop_init(&loop, hgrt.memory_driver(&drv))
	defer hgrt.loop_destroy(&loop)

	root, _ := hgrt.loop_nursery_spawn(&loop, sansio.NO_NURSERY)
	exit_child: int = 2
	child, _ := hgrt.loop_nursery_spawn(&loop, root, rawptr(&exit_child))

	buf: [4]u8
	read_op, _ := hgrt.loop_submit(&loop, sansio.make_read(child, 3, buf[:]))
	timeout_op, _ := hgrt.loop_submit(&loop, sansio.make_timeout(child, 5000))
	testing.expect_value(t, len(drv.pending), 1)

	// Cancelling root releases the driver's armed work and completes every
	// pending op in the subtree with Cancelled.
	hgrt.loop_cancel(&loop, root)
	testing.expect_value(t, len(drv.pending), 0)

	cq: [16]sansio.Completion
	n := hgrt.loop_drain(&loop, cq[:])
	testing.expect_value(t, n, 2)

	saw_read := false
	saw_timeout := false
	for i in 0..<n {
		c := cq[i]
		xerr := sansio.result_err(c.res)
		expect_true(t, xerr == .Cancelled)
		if c.op == read_op {
			saw_read = true
			testing.expect_value(t, c.kind, sansio.Op_Kind.Read)
		}
		if c.op == timeout_op {
			saw_timeout = true
			testing.expect_value(t, c.kind, sansio.Op_Kind.Timeout)
		}
	}
	expect_true(t, saw_read)
	expect_true(t, saw_timeout)

	// Late completion for a reaped op is ignored.
	expect_true(t, !hgrt.loop_complete(&loop, read_op, 1))

	// A new op submitted to an already-cancelled nursery completes immediately
	// with Cancelled (and is never handed to the driver).
	new_op, nerr := hgrt.loop_submit(&loop, sansio.make_read(child, 3, buf[:]))
	expect_true(t, nerr == .None)
	expect_true(t, new_op != sansio.NO_OP)
	testing.expect_value(t, len(drv.pending), 0)
	n = hgrt.loop_drain(&loop, cq[:])
	testing.expect_value(t, n, 1)
	testing.expect_value(t, sansio.result_err(cq[0].res), sansio.Err.Cancelled)

	// Finish task lifetimes -> child and root exit gates open.
	hgrt.loop_nursery_done(&loop, child)
	n = hgrt.loop_drain(&loop, cq[:])
	expect_true(t, n >= 1)
	saw_child_exit := false
	for i in 0..<n {
		if cq[i].kind == .Nursery_Exit && cq[i].nursery == child {
			saw_child_exit = true
			testing.expect_value(t, cq[i].user, rawptr(&exit_child))
		}
	}
	expect_true(t, saw_child_exit)

	hgrt.loop_nursery_done(&loop, root)
	n = hgrt.loop_drain(&loop, cq[:])
	expect_true(t, n >= 1)
}

@(test)
test_sansio_nursery_wait_gate :: proc(t: ^testing.T) {
	loop: hgrt.Loop
	drv: hgrt.Memory_Driver
	hgrt.memory_driver_init(&drv)
	defer hgrt.memory_driver_destroy(&drv)
	hgrt.loop_init(&loop, hgrt.memory_driver(&drv))
	defer hgrt.loop_destroy(&loop)

	root, _ := hgrt.loop_nursery_spawn(&loop, sansio.NO_NURSERY)
	child_exit: int = 11
	child, _ := hgrt.loop_nursery_spawn(&loop, root, rawptr(&child_exit))
	wait_token: int = 12
	wait_op, err := hgrt.loop_submit(&loop, sansio.make_nursery_wait(root, child, rawptr(&wait_token)))
	expect_true(t, err == .None)

	// Child cannot exit while its owner task is alive.
	hgrt.loop_nursery_done(&loop, child)

	cq: [8]sansio.Completion
	n := hgrt.loop_drain(&loop, cq[:])
	testing.expect_value(t, n, 2)

	testing.expect_value(t, cq[0].kind, sansio.Op_Kind.Nursery_Exit)
	testing.expect_value(t, cq[0].nursery, child)
	testing.expect_value(t, cq[0].user, rawptr(&child_exit))

	testing.expect_value(t, cq[1].op, wait_op)
	testing.expect_value(t, cq[1].kind, sansio.Op_Kind.Nursery_Wait)
	testing.expect_value(t, cq[1].res, i32(0))
	testing.expect_value(t, cq[1].user, rawptr(&wait_token))

	hgrt.loop_nursery_done(&loop, root)
	testing.expect_value(t, hgrt.loop_drain(&loop, cq[:]), 1)
}

@(test)
test_sansio_validation_and_stale_handles :: proc(t: ^testing.T) {
	e: sansio.Engine
	sansio.engine_init(&e)

	// Invalid parent.
	_, err := sansio.nursery_spawn(&e, sansio.Nursery_Handle(0xdead_beef))
	expect_true(t, err == .Invalid_Handle)

	root, err2 := sansio.nursery_spawn(&e, sansio.NO_NURSERY)
	expect_true(t, err2 == .None)
	_ = root

	// Invalid submissions.
	_, err = sansio.submit(&e, sansio.make_timeout(root, 0))
	expect_true(t, err == .Invalid_Arg)
	empty: []u8
	_, err = sansio.submit(&e, sansio.make_read(root, 1, empty))
	expect_true(t, err == .Invalid_Arg)
	_, err = sansio.submit(&e, sansio.Submission{kind = .Nursery_Exit, nursery = root})
	expect_true(t, err == .Bad_State)

	// Stale handle after release: spawn child, finish it, then reuse the handle.
	child, _ := sansio.nursery_spawn(&e, root)
	sansio.nursery_done(&e, child)
	cq: [4]sansio.Completion
	_ = sansio.drain(&e, cq[:])
	sansio.nursery_done(&e, child) // no-op is fine; pending query must reject it
	_, err = sansio.pending_of(&e, child)
	expect_true(t, err == .Invalid_Handle)
}
