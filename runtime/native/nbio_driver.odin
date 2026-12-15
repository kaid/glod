// Native sans-io driver backed by core:nbio.
//
// The driver translates sans-io ops into nbio operations and calls
// sansio.complete from nbio callbacks. Loop timeouts are still driven by the
// host calling loop_tick(now_ns); nbio is used for socket/file readiness only.
package native

import "core:mem"
import "core:nbio"
import "core:net"
import hgrt ".."
import sansio "../sansio"

Nbio_Driver :: struct {
	evloop:    ^nbio.Event_Loop,
	pending:   [sansio.MAX_OPS]^Nbio_Pending,
	allocator: mem.Allocator,
	owns_loop: bool,
}

Nbio_Pending :: struct {
	driver:    ^Nbio_Driver,
	handle:    sansio.Op_Handle,
	op:        ^nbio.Operation,
	allocator: mem.Allocator,
}

// Acquire the current thread's nbio event loop. Must be called on the thread
// that will drive the Loop.
nbio_driver_init :: proc(d: ^Nbio_Driver, allocator := context.allocator) -> bool {
	d^ = {}
	d.allocator = allocator
	if err := nbio.acquire_thread_event_loop(); err != nil {
		return false
	}
	d.evloop = nbio.current_thread_event_loop()
	d.owns_loop = true
	return true
}

nbio_driver_destroy :: proc(data: rawptr) {
	d := cast(^Nbio_Driver)data
	if d == nil do return

	for i in 0..<sansio.MAX_OPS {
		p := d.pending[i]
		if p == nil do continue
		if p.op != nil {
			nbio.remove(p.op)
		}
		free(p, p.allocator)
		d.pending[i] = nil
	}
	if d.owns_loop {
		nbio.release_thread_event_loop()
		d.owns_loop = false
	}
	d.evloop = nil
}

nbio_driver :: proc(d: ^Nbio_Driver) -> hgrt.Driver {
	return hgrt.Driver{
		data    = rawptr(d),
		submit  = nbio_driver_submit,
		on_nursery_cancel = nbio_driver_on_cancel,
		destroy = nbio_driver_destroy_proc,
	}
}

nbio_driver_destroy_proc :: proc(data: rawptr) {
	nbio_driver_destroy(data)
}

nbio_driver_submit :: proc(data: rawptr, loop: ^hgrt.Loop, op: sansio.Op_Handle) -> bool {
	d := cast(^Nbio_Driver)data
	view, err := sansio.op_view(&loop.engine, op)
	if err != .None do return false

	slot := sansio.op_handle_slot(op)
	if slot < 0 || slot >= sansio.MAX_OPS do return false
	if d.pending[slot] != nil do return false

	p := new(Nbio_Pending, d.allocator)
	p^ = {driver = d, handle = op, allocator = d.allocator}

	nop: ^nbio.Operation
	#partial switch view.kind {
	case .Recv:
		bufs := new([1][]u8, d.allocator)
		bufs[0] = view.buf
		sock := net.TCP_Socket(i64(view.fd))
		nop = nbio.prep_recv(nbio.Any_Socket(sock), bufs[:], nbio_callback, l = d.evloop)
		free(bufs, d.allocator)
	case .Send:
		bufs := new([1][]u8, d.allocator)
		bufs[0] = view.buf
		sock := net.TCP_Socket(i64(view.fd))
		nop = nbio.prep_send(nbio.Any_Socket(sock), bufs[:], nbio_callback, l = d.evloop)
		free(bufs, d.allocator)
	case .Read:
		nop = nbio.prep_read(nbio.Handle(view.fd), int(view.offset), view.buf, nbio_callback, l = d.evloop)
	case .Write:
		nop = nbio.prep_write(nbio.Handle(view.fd), int(view.offset), view.buf, nbio_callback, l = d.evloop)
	case .Accept:
		sock := net.TCP_Socket(i64(view.fd))
		nop = nbio.prep_accept(sock, nbio_callback, l = d.evloop)
	case:
		free(p, d.allocator)
		return false
	}

	if nop == nil {
		free(p, d.allocator)
		return false
	}

	p.op = nop
	nop.user_data[0] = rawptr(p)
	nop.user_data[1] = rawptr(loop)
	d.pending[slot] = p
	nbio.exec(nop)
	return true
}

nbio_callback :: proc(op: ^nbio.Operation) {
	p := cast(^Nbio_Pending)op.user_data[0]
	loop := cast(^hgrt.Loop)op.user_data[1]
	if p == nil || loop == nil do return

	res: i32 = -1
	#partial switch op.type {
	case .Recv:
		if op.recv.err == nil {
			res = i32(op.recv.received)
		}
	case .Send:
		if op.send.err == nil {
			res = i32(op.send.sent)
		}
	case .Read:
		if op.read.err == nil {
			res = i32(op.read.read)
		}
	case .Write:
		if op.write.err == nil {
			res = i32(op.write.written)
		}
	case .Accept:
		if op.accept.err == nil {
			// Accepted socket fd/handle encoded in the completion result.
			res = i32(i64(op.accept.client))
		}
	}

	// Detach from the driver before completing: the core may recycle the op
	// slot immediately and the nbio operation is recycled after this callback.
	d := p.driver
	slot := sansio.op_handle_slot(p.handle)
	if slot >= 0 && slot < sansio.MAX_OPS && d.pending[slot] == p {
		d.pending[slot] = nil
	}
	handle := p.handle
	alloc := p.allocator
	free(p, alloc)

	_ = sansio.complete(&loop.engine, handle, res)
}

nbio_driver_on_cancel :: proc(data: rawptr, loop: ^hgrt.Loop, nursery: sansio.Nursery_Handle) {
	d := cast(^Nbio_Driver)data
	for i in 0..<sansio.MAX_OPS {
		p := d.pending[i]
		if p == nil do continue

		view, err := sansio.op_view(&loop.engine, p.handle)
		cancel_it := err != .None
		if !cancel_it {
			cancel_it = sansio.nursery_is_descendant(&loop.engine, view.nursery, nursery)
		}
		if !cancel_it do continue

		if p.op != nil {
			// No callback will fire after remove; the core will emit Cancelled.
			nbio.remove(p.op)
		}
		d.pending[i] = nil
		free(p, p.allocator)
	}
}
