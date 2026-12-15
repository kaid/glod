package hgrt

import "sansio"

// In-memory driver for tests / deterministic simulation: accepted ops are
// parked in `pending`; the test completes them explicitly with
// memory_driver_complete (or calls loop_complete directly). Timers are driven
// by loop_tick, same as every other driver.
Memory_Driver :: struct {
	pending: [dynamic]sansio.Op_View,
}

memory_driver_init :: proc(d: ^Memory_Driver) {
	d.pending = make([dynamic]sansio.Op_View)
}

memory_driver_destroy :: proc(d: ^Memory_Driver) {
	delete(d.pending)
	d^ = {}
}

memory_driver :: proc(d: ^Memory_Driver) -> Driver {
	return Driver{
		data   = rawptr(d),
		submit = memory_driver_submit,
		on_nursery_cancel = memory_driver_on_cancel,
	}
}

memory_driver_submit :: proc(drv: ^Driver, loop: ^Loop, op: sansio.Op_Handle) -> bool {
	d := cast(^Memory_Driver)drv.data
	view, err := sansio.op_view(&loop.engine, op)
	if err != .None do return false
	append(&d.pending, view)
	return true
}

memory_driver_on_cancel :: proc(drv: ^Driver, loop: ^Loop, nursery: sansio.Nursery_Handle) {
	d := cast(^Memory_Driver)drv.data
	// Drop our armed copies for the cancelled subtree; the core will turn them
	// into Cancelled completions itself.
	write := 0
	for i := 0; i < len(d.pending); i += 1 {
		view := d.pending[i]
		if sansio.nursery_is_descendant(&loop.engine, view.nursery, nursery) {
			continue
		}
		d.pending[write] = view
		write += 1
	}
	resize(&d.pending, write)
}

// Complete a parked op by handle. Returns false when it is no longer pending
// (stale/duplicate completion) or not owned by this driver.
memory_driver_complete :: proc(d: ^Memory_Driver, loop: ^Loop, op: sansio.Op_Handle, res: i32) -> bool {
	for i := 0; i < len(d.pending); i += 1 {
		if d.pending[i].handle == op {
			last := len(d.pending) - 1
			d.pending[i] = d.pending[last]
			pop(&d.pending)
			return sansio.complete(&loop.engine, op, res)
		}
	}
	return sansio.complete(&loop.engine, op, res)
}

// Complete the parked op at `index`.
memory_driver_complete_at :: proc(d: ^Memory_Driver, loop: ^Loop, index: int, res: i32) -> bool {
	if index < 0 || index >= len(d.pending) do return false
	op := d.pending[index].handle
	last := len(d.pending) - 1
	d.pending[index] = d.pending[last]
	pop(&d.pending)
	return sansio.complete(&loop.engine, op, res)
}
