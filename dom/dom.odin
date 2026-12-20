// Wasm DOM bridge (js_wasm32).
//
// JS owns the DOM and a handle table; Odin only holds small integer handles
// returned by the dom_* imports. Hydration walks existing SSR nodes via
// first-child / next-sibling instead of creating DOM nodes.
package dom

import "base:runtime"
import hg "../core"

DOM_Node :: u32

foreign import env "env"

@(default_calling_convention="contextless")
foreign env {
	dom_first_child  :: proc(node: u32) -> u32 ---
	dom_next_sibling :: proc(node: u32) -> u32 ---
	dom_find_slot    :: proc(node: u32, name_ptr: [^]u8, name_len: i32) -> u32 ---
	dom_set_text     :: proc(node: u32, ptr: [^]u8, len: i32) ---
	dom_set_html     :: proc(node: u32, ptr: [^]u8, len: i32) ---
	dom_set_attr     :: proc(node: u32, name_ptr: [^]u8, name_len: i32, val_ptr: [^]u8, val_len: i32) ---
	dom_set_value    :: proc(node: u32, ptr: [^]u8, len: i32) ---
	dom_get_value    :: proc(node: u32, out_ptr: [^]u8, out_cap: i32) -> i32 ---
	dom_form_get     :: proc(node: u32, name_ptr: [^]u8, name_len: i32, out_ptr: [^]u8, out_cap: i32) -> i32 ---
	dom_form_checked :: proc(node: u32, name_ptr: [^]u8, name_len: i32) -> i32 ---
	dom_form_serialize :: proc(node: u32, out_ptr: [^]u8, out_cap: i32) -> i32 ---
	dom_set_bool_attr :: proc(node: u32, name_ptr: [^]u8, name_len: i32, on: i32) ---
	dom_get_checked   :: proc(node: u32) -> i32 ---
	dom_set_display  :: proc(node: u32, visible: i32) ---
	dom_create_element :: proc(tag_ptr: [^]u8, tag_len: i32) -> u32 ---
	dom_create_text    :: proc(ptr: [^]u8, len: i32) -> u32 ---
	dom_create_comment :: proc(ptr: [^]u8, len: i32) -> u32 ---
	dom_create_fragment :: proc() -> u32 ---
	dom_find_attr      :: proc(node: u32, name_ptr: [^]u8, name_len: i32, val_ptr: [^]u8, val_len: i32) -> u32 ---
	dom_find_comment   :: proc(node: u32, text_ptr: [^]u8, text_len: i32) -> u32 ---
	dom_branch_clear   :: proc(start: u32, end: u32) -> i32 ---
	dom_branch_capture :: proc(start: u32, end: u32, frag: u32) -> i32 ---
	dom_branch_restore :: proc(start: u32, end: u32, frag: u32) -> i32 ---
	dom_range_set_html  :: proc(start: u32, end: u32, ptr: [^]u8, len: i32) ---
	dom_insert_before   :: proc(ref: u32, child: u32) -> i32 ---
	dom_detach_node     :: proc(node: u32) -> i32 ---
	dom_reorder_between :: proc(start: u32, end: u32, ids: [^]u32, len: i32) -> i32 ---
	dom_append_child   :: proc(parent: u32, child: u32) -> i32 ---
	dom_remove_child   :: proc(parent: u32, child: u32) -> i32 ---
	dom_reorder_children :: proc(parent: u32, ids: [^]u32, len: i32) ---
	dom_clear_children :: proc(parent: u32) ---
	dom_add_event    :: proc(node: u32, ev_ptr: [^]u8, ev_len: i32, callback_id: u32, flags: u32) ---
	dom_dispatch_event :: proc(node: u32, ev_ptr: [^]u8, ev_len: i32, detail_ptr: [^]u8, detail_len: i32) ---
	dom_move_children :: proc(dst: u32, src: u32) -> i32 ---
	dom_hydrate_island :: proc(node: u32) -> i32 ---
	dom_destroy_island :: proc(node: u32) ---
}

Slot_Node :: struct {
	name: string,
	node: DOM_Node,
}

first_child :: proc(node: DOM_Node) -> DOM_Node {
	return DOM_Node(dom_first_child(u32(node)))
}

next_sibling :: proc(node: DOM_Node) -> DOM_Node {
	return DOM_Node(dom_next_sibling(u32(node)))
}

find_slot :: proc(node: DOM_Node, name: string = "") -> DOM_Node {
	if len(name) == 0 do return DOM_Node(dom_find_slot(u32(node), nil, 0))
	return DOM_Node(dom_find_slot(u32(node), raw_data(name), i32(len(name))))
}

create_element :: proc(tag: string) -> DOM_Node {
	return DOM_Node(dom_create_element(raw_data(tag), i32(len(tag))))
}

create_text :: proc(text: string) -> DOM_Node {
	if len(text) == 0 do return DOM_Node(dom_create_text(nil, 0))
	return DOM_Node(dom_create_text(raw_data(text), i32(len(text))))
}

create_comment :: proc(text: string) -> DOM_Node {
	if len(text) == 0 do return DOM_Node(dom_create_comment(nil, 0))
	return DOM_Node(dom_create_comment(raw_data(text), i32(len(text))))
}

create_fragment :: proc() -> DOM_Node {
	return DOM_Node(dom_create_fragment())
}

find_attr :: proc(node: DOM_Node, name: string, value: string) -> DOM_Node {
	if len(name) == 0 do return 0
	vptr := len(value) > 0 ? raw_data(value) : nil
	return DOM_Node(dom_find_attr(u32(node), raw_data(name), i32(len(name)), vptr, i32(len(value))))
}

find_comment :: proc(node: DOM_Node, text: string) -> DOM_Node {
	if len(text) == 0 do return 0
	return DOM_Node(dom_find_comment(u32(node), raw_data(text), i32(len(text))))
}

branch_clear :: proc(start, end: DOM_Node) {
	_ = dom_branch_clear(u32(start), u32(end))
}

branch_capture :: proc(start, end, frag: DOM_Node) {
	_ = dom_branch_capture(u32(start), u32(end), u32(frag))
}

branch_restore :: proc(start, end, frag: DOM_Node) {
	_ = dom_branch_restore(u32(start), u32(end), u32(frag))
}

range_set_html :: proc(start, end: DOM_Node, html: string) {
	if len(html) == 0 {
		dom_range_set_html(u32(start), u32(end), nil, 0)
	} else {
		dom_range_set_html(u32(start), u32(end), raw_data(html), i32(len(html)))
	}
}

insert_before :: proc(ref, child: DOM_Node) -> bool {
	return dom_insert_before(u32(ref), u32(child)) != 0
}

detach :: proc(node: DOM_Node) {
	_ = dom_detach_node(u32(node))
}

reorder_between :: proc(start, end: DOM_Node, ids: []u32) {
	if len(ids) > 0 {
		_ = dom_reorder_between(u32(start), u32(end), raw_data(ids), i32(len(ids)))
		return
	}
	_ = dom_reorder_between(u32(start), u32(end), nil, 0)
}

append_child :: proc(parent, child: DOM_Node) -> bool {
	return dom_append_child(u32(parent), u32(child)) != 0
}

clear_children :: proc(parent: DOM_Node) {
	dom_clear_children(u32(parent))
}

remove_child :: proc(parent, child: DOM_Node) -> bool {
	return dom_remove_child(u32(parent), u32(child)) != 0
}

reorder_children :: proc(parent: DOM_Node, ids: []u32) {
	if len(ids) == 0 {
		dom_reorder_children(u32(parent), nil, 0)
		return
	}
	dom_reorder_children(u32(parent), raw_data(ids), i32(len(ids)))
}

set_display :: proc(node: DOM_Node, visible: bool) {
	dom_set_display(u32(node), visible ? 1 : 0)
}

set_html :: proc(node: DOM_Node, html: string) {
	if len(html) == 0 {
		dom_set_html(u32(node), nil, 0)
	} else {
		dom_set_html(u32(node), raw_data(html), i32(len(html)))
	}
}

set_value :: proc(node: DOM_Node, value: string) {
	if len(value) == 0 {
		dom_set_value(u32(node), nil, 0)
	} else {
		dom_set_value(u32(node), raw_data(value), i32(len(value)))
	}
}

set_bool_attr :: proc(node: DOM_Node, name: string, on: bool) {
	dom_set_bool_attr(u32(node), raw_data(name), i32(len(name)), on ? 1 : 0)
}

is_checked :: proc(node: DOM_Node) -> bool {
	return dom_get_checked(u32(node)) != 0
}

get_value :: proc(node: DOM_Node, buf: []u8) -> string {
	if len(buf) == 0 do return ""
	n := dom_get_value(u32(node), raw_data(buf), i32(len(buf)))
	if n <= 0 do return ""
	if int(n) > len(buf) do n = i32(len(buf))
	return string(buf[:int(n)])
}

get_form_value :: proc(node: DOM_Node, name: string, buf: []u8) -> string {
	if len(buf) == 0 || len(name) == 0 do return ""
	n := dom_form_get(u32(node), raw_data(name), i32(len(name)), raw_data(buf), i32(len(buf)))
	if n <= 0 do return ""
	if int(n) > len(buf) do n = i32(len(buf))
	return string(buf[:int(n)])
}

get_form_checked :: proc(node: DOM_Node, name: string) -> bool {
	if len(name) == 0 do return false
	return dom_form_checked(u32(node), raw_data(name), i32(len(name))) != 0
}

get_form_serialized :: proc(node: DOM_Node, buf: []u8) -> string {
	if len(buf) == 0 do return ""
	n := dom_form_serialize(u32(node), raw_data(buf), i32(len(buf)))
	if n <= 0 do return ""
	if int(n) > len(buf) do n = i32(len(buf))
	return string(buf[:int(n)])
}

set_attr :: proc(node: DOM_Node, name: string, value: string) {
	dom_set_attr(
		u32(node),
		raw_data(name), i32(len(name)),
		raw_data(value), i32(len(value)),
	)
}

set_text :: proc(node: DOM_Node, text: string) {
	if len(text) == 0 {
		dom_set_text(u32(node), nil, 0)
	} else {
		dom_set_text(u32(node), raw_data(text), i32(len(text)))
	}
}

// ----------------------------------------------------------------- events -

Event_Callback :: #type proc(user_data: rawptr)

Event_Entry :: struct {
	cb:     Event_Callback,
	user:   rawptr,
	active: bool,
	gen:    u16,
}

MAX_EVENTS :: 256

@(private="file")
event_table: [MAX_EVENTS + 1]Event_Entry
@(private="file")
g_context_user_ptr: rawptr

set_event_context :: proc(user_ptr: rawptr) {
	g_context_user_ptr = user_ptr
}

release_event_hook :: proc(ptr: rawptr) {
	id := u32(uintptr(ptr))
	slot := id & 0xFFFF
	gen := u16(id >> 16)
	if slot == 0 || slot > MAX_EVENTS do return
	if event_table[slot].gen == gen {
		event_table[slot].active = false
	}
}

// Register an event listener. Returns a callback id (0 on table full).
// The id packs slot:16 | generation:16 so a stale listener on a detached DOM
// node can never hit a recycled event slot.
on_event :: proc(
	node: DOM_Node,
	event: string,
	cb: Event_Callback,
	user_data: rawptr = nil,
	prevent := false,
	stop := false,
) -> u32 {
	if cb == nil || len(event) == 0 do return 0
	slot := u32(0)
	for i in 1..=MAX_EVENTS {
		if !event_table[i].active {
			slot = u32(i)
			break
		}
	}
	if slot == 0 do return 0
	next_gen := u16(event_table[slot].gen + 1)
	if next_gen == 0 do next_gen = 1
	event_table[slot] = Event_Entry{cb = cb, user = user_data, active = true, gen = next_gen}
	id := (u32(next_gen) << 16) | slot
	if context.user_ptr != nil {
		env := hg.get_env()
		if env.current_scope != nil {
			hg.on_cleanup(env.current_scope, release_event_hook, rawptr(uintptr(id)))
		}
	}
	flags := u32(0)
	if prevent do flags |= 1
	if stop do flags |= 2
	dom_add_event(u32(node), raw_data(event), i32(len(event)), id, flags)
	return id
}

// Called from JS when an event fires. Restores the app's implicit context
// before invoking the registered Odin callback.
g_event_detail_ptr: [^]u8
g_event_detail_len: i32

@(export)
huginn_event_detail :: proc(ptr: [^]u8, len: i32) {
	g_event_detail_ptr = ptr
	g_event_detail_len = len
}

event_detail :: proc() -> string {
	if g_event_detail_ptr == nil || g_event_detail_len <= 0 do return ""
	return string(g_event_detail_ptr[:g_event_detail_len])
}

@(export)
huginn_event :: proc(id: u32) {
	context = runtime.default_context()
	context.user_ptr = g_context_user_ptr
	slot := id & 0xFFFF
	gen := u16(id >> 16)
	if slot == 0 || slot > MAX_EVENTS do return
	e := event_table[slot]
	if e.active && e.gen == gen && e.cb != nil {
		e.cb(e.user)
	}
}

// Walk to the Nth child (0-based) using first-child/next-sibling only.
child_at :: proc(parent: DOM_Node, index: int) -> DOM_Node {
	node := first_child(parent)
	i := 0
	for i < index && node != 0 {
		node = next_sibling(node)
		i += 1
	}
	return node
}

dispatch_event :: proc(node: DOM_Node, event: string, detail: string = "") {
	name_ptr := raw_data(event)
	detail_ptr := raw_data(detail)
	dom_dispatch_event(u32(node), name_ptr, i32(len(event)), detail_ptr, i32(len(detail)))
}

move_children :: proc(dst, src: DOM_Node) {
	_ = dom_move_children(u32(dst), u32(src))
}

hydrate_island :: proc(node: DOM_Node) -> bool {
	return dom_hydrate_island(u32(node)) != 0
}

destroy_island :: proc(node: DOM_Node) {
	dom_destroy_island(u32(node))
}
