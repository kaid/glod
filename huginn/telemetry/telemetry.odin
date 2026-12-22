// Compact in-process telemetry for Huginn:
// - static u16 operation IDs
// - fixed-size span ring + edge topology aggregates + log histograms
// - thread-local span stack (current trace/parent), single collector mutex
// Designed for a single process / small monolith. No business database writes.
package telemetry

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"

MAX_OPS      :: 256
MAX_EDGES    :: 256
MAX_SPANS    :: 4096
HIST_BUCKETS :: 32
MAX_DEPTH    :: 64
LABEL_ORIGIN_MAX  :: 64
LABEL_CONTEXT_MAX :: 128

Op :: u16

Span_Handle :: struct {
	valid:       bool,
	trace_id:    u64,
	span_id:     u32,
	parent_id:   u32,
	parent_op:   Op,
	op:          Op,
	start_tick:  time.Tick,
	start_ns:    i64,
	root:        bool,
	origin_buf:  [LABEL_ORIGIN_MAX]u8,
	origin_len:  u8,
	context_buf: [LABEL_CONTEXT_MAX]u8,
	context_len: u8,
}

Span_Event :: struct {
	trace_id:   u64,
	span_id:    u32,
	parent_id:  u32,
	op:         Op,
	parent_op:  Op,
	status:     u16,
	flags:      u8, // bit0: error
	pad:        u8,
	start_ns:    i64,
	dur_ns:      i64,
	wait_ns:     i64,
	origin_buf:  [LABEL_ORIGIN_MAX]u8,
	origin_len:  u8,
	context_buf: [LABEL_CONTEXT_MAX]u8,
	context_len: u8,
}

Edge_Stat :: struct {
	parent_op: Op,
	op:        Op,
	count:     u64,
	errors:    u64,
	total_ns:  u64,
	max_ns:    u64,
	wait_ns:   u64,
	hist:      [HIST_BUCKETS]u64,
}

@(thread_local) tl_stack: [MAX_DEPTH]Span_Handle
@(thread_local) tl_depth: int
@(thread_local) tl_trace_id: u64

@(private = "file") g_mutex: sync.Mutex
@(private = "file") g_enabled: bool
@(private = "file") g_ops: [MAX_OPS]string
@(private = "file") g_op_count: int
@(private = "file") g_edges: [MAX_EDGES]Edge_Stat
@(private = "file") g_edge_count: int
@(private = "file") g_spans: [MAX_SPANS]Span_Event
@(private = "file") g_span_write: u64
@(private = "file") g_total_spans: u64
@(private = "file") g_dropped_spans: u64
@(private = "file") g_next_trace: u64
@(private = "file") g_next_span: u32
@(private = "file") g_start_tick: time.Tick
@(private = "file") g_start_wall_ms: i64

@(private = "file")
hist_bounds := [HIST_BUCKETS - 1]i64{
	100_000, 250_000, 500_000, 1_000_000, 2_500_000, 5_000_000, 10_000_000, 25_000_000,
	50_000_000, 100_000_000, 250_000_000, 500_000_000, 1_000_000_000, 2_500_000_000,
	5_000_000_000, 10_000_000_000, 25_000_000_000, 50_000_000_000, 100_000_000_000,
	250_000_000_000, 500_000_000_000, 1_000_000_000_000, 2_500_000_000_000,
	5_000_000_000_000, 10_000_000_000_000, 25_000_000_000_000, 50_000_000_000_000,
	100_000_000_000_000, 250_000_000_000_000, 500_000_000_000_000,
	1_000_000_000_000_000,
}

configure :: proc(enabled: bool) {
	if enabled && !g_enabled {
		if g_start_tick._nsec == 0 do g_start_tick = time.tick_now()
		if g_start_wall_ms == 0 do g_start_wall_ms = time.time_to_unix(time.now()) * 1000
	}
	g_enabled = enabled
}

enabled :: proc() -> bool {
	return g_enabled
}

reset :: proc() {
	sync.mutex_lock(&g_mutex)
	g_edge_count = 0
	g_span_write = 0
	g_total_spans = 0
	g_dropped_spans = 0
	sync.mutex_unlock(&g_mutex)
	tl_depth = 0
	tl_trace_id = 0
}

@(private = "file")
op_id_unlocked :: proc(name: string) -> Op {
	for i in 0 ..< g_op_count {
		if g_ops[i] == name do return Op(i + 1)
	}
	if g_op_count >= MAX_OPS do return 0
	id := Op(g_op_count + 1)
	g_ops[g_op_count] = strings.clone(name, runtime.heap_allocator())
	g_op_count += 1
	return id
}

register_op :: proc(name: string) -> Op {
	if len(name) == 0 do return 0
	sync.mutex_lock(&g_mutex)
	id := op_id_unlocked(name)
	sync.mutex_unlock(&g_mutex)
	return id
}

op_name :: proc(op: Op) -> string {
	if op == 0 do return "(root)"
	i := int(op) - 1
	if i < 0 || i >= g_op_count do return "(unknown)"
	return g_ops[i]
}

@(private = "file")
next_trace_id :: proc() -> u64 {
	n := sync.atomic_add(&g_next_trace, u64(1)) + 1
	// Keep high bit set so trace ids are stable non-zero hex strings.
	return (u64(1) << 63) | (n & 0x7fff_ffff_ffff_ffff)
}

@(private = "file")
next_span_id :: proc() -> u32 {
	n := sync.atomic_add(&g_next_span, u32(1)) + 1
	if n == 0 do n = 1
	return n
}

@(private = "file")
now_ns :: proc() -> i64 {
	return i64(time.tick_now()._nsec)
}

span_begin_with_trace :: proc(op: Op, trace_id: u64, parent_id: u32, parent_op: Op, root: bool) -> Span_Handle {
	if !g_enabled || op == 0 do return {}
	ticks := time.tick_now()
	base := g_start_tick._nsec != 0 ? g_start_tick._nsec : ticks._nsec
	start_ns := i64(ticks._nsec) - base
	if start_ns < 0 do start_ns = 0
	h := Span_Handle{
		valid      = true,
		trace_id   = trace_id,
		span_id    = next_span_id(),
		parent_id  = parent_id,
		parent_op  = parent_op,
		op         = op,
		start_tick = ticks,
		start_ns   = start_ns,
		root       = root,
	}
	if tl_depth < MAX_DEPTH {
		tl_stack[tl_depth] = h
		tl_depth += 1
	}
	if root do tl_trace_id = h.trace_id
	return h
}

// Begin a new root span/trace (HTTP request or background job).
begin_trace :: proc(op: Op) -> Span_Handle {
	if !g_enabled || op == 0 do return {}
	tid := next_trace_id()
	// Reset any stale stack from an aborted previous trace.
	tl_depth = 0
	return span_begin_with_trace(op, tid, 0, 0, true)
}

// Begin a child span in the current thread-local trace.
begin :: proc(op: Op) -> Span_Handle {
	if !g_enabled || op == 0 do return {}
	if tl_depth > 0 {
		parent := tl_stack[tl_depth - 1]
		return span_begin_with_trace(op, parent.trace_id, parent.span_id, parent.op, false)
	}
	return begin_trace(op)
}

begin_named :: proc(name: string) -> Span_Handle {
	return begin(register_op(name))
}

// Begin a child span only when a trace is already active on this thread.
// Avoids creating orphan root traces from optional instrumentation hooks.
trace_active :: proc() -> bool {
	return g_enabled && tl_depth > 0
}

begin_child_named :: proc(name: string) -> Span_Handle {
	if !trace_active() do return {}
	return begin(register_op(name))
}

// Begin a child span attached to an explicit parent handle without touching
// the thread-local stack. Used for deferred lifecycle spans (e.g. stream waits)
// when the parent trace is temporarily detached.
begin_detached_child_named :: proc(parent: Span_Handle, name: string) -> Span_Handle {
	if !g_enabled || !parent.valid do return {}
	op := register_op(name)
	if op == 0 do return {}
	ticks := time.tick_now()
	base := g_start_tick._nsec != 0 ? g_start_tick._nsec : ticks._nsec
	start_ns := i64(ticks._nsec) - base
	if start_ns < 0 do start_ns = 0
	return Span_Handle{
		valid      = true,
		trace_id   = parent.trace_id,
		span_id    = next_span_id(),
		parent_id  = parent.span_id,
		parent_op  = parent.op,
		op         = op,
		start_tick = ticks,
		start_ns   = start_ns,
		root       = false,
	}
}

@(private = "file")
label_char_ok :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
		c == '_' || c == '.' || c == ':' || c == '/' || c == '@' || c == '-' || c == ',' || c == '=' || c == '+'
}

@(private = "file")
label_copy :: proc(dst: []u8, src: string) -> int {
	n := 0
	for i in 0 ..< len(src) {
		if n >= len(dst) do break
		c := src[i]
		if label_char_ok(c) {
			dst[n] = c
			n += 1
		}
	}
	return n
}

@(private = "file")
context_has_token :: proc(buf: []u8, token: []u8) -> bool {
	if len(token) == 0 do return false
	start := 0
	for i in 0 ..= len(buf) {
		if i == len(buf) || buf[i] == ',' {
			if i - start == len(token) {
				same := true
				for j in 0 ..< len(token) {
					if buf[start + j] != token[j] {
						same = false
						break
					}
				}
				if same do return true
			}
			start = i + 1
		}
	}
	return false
}

// Attach the interaction origin/context from a request header to the active
// root span. Values are sanitized (printable safe tokens only) and truncated to
// fixed-size buffers, so high-cardinality IDs stay bounded.
set_trace_origin :: proc(origin, ctx: string) {
	if tl_depth <= 0 do return
	h := &tl_stack[0]
	h.origin_len = u8(label_copy(h.origin_buf[:], origin))
	h.context_len = u8(label_copy(h.context_buf[:], ctx))
}

// Append a downstream context token (e.g. story=4) to the active root span.
append_trace_context :: proc(label: string) {
	if tl_depth <= 0 do return
	if len(label) == 0 do return
	h := &tl_stack[0]
	tmp: [LABEL_CONTEXT_MAX]u8
	n := label_copy(tmp[:], label)
	if n == 0 do return
	existing := h.context_buf[:int(h.context_len)]
	if context_has_token(existing, tmp[:n]) do return
	if int(h.context_len) < len(h.context_buf) && h.context_len > 0 {
		h.context_buf[int(h.context_len)] = ','
		h.context_len += 1
	}
	room := len(h.context_buf) - int(h.context_len)
	if room <= 0 do return
	take := n < room ? n : room
	for i in 0 ..< take do h.context_buf[int(h.context_len) + i] = tmp[i]
	h.context_len += u8(take)
}

begin_trace_named :: proc(name: string) -> Span_Handle {
	return begin_trace(register_op(name))
}

@(private = "file")
bucket_for_ns :: proc(ns: i64) -> int {
	v := ns < 0 ? 0 : ns
	for b in 0 ..< len(hist_bounds) {
		if v <= hist_bounds[b] do return b
	}
	return HIST_BUCKETS - 1
}

@(private = "file")
record_event :: proc(h: Span_Handle, dur_ns: i64, wait_ns: i64, status: u16, failed: bool) {
	ev := Span_Event{
		trace_id    = h.trace_id,
		span_id     = h.span_id,
		parent_id   = h.parent_id,
		op          = h.op,
		parent_op   = h.parent_op,
		status      = status,
		flags       = failed ? u8(1) : u8(0),
		start_ns    = h.start_ns,
		dur_ns      = dur_ns,
		wait_ns     = wait_ns,
		origin_buf  = h.origin_buf,
		origin_len  = h.origin_len,
		context_buf = h.context_buf,
		context_len = h.context_len,
	}
	sync.mutex_lock(&g_mutex)
	if g_span_write >= MAX_SPANS && g_span_write % MAX_SPANS == 0 {
		// Ring overwrite is expected; dropped counts only apply to explicit drops.
	}
	g_spans[g_span_write % MAX_SPANS] = ev
	g_span_write += 1
	g_total_spans += 1
	// Aggregate per (parent_op, op) edge.
	index := -1
	for i in 0 ..< g_edge_count {
		if g_edges[i].parent_op == h.parent_op && g_edges[i].op == h.op {
			index = i
			break
		}
	}
	if index < 0 && g_edge_count < MAX_EDGES {
		index = g_edge_count
		g_edges[index] = Edge_Stat{parent_op = h.parent_op, op = h.op}
		g_edge_count += 1
	}
	if index >= 0 {
		e := &g_edges[index]
		e.count += 1
		if failed do e.errors += 1
		e.total_ns += u64(dur_ns < 0 ? 0 : dur_ns)
		if dur_ns > i64(e.max_ns) do e.max_ns = u64(dur_ns)
		e.wait_ns += u64(wait_ns < 0 ? 0 : wait_ns)
		e.hist[bucket_for_ns(dur_ns)] += 1
	}
	sync.mutex_unlock(&g_mutex)
}

span_end :: proc(h_in: Span_Handle, status: u16 = 0, failed: bool = false) {
	h := h_in
	if !h.valid do return
	if h.root && tl_depth > 0 && tl_stack[0].span_id == h.span_id {
		h.origin_len = tl_stack[0].origin_len
		h.origin_buf = tl_stack[0].origin_buf
		h.context_len = tl_stack[0].context_len
		h.context_buf = tl_stack[0].context_buf
	}
	end_tick := time.tick_now()
	dur_ns := i64(time.duration_nanoseconds(time.tick_diff(h.start_tick, end_tick)))
	if dur_ns < 0 do dur_ns = 0
	// Pop thread-local stack (tolerate out-of-order cancellation by searching).
	if tl_depth > 0 && tl_stack[tl_depth - 1].span_id == h.span_id {
		tl_depth -= 1
	} else {
		for i := tl_depth - 1; i >= 0; i -= 1 {
			if tl_stack[i].span_id == h.span_id {
				for j := i; j < tl_depth - 1; j += 1 do tl_stack[j] = tl_stack[j + 1]
				tl_depth -= 1
				break
			}
		}
	}
	if h.root do tl_trace_id = 0
	record_event(h, dur_ns, 0, status, failed)
}

span_end_named :: proc(h: Span_Handle, status: u16 = 0, failed: bool = false) {
	span_end(h, status, failed)
}

end_root :: proc(status: u16 = 0, failed: bool = false) {
	if tl_depth > 0 {
		h := tl_stack[0]
		// Close any unclosed children before root.
		for tl_depth > 1 {
			extra := tl_stack[tl_depth - 1]
			tl_depth -= 1
			record_event(extra, 0, 0, 0, false)
		}
		span_end(h, status, failed)
	}
}

// Detach the active root span without ending it yet (used when a response
// streams asynchronously and the trace must resume during each stream pump).
detach_root :: proc() -> Span_Handle {
	if tl_depth <= 0 do return {}
	h := tl_stack[0]
	tl_depth = 0
	tl_trace_id = 0
	return h
}

// Reattach a detached root span to this thread's span stack so nested spans
// during a deferred stream pump attach to the same trace.
resume_root :: proc(h: Span_Handle) -> bool {
	if !h.valid do return false
	tl_stack[0] = h
	tl_depth = 1
	tl_trace_id = h.trace_id
	return true
}

// Clear the active trace stack without recording a span (counterpart to
// resume_root after a stream pump finishes).
suspend_root :: proc() {
	tl_depth = 0
	tl_trace_id = 0
}

// Finish a previously detached root span without touching the thread stack.
finish_detached :: proc(h: Span_Handle, status: u16 = 0, failed: bool = false) {
	if !h.valid do return
	end_tick := time.tick_now()
	dur_ns := i64(time.duration_nanoseconds(time.tick_diff(h.start_tick, end_tick)))
	if dur_ns < 0 do dur_ns = 0
	record_event(h, dur_ns, 0, status, failed)
}

current_trace_id :: proc() -> u64 {
	if tl_depth > 0 do return tl_stack[tl_depth - 1].trace_id
	return tl_trace_id
}

current_span_id :: proc() -> u32 {
	if tl_depth > 0 do return tl_stack[tl_depth - 1].span_id
	return 0
}

add_wait_ns :: proc(h: Span_Handle, wait_ns: i64) {
	if !h.valid || wait_ns <= 0 do return
	// Wait is attached when the span ends; reserved for queue/batch instrumentation.
	_ = h
	_ = wait_ns
}

@(private = "file")
hist_percentile_ns :: proc(hist: ^[HIST_BUCKETS]u64, count: u64, pct: f64) -> i64 {
	if count == 0 do return 0
	target := u64(f64(count) * pct)
	if target < 1 do target = 1
	acc: u64 = 0
	for i in 0 ..< HIST_BUCKETS {
		acc += hist[i]
		if acc >= target {
			if i < len(hist_bounds) do return hist_bounds[i]
			return hist_bounds[len(hist_bounds) - 1] * 2
		}
	}
	return hist_bounds[len(hist_bounds) - 1] * 2
}

@(private = "file")
json_escape_str :: proc(b: ^strings.Builder, s: string) {
	for i in 0 ..< len(s) {
		switch s[i] {
		case '"': strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\r': strings.write_string(b, `\r`)
		case '\t': strings.write_string(b, `\t`)
		case: strings.write_byte(b, s[i])
		}
	}
}

// Build a JSON snapshot of the in-memory collector. Includes op dictionary,
// edge aggregates (with p50/p95/p99), recent span ring and totals.
snapshot_json :: proc(max_spans := 1024) -> string {
	b := strings.builder_make()
	sync.mutex_lock(&g_mutex)
	strings.write_string(&b, `{"enabled":`)
	strings.write_string(&b, g_enabled ? "true" : "false")
	strings.write_string(&b, `,"uptime_ms":`)
	up_ms: i64 = 0
	if g_start_tick._nsec != 0 do up_ms = i64(time.duration_nanoseconds(time.tick_diff(g_start_tick, time.tick_now()))) / 1_000_000
	fmt.sbprintf(&b, "%d", up_ms)
	strings.write_string(&b, `,"start_wall_ms":`)
	fmt.sbprintf(&b, "%d", g_start_wall_ms)
	strings.write_string(&b, `,"total_spans":`)
	fmt.sbprintf(&b, "%d", g_total_spans)
	strings.write_string(&b, `,"dropped_spans":`)
	fmt.sbprintf(&b, "%d", g_dropped_spans)
	strings.write_string(&b, `,"ops":{`)
	for i in 0 ..< g_op_count {
		if i > 0 do strings.write_byte(&b, ',')
		strings.write_byte(&b, '"')
		fmt.sbprintf(&b, "%d", i + 1)
		strings.write_string(&b, `":"`)
		json_escape_str(&b, g_ops[i])
		strings.write_byte(&b, '"')
	}
	strings.write_string(&b, `},"edges":[`)
	for i in 0 ..< g_edge_count {
		if i > 0 do strings.write_byte(&b, ',')
		e := &g_edges[i]
		strings.write_string(&b, `{"parent_op":`)
		fmt.sbprintf(&b, "%d", e.parent_op)
		strings.write_string(&b, `,"op":`)
		fmt.sbprintf(&b, "%d", e.op)
		strings.write_string(&b, `,"count":`)
		fmt.sbprintf(&b, "%d", e.count)
		strings.write_string(&b, `,"errors":`)
		fmt.sbprintf(&b, "%d", e.errors)
		strings.write_string(&b, `,"total_ns":`)
		fmt.sbprintf(&b, "%d", e.total_ns)
		strings.write_string(&b, `,"max_ns":`)
		fmt.sbprintf(&b, "%d", e.max_ns)
		strings.write_string(&b, `,"wait_ns":`)
		fmt.sbprintf(&b, "%d", e.wait_ns)
		strings.write_string(&b, `,"p50_ns":`)
		fmt.sbprintf(&b, "%d", hist_percentile_ns(&e.hist, e.count, 0.50))
		strings.write_string(&b, `,"p95_ns":`)
		fmt.sbprintf(&b, "%d", hist_percentile_ns(&e.hist, e.count, 0.95))
		strings.write_string(&b, `,"p99_ns":`)
		fmt.sbprintf(&b, "%d", hist_percentile_ns(&e.hist, e.count, 0.99))
		strings.write_string(&b, `,"hist":[`)
		for h in 0 ..< HIST_BUCKETS {
			if h > 0 do strings.write_byte(&b, ',')
			fmt.sbprintf(&b, "%d", e.hist[h])
		}
		strings.write_string(&b, `]}`)
	}
	strings.write_string(&b, `],"spans":[`)
	total := g_span_write
	limit := u64(max_spans)
	if limit <= 0 do limit = 1024
	start := total > limit ? total - limit : 0
	first := true
	for seq in start ..< total {
		ev := g_spans[seq % MAX_SPANS]
		if !first do strings.write_byte(&b, ',')
		first = false
		// trace_id is hex string so JS never loses 64-bit precision.
		strings.write_string(&b, `{"trace":"`)
		fmt.sbprintf(&b, "%016x", ev.trace_id)
		strings.write_string(&b, `","span":`)
		fmt.sbprintf(&b, "%d", ev.span_id)
		strings.write_string(&b, `,"parent":`)
		fmt.sbprintf(&b, "%d", ev.parent_id)
		strings.write_string(&b, `,"op":`)
		fmt.sbprintf(&b, "%d", ev.op)
		strings.write_string(&b, `,"parent_op":`)
		fmt.sbprintf(&b, "%d", ev.parent_op)
		if ev.origin_len > 0 {
			strings.write_string(&b, `,"origin":"`)
			json_escape_str(&b, string(ev.origin_buf[:int(ev.origin_len)]))
			strings.write_byte(&b, '"')
		}
		if ev.context_len > 0 {
			strings.write_string(&b, `,"context":"`)
			json_escape_str(&b, string(ev.context_buf[:int(ev.context_len)]))
			strings.write_byte(&b, '"')
		}
		strings.write_string(&b, `,"status":`)
		fmt.sbprintf(&b, "%d", ev.status)
		strings.write_string(&b, `,"error":`)
		strings.write_string(&b, (ev.flags & 1) != 0 ? "true" : "false")
		strings.write_string(&b, `,"start_ns":`)
		fmt.sbprintf(&b, "%d", ev.start_ns)
		strings.write_string(&b, `,"dur_ns":`)
		fmt.sbprintf(&b, "%d", ev.dur_ns)
		strings.write_string(&b, `,"wait_ns":`)
		fmt.sbprintf(&b, "%d", ev.wait_ns)
		strings.write_byte(&b, '}')
	}
	strings.write_string(&b, `]}`)
	sync.mutex_unlock(&g_mutex)
	return strings.to_string(b)
}
