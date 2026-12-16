// Stateful in-memory sessions: opaque random session IDs stored in a map.
// Complements stateless signed session tokens with server-side revocation.
package server

import "base:runtime"
import "core:crypto"
import "core:strings"
import "core:time"

Session_Record :: struct {
	value:      string,
	expires_at: i64,
}

Session_Store :: struct {
	entries:   map[string]Session_Record,
	allocator: runtime.Allocator,
}

session_store_init :: proc(store: ^Session_Store, allocator := context.allocator) {
	if store == nil do return
	store.entries = make(map[string]Session_Record, allocator)
	store.allocator = allocator
}

session_store_destroy :: proc(store: ^Session_Store) {
	if store == nil do return
	keys := make([dynamic]string, store.allocator)
	vals := make([dynamic]string, store.allocator)
	for k, v in store.entries {
		append(&keys, k)
		append(&vals, v.value)
	}
	delete(store.entries)
	for k in keys do delete(k, store.allocator)
	for v in vals do delete(v, store.allocator)
	delete(keys)
	delete(vals)
	store^ = {}
}

session_store_prune :: proc(store: ^Session_Store) {
	if store == nil do return
	now := time.time_to_unix(time.now())
	expired := make([dynamic]string, store.allocator)
	for k, rec in store.entries {
		if rec.expires_at < now do append(&expired, k)
	}
	for k in expired {
		deleted_key, deleted_rec := delete_key(&store.entries, k)
		if len(deleted_key) > 0 {
			delete(deleted_key, store.allocator)
			delete(deleted_rec.value, store.allocator)
		}
	}
	delete(expired)
}

// Create a session; returns the opaque ID owned by the store.
session_store_create :: proc(store: ^Session_Store, value: string, max_age_seconds := 3600) -> string {
	if store == nil do return ""
	id_bytes: [32]u8
	crypto.rand_bytes(id_bytes[:])
	b := strings.builder_make(store.allocator)
	for i in 0..<len(id_bytes) do _write_hex_byte(&b, id_bytes[i])
	id := strings.to_string(b)
	val := strings.clone(value, store.allocator)
	expiry := time.time_to_unix(time.now()) + i64(max_age_seconds)
	store.entries[id] = Session_Record{value = val, expires_at = expiry}
	if len(store.entries) > 128 do session_store_prune(store)
	return id
}

session_store_revoke :: proc(store: ^Session_Store, id: string) -> bool {
	if store == nil || len(id) == 0 do return false
	deleted_key, deleted_rec := delete_key(&store.entries, id)
	if len(deleted_key) == 0 do return false
	delete(deleted_key, store.allocator)
	delete(deleted_rec.value, store.allocator)
	return true
}

session_store_get_value :: proc(
	store: ^Session_Store,
	id: string,
	allocator := context.allocator,
) -> (value: string, ok: bool) {
	if store == nil || len(id) == 0 do return "", false
	rec, found := store.entries[id]
	if !found do return "", false
	if rec.expires_at < time.time_to_unix(time.now()) {
		_ = session_store_revoke(store, id)
		return "", false
	}
	return strings.clone(rec.value, allocator), true
}

// ------------------------------------------------------------------ default -
// Process-wide default store for single-process servers. Not synchronized;
// the native server runs handlers on one thread.

@(private = "file")
_default_store: Session_Store
@(private = "file")
_default_ready: bool

session_store_default :: proc() -> ^Session_Store {
	if !_default_ready {
		session_store_init(&_default_store, runtime.heap_allocator())
		_default_ready = true
	}
	return &_default_store
}

@(private = "file")
_set_session_cookie :: proc(
	res: ^Response,
	name: string,
	id: string,
	max_age_seconds: int,
	options: Cookie_Options,
) {
	opts := options
	if len(opts.path) == 0 do opts.path = "/"
	if opts.max_age == 0 do opts.max_age = max_age_seconds
	set_cookie(res, name, id, opts)
}

// Create a server-side session and set the opaque ID as a cookie.
// Returns the session ID owned by the store.
session_store_set :: proc(
	res: ^Response,
	name: string,
	value: string,
	max_age_seconds := 3600,
	options := Cookie_Options{},
) -> string {
	id := session_store_create(session_store_default(), value, max_age_seconds)
	_set_session_cookie(res, name, id, max_age_seconds, options)
	return id
}

// Rotate an existing session: revoke the incoming cookie's session (if any),
// create a fresh ID/value, and set the new cookie. Use on login/privilege
// changes to prevent session fixation.
session_store_rotate :: proc(
	store: ^Session_Store,
	req: ^Request,
	res: ^Response,
	name: string,
	value: string,
	max_age_seconds := 3600,
	options := Cookie_Options{},
) -> string {
	if req != nil {
		old_id := cookie_get(req, name)
		if len(old_id) > 0 do _ = session_store_revoke(store, old_id)
	}
	id := session_store_create(store, value, max_age_seconds)
	_set_session_cookie(res, name, id, max_age_seconds, options)
	return id
}

session_store_rotate_cookie :: proc(
	req: ^Request,
	res: ^Response,
	name: string,
	value: string,
	max_age_seconds := 3600,
	options := Cookie_Options{},
) -> string {
	return session_store_rotate(session_store_default(), req, res, name, value, max_age_seconds, options)
}

session_store_get :: proc(
	req: ^Request,
	name: string,
	allocator := context.allocator,
) -> (value: string, ok: bool) {
	id := cookie_get(req, name)
	if len(id) == 0 do return "", false
	return session_store_get_value(session_store_default(), id, allocator)
}

session_store_revoke_cookie :: proc(req: ^Request, name: string) -> bool {
	id := cookie_get(req, name)
	if len(id) == 0 do return false
	return session_store_revoke(session_store_default(), id)
}

// Revoke the session server-side and expire the browser cookie.
session_store_logout :: proc(req: ^Request, res: ^Response, name: string, options := Cookie_Options{}) {
	_ = session_store_revoke_cookie(req, name)
	cookie_clear(res, name, options)
}
