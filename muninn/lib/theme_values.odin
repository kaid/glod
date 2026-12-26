#+build !js
package app

import "core:fmt"

// Lightweight Value tree helpers used by theme data adapters and SFC props.
Value_Kind :: enum u8 { Null, String, Bool, Int, List, Object }

Value :: struct {
	kind: Value_Kind,
	str:  string,
	b:    bool,
	i:    i64,
	list: []Value,
	obj:  map[string]Value,
}

Pair :: struct {
	key: string,
	val: Value,
}

v_null :: proc() -> Value { return Value{kind = .Null} }
v_str :: proc(s: string) -> Value { return Value{kind = .String, str = s} }
v_bool :: proc(b: bool) -> Value { return Value{kind = .Bool, b = b} }
v_int :: proc(i: i64) -> Value { return Value{kind = .Int, i = i} }
v_list :: proc(items: []Value) -> Value { return Value{kind = .List, list = items} }
v_obj :: proc(pairs: ..Pair) -> Value {
	m := make(map[string]Value)
	for p in pairs do m[p.key] = p.val
	return Value{kind = .Object, obj = m}
}

obj_put :: proc(o: ^Value, key: string, val: Value) {
	if o == nil || o.kind != .Object do return
	o.obj[key] = val
}

value_truthy :: proc(v: Value) -> bool {
	switch v.kind {
	case .Null: return false
	case .String: return len(v.str) > 0
	case .Bool: return v.b
	case .Int: return v.i != 0
	case .List: return len(v.list) > 0
	case .Object: return len(v.obj) > 0
	}
	return false
}

value_to_string :: proc(v: Value) -> string {
	switch v.kind {
	case .String: return v.str
	case .Bool: return v.b ? "true" : "false"
	case .Int: return fmt.aprintf("%d", v.i)
	case .Null: return ""
	case .List: return ""
	case .Object: return ""
	}
	return ""
}

value_len :: proc(v: Value) -> i64 {
	switch v.kind {
	case .String: return i64(len(v.str))
	case .List: return i64(len(v.list))
	case .Object: return i64(len(v.obj))
	case .Null, .Bool, .Int: return 0
	}
	return 0
}

obj_field :: proc(obj: Value, key: string) -> Value {
	if obj.kind != .Object do return v_null()
	if v, ok := obj.obj[key]; ok do return v
	return v_null()
}

get_value_path :: proc(root: Value, key: string) -> Value {
	return obj_field(root, key)
}
