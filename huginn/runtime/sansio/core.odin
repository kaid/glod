// Huginn sans-io structured-concurrency core.
//
// Pure state machine: no fd, no event loop, no clock reads, no callbacks, no
// locks, no hidden allocations. Drivers submit intents, drive time explicitly,
// inject completions and drain completion records through the same Odin API.
//
// Handles are slot:32 | generation:32. A nursery's `pending` counts its owner
// task, child nurseries and live operations; it opens the exit gate only at 0.
package sansio

MAX_NURSERIES :: 256
MAX_OPS       :: 1024
MAX_CQES      :: 2048

Nursery_Handle :: distinct u64
Op_Handle      :: distinct u64

NO_NURSERY :: Nursery_Handle(0)
NO_OP      :: Op_Handle(0)

Err :: enum i32 {
	None           = 0,
	Cancelled      = -125,
	Timeout        = -110,
	Invalid_Handle = -22,
	Bad_State      = -1,
	Invalid_Arg    = -2,
	No_Space       = -3,
}

Op_Kind :: enum u8 {
	Free_,
	Timeout,
	Read,
	Write,
	Nursery_Wait,
	Nursery_Exit,
	Recv,
	Send,
	Accept,
}

Ns_State :: enum u8 { Free_, Live, Cancelled }
Op_State :: enum u8 { Free_, Pending, Done }

// Completion record. `res >= 0` means success (bytes/0); `res < 0` is an
// `Err` value (use `result_err`). For `.Nursery_Exit`, `reason` is the exit /
// cancel reason and `user` is the nursery's exit_user token.
Completion :: struct {
	op:      Op_Handle,
	user:    rawptr,
	nursery: Nursery_Handle,
	kind:    Op_Kind,
	res:     i32,
	reason:  i32,
}

// Read-only view of a live operation, handed to drivers.
Op_View :: struct {
	handle:      Op_Handle,
	kind:        Op_Kind,
	nursery:     Nursery_Handle,
	target:      Nursery_Handle,
	user:        rawptr,
	fd:          i32,
	buf:         []u8,
	offset:      i64,
	deadline_ns: i64,
}

// Submission request. `buf` is borrowed and must stay valid/pinned until the
// operation completes.
Submission :: struct {
	kind:        Op_Kind,
	nursery:     Nursery_Handle,
	target:      Nursery_Handle,
	user:        rawptr,
	fd:          i32,
	buf:         []u8,
	offset:      i64,
	deadline_ns: i64,
}

Nursery :: struct {
	gen:         u32,
	state:       Ns_State,
	parent:      Nursery_Handle,
	pending:     i32,
	exit_user:   rawptr,
	exit_reason: i32,
	exit_sent:   bool,
}

Op :: struct {
	gen:         u32,
	kind:        Op_Kind,
	state:       Op_State,
	nursery:     Nursery_Handle,
	target:      Nursery_Handle,
	user:        rawptr,
	fd:          i32,
	buf:         rawptr,
	len:         int,
	offset:      i64,
	deadline_ns: i64,
}

Engine :: struct {
	nurseries: [MAX_NURSERIES]Nursery,
	ops:       [MAX_OPS]Op,
	cq:        [MAX_CQES]Completion,
	head:      int,
	tail:      int,
	count:     int,
	wakeups:   int,
	now_ns:    i64,
}

// ------------------------------------------------------------- helpers -

make_op_handle :: #force_inline proc(slot: u32, gen: u32) -> Op_Handle {
	return Op_Handle(u64(gen) << 32 | u64(slot))
}

make_nursery_handle :: #force_inline proc(slot: u32, gen: u32) -> Nursery_Handle {
	return Nursery_Handle(u64(gen) << 32 | u64(slot))
}

split_handle :: #force_inline proc(h: u64) -> (slot: u32, gen: u32) {
	return u32(h & 0xFFFF_FFFF), u32(h >> 32)
}

result_err :: proc(res: i32) -> Err {
	if res >= 0 do return .None
	switch res {
	case i32(Err.Cancelled):      return .Cancelled
	case i32(Err.Timeout):        return .Timeout
	case i32(Err.Invalid_Handle): return .Invalid_Handle
	case i32(Err.Bad_State):      return .Bad_State
	case i32(Err.Invalid_Arg):    return .Invalid_Arg
	case i32(Err.No_Space):       return .No_Space
	}
	return .Bad_State
}

// ------------------------------------------------------ submission sugar -

make_timeout :: proc(nursery: Nursery_Handle, deadline_ns: i64, user: rawptr = nil) -> Submission {
	return Submission{kind = .Timeout, nursery = nursery, user = user, deadline_ns = deadline_ns}
}

make_read :: proc(nursery: Nursery_Handle, fd: i32, buf: []u8, user: rawptr = nil, offset: i64 = 0) -> Submission {
	return Submission{kind = .Read, nursery = nursery, fd = fd, buf = buf, user = user, offset = offset}
}

make_write :: proc(nursery: Nursery_Handle, fd: i32, buf: []u8, user: rawptr = nil, offset: i64 = 0) -> Submission {
	return Submission{kind = .Write, nursery = nursery, fd = fd, buf = buf, user = user, offset = offset}
}

make_recv :: proc(nursery: Nursery_Handle, fd: i32, buf: []u8, user: rawptr = nil) -> Submission {
	return Submission{kind = .Recv, nursery = nursery, fd = fd, buf = buf, user = user}
}

make_send :: proc(nursery: Nursery_Handle, fd: i32, buf: []u8, user: rawptr = nil) -> Submission {
	return Submission{kind = .Send, nursery = nursery, fd = fd, buf = buf, user = user}
}

make_nursery_wait :: proc(nursery: Nursery_Handle, target: Nursery_Handle, user: rawptr = nil) -> Submission {
	return Submission{kind = .Nursery_Wait, nursery = nursery, target = target, user = user}
}

make_accept :: proc(nursery: Nursery_Handle, fd: i32, user: rawptr = nil) -> Submission {
	return Submission{kind = .Accept, nursery = nursery, fd = fd, user = user}
}

// ------------------------------------------------------------- engine -

engine_init :: proc(e: ^Engine) {
	for i in 0..<MAX_NURSERIES {
		e.nurseries[i] = {}
		e.nurseries[i].gen = 1
	}
	for i in 0..<MAX_OPS {
		e.ops[i] = {}
		e.ops[i].gen = 1
	}
	for i in 0..<MAX_CQES {
		e.cq[i] = {}
	}
	e.head = 0
	e.tail = 0
	e.count = 0
	e.wakeups = 0
	e.now_ns = 0
}

enqueue :: proc(e: ^Engine, c: Completion) {
	// Caller must drain; fixed capacity is part of the contract.
	if e.count >= MAX_CQES do return
	e.cq[e.tail] = c
	e.tail = (e.tail + 1) % MAX_CQES
	e.count += 1
	e.wakeups += 1
}

lookup_nursery :: proc(e: ^Engine, h: Nursery_Handle) -> ^Nursery {
	if h == NO_NURSERY do return nil
	slot, gen := split_handle(u64(h))
	if slot >= MAX_NURSERIES do return nil
	n := &e.nurseries[slot]
	if n.gen != gen || n.state == .Free_ do return nil
	return n
}

lookup_op :: proc(e: ^Engine, h: Op_Handle) -> ^Op {
	if h == NO_OP do return nil
	slot, gen := split_handle(u64(h))
	if slot >= MAX_OPS do return nil
	op := &e.ops[slot]
	if op.gen != gen || op.state == .Free_ do return nil
	return op
}

alloc_op :: proc(e: ^Engine) -> (Op_Handle, ^Op) {
	for i in 0..<MAX_OPS {
		op := &e.ops[i]
		if op.state == .Free_ {
			gen := op.gen + 1
			op.gen = gen
			op.state = .Pending
			op.kind = .Free_
			op.nursery = NO_NURSERY
			op.target = NO_NURSERY
			op.user = nil
			op.fd = 0
			op.buf = nil
			op.len = 0
			op.offset = 0
			op.deadline_ns = 0
			return make_op_handle(u32(i), gen), op
		}
	}
	return NO_OP, nil
}

complete_op :: proc(e: ^Engine, h: Op_Handle, res: i32) -> bool {
	op := lookup_op(e, h)
	if op == nil || op.state != .Pending do return false

	op.state = .Done
	owner := op.nursery
	kind := op.kind
	user := op.user
	nursery := op.nursery
	enqueue(e, Completion{
		op = h,
		user = user,
		nursery = nursery,
		kind = kind,
		res = res,
		reason = 0,
	})

	// Slot is reusable immediately: gen was bumped at allocation, so stale
	// handles can never alias the next operation in this slot.
	op.state = .Free_
	if p := lookup_nursery(e, owner); p != nil && p.pending > 0 {
		p.pending -= 1
	}
	maybe_exit(e, owner)
	return true
}

maybe_exit :: proc(e: ^Engine, start: Nursery_Handle) {
	cur := start
	guard := 0
	for cur != NO_NURSERY && guard < MAX_NURSERIES * 2 {
		guard += 1
		n := lookup_nursery(e, cur)
		if n == nil || n.exit_sent || n.pending != 0 do return

		n.exit_sent = true
		reason := n.exit_reason
		exit_user := n.exit_user
		enqueue(e, Completion{
			op = NO_OP,
			user = exit_user,
			nursery = cur,
			kind = .Nursery_Exit,
			res = reason,
			reason = reason,
		})

		// Wake everyone waiting for this nursery's exit gate.
		for i in 0..<MAX_OPS {
			op := &e.ops[i]
			if op.state != .Pending || op.kind != .Nursery_Wait do continue
			if op.target != cur do continue
			_ = complete_op(e, make_op_handle(u32(i), op.gen), reason)
		}

		parent := n.parent
		if parent != NO_NURSERY {
			if p := lookup_nursery(e, parent); p != nil && p.pending > 0 {
				p.pending -= 1
			}
		}
		n.state = .Free_
		cur = parent
	}
}

nursery_spawn :: proc(e: ^Engine, parent: Nursery_Handle, exit_user: rawptr = nil) -> (Nursery_Handle, Err) {
	p := lookup_nursery(e, parent)
	if parent != NO_NURSERY && p == nil do return NO_NURSERY, .Invalid_Handle

	for i in 0..<MAX_NURSERIES {
		n := &e.nurseries[i]
		if n.state != .Free_ do continue

		gen := n.gen + 1
		n.gen = gen
		n.state = .Live
		n.parent = parent
		n.pending = 1 // owner task holds the nursery open
		n.exit_user = exit_user
		n.exit_reason = 0
		n.exit_sent = false

		if p != nil {
			if p.state == .Cancelled do n.state = .Cancelled
			n.exit_reason = p.exit_reason
			p.pending += 1
		}
		return make_nursery_handle(u32(i), gen), .None
	}
	return NO_NURSERY, .No_Space
}

nursery_acquire :: proc(e: ^Engine, h: Nursery_Handle) {
	n := lookup_nursery(e, h)
	if n != nil {
		n.pending += 1
	}
}

nursery_done :: proc(e: ^Engine, h: Nursery_Handle) {
	n := lookup_nursery(e, h)
	if n == nil || n.exit_sent do return
	if n.pending > 0 {
		n.pending -= 1
	}
	maybe_exit(e, h)
}

nursery_is_descendant :: proc(e: ^Engine, node: Nursery_Handle, root: Nursery_Handle) -> bool {
	cur := node
	for cur != NO_NURSERY {
		if cur == root do return true
		n := lookup_nursery(e, cur)
		if n == nil do return false
		cur = n.parent
	}
	return false
}

nursery_cancel :: proc(e: ^Engine, root: Nursery_Handle, reason: i32 = i32(Err.Cancelled)) {
	target := lookup_nursery(e, root)
	if target == nil do return

	// Mark the whole subtree first: late submissions must see the flag.
	for i in 0..<MAX_NURSERIES {
		n := &e.nurseries[i]
		if n.state == .Free_ do continue
		h := make_nursery_handle(u32(i), n.gen)
		if !nursery_is_descendant(e, h, root) do continue
		if n.state != .Cancelled {
			n.state = .Cancelled
			n.exit_reason = reason
		}
	}

	// Reap every pending op owned by that subtree. No recursion into host code.
	for i in 0..<MAX_OPS {
		op := &e.ops[i]
		if op.state != .Pending do continue
		if !nursery_is_descendant(e, op.nursery, root) do continue
		_ = complete_op(e, make_op_handle(u32(i), op.gen), i32(Err.Cancelled))
	}
}

submit :: proc(e: ^Engine, sub: Submission) -> (Op_Handle, Err) {
	owner := lookup_nursery(e, sub.nursery)
	if owner == nil do return NO_OP, .Invalid_Handle

	#partial switch sub.kind {
	case .Timeout:
		if sub.deadline_ns <= 0 do return NO_OP, .Invalid_Arg
	case .Read, .Write:
		if sub.fd < 0 || len(sub.buf) == 0 || raw_data(sub.buf) == nil || sub.offset < 0 do return NO_OP, .Invalid_Arg
	case .Recv, .Send:
		if sub.fd < 0 || len(sub.buf) == 0 || raw_data(sub.buf) == nil do return NO_OP, .Invalid_Arg
	case .Accept:
		if sub.fd < 0 do return NO_OP, .Invalid_Arg
	case .Nursery_Wait:
		if sub.target == NO_NURSERY || sub.target == sub.nursery do return NO_OP, .Invalid_Handle
		if lookup_nursery(e, sub.target) == nil do return NO_OP, .Invalid_Handle
	case:
		return NO_OP, .Bad_State
	}

	h, op := alloc_op(e)
	if op == nil do return NO_OP, .No_Space

	op.kind = sub.kind
	op.nursery = sub.nursery
	op.target = sub.target
	op.user = sub.user
	op.fd = sub.fd
	op.buf = raw_data(sub.buf)
	op.len = len(sub.buf)
	op.offset = sub.offset
	op.deadline_ns = sub.deadline_ns
	owner.pending += 1

	if owner.state == .Cancelled {
		_ = complete_op(e, h, i32(Err.Cancelled))
	}
	return h, .None
}

complete :: proc(e: ^Engine, h: Op_Handle, res: i32) -> bool {
	return complete_op(e, h, res)
}

tick :: proc(e: ^Engine, now_ns: i64) -> int {
	e.now_ns = now_ns
	before := e.wakeups
	for {
		fired := false
		for i in 0..<MAX_OPS {
			op := &e.ops[i]
			if op.state != .Pending || op.kind != .Timeout || op.deadline_ns == 0 do continue
			if op.deadline_ns <= now_ns {
				_ = complete_op(e, make_op_handle(u32(i), op.gen), 0)
				fired = true
				break
			}
		}
		if !fired do break
	}
	return e.wakeups - before
}

next_deadline :: proc(e: ^Engine) -> i64 {
	best := i64(0)
	for i in 0..<MAX_OPS {
		op := &e.ops[i]
		if op.state != .Pending || op.kind != .Timeout || op.deadline_ns == 0 do continue
		if best == 0 || op.deadline_ns < best do best = op.deadline_ns
	}
	return best
}

drain :: proc(e: ^Engine, out: []Completion) -> int {
	n := 0
	for n < len(out) && e.count > 0 {
		out[n] = e.cq[e.head]
		e.head = (e.head + 1) % MAX_CQES
		e.count -= 1
		n += 1
	}
	return n
}

pending_of :: proc(e: ^Engine, h: Nursery_Handle) -> (int, Err) {
	n := lookup_nursery(e, h)
	if n == nil do return -1, .Invalid_Handle
	return int(n.pending), .None
}

nursery_canceled :: proc(e: ^Engine, h: Nursery_Handle) -> bool {
	n := lookup_nursery(e, h)
	if n == nil do return true
	return n.state == .Cancelled
}

op_pending :: proc(e: ^Engine, h: Op_Handle) -> bool {
	op := lookup_op(e, h)
	if op == nil do return false
	return op.state == .Pending
}

op_view :: proc(e: ^Engine, h: Op_Handle) -> (Op_View, Err) {
	op := lookup_op(e, h)
	if op == nil do return {}, .Invalid_Handle

	view := Op_View{
		handle  = h,
		kind    = op.kind,
		nursery = op.nursery,
		target  = op.target,
		user    = op.user,
		fd      = op.fd,
		offset  = op.offset,
		deadline_ns = op.deadline_ns,
	}
	if op.buf != nil && op.len > 0 {
		view.buf = ([^]u8)(op.buf)[:op.len]
	}
	return view, .None
}

// Handle helpers for drivers (handle layout is part of the driver contract).
op_handle_slot :: proc(h: Op_Handle) -> int {
	slot, _ := split_handle(u64(h))
	return int(slot)
}

nursery_handle_slot :: proc(h: Nursery_Handle) -> int {
	slot, _ := split_handle(u64(h))
	return int(slot)
}
