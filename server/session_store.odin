// Stateful in-memory sessions: opaque random session IDs stored in a map.
// Complements stateless signed session tokens with server-side revocation.
package server

import "base:runtime"
import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

Session_Record :: struct {
	value:      string,
	expires_at: i64,
}

Session_Store :: struct {
	entries:           map[string]Session_Record,
	allocator:         runtime.Allocator,
	file_path:         string, // optional persistence file
	last_prune:        i64,
	prune_interval:    i64, // seconds; default 60
}

// Optional process-wide server-side backend (for example a SQLite table in an
// application). When installed, session_store_set/get/revoke/prune route to it
// instead of the in-memory/TSV store.
Session_Backend :: struct {
	ctx:    rawptr,
	put:    proc(ctx: rawptr, id, value: string, expires_at: i64) -> bool,
	get:    proc(ctx: rawptr, id: string, now: i64, allocator: runtime.Allocator) -> (string, bool),
	revoke: proc(ctx: rawptr, id: string) -> bool,
	prune:  proc(ctx: rawptr, now: i64),
}

@(private = "file")
_custom_backend: Session_Backend
@(private = "file")
_custom_backend_active: bool
@(private = "file")
_custom_last_prune: i64

session_store_set_backend :: proc(backend: Session_Backend) {
	_custom_backend = backend
	_custom_backend_active = backend.put != nil && backend.get != nil && backend.revoke != nil
	_custom_last_prune = time.time_to_unix(time.now())
}

session_store_clear_backend :: proc() {
	_custom_backend = {}
	_custom_backend_active = false
}

session_store_backend_active :: proc() -> bool {
	return _custom_backend_active
}

@(private = "file")
_backend_maybe_prune :: proc() {
	if !_custom_backend_active || _custom_backend.prune == nil do return
	now := time.time_to_unix(time.now())
	if now - _custom_last_prune >= 60 {
		_custom_last_prune = now
		_custom_backend.prune(_custom_backend.ctx, now)
	}
}

session_store_init :: proc(store: ^Session_Store, allocator := context.allocator) {
	if store == nil do return
	store.entries = make(map[string]Session_Record, allocator)
	store.allocator = allocator
	store.last_prune = time.time_to_unix(time.now())
	store.prune_interval = 60
}

@(private = "file")
_write_hex_to_builder :: proc(b: ^strings.Builder, s: string) {
	for i in 0..<len(s) do _write_hex_byte(b, s[i])
}

@(private = "file")
_read_hex_string :: proc(hex: string, allocator: runtime.Allocator) -> (string, bool) {
	if len(hex) % 2 != 0 do return "", false
	out := make([]u8, len(hex) / 2, allocator)
	for i in 0..<len(out) {
		hi := _hex_digit(hex[i * 2])
		lo := _hex_digit(hex[i * 2 + 1])
		if hi < 0 || lo < 0 {
			delete(out, allocator)
			return "", false
		}
		out[i] = u8(hi * 16 + lo)
	}
	return string(out), true
}

// Save all sessions as lines: hex(id) TAB expires_at TAB hex(value).
session_store_save :: proc(store: ^Session_Store) -> bool {
	if store == nil || len(store.file_path) == 0 do return true
	b := strings.builder_make(store.allocator)
	for id, rec in store.entries {
		_write_hex_to_builder(&b, id)
		fmt.sbprintf(&b, "\t%d\t", rec.expires_at)
		_write_hex_to_builder(&b, rec.value)
		strings.write_byte(&b, '\n')
	}
	content := strings.to_string(b)
	err := os.write_entire_file(store.file_path, transmute([]u8)content)
	strings.builder_destroy(&b)
	return err == nil
}

// Load sessions from the configured persistence file (if it exists).
session_store_load :: proc(store: ^Session_Store) {
	if store == nil || len(store.file_path) == 0 do return
	data, err := os.read_entire_file(store.file_path, store.allocator)
	if err != nil do return
	defer delete(data, store.allocator)
	text := string(data)
	start := 0
	now := time.time_to_unix(time.now())
	for i in 0..=len(text) {
		if i == len(text) || text[i] == '\n' {
			line := text[start:i]
			start = i + 1
			if len(line) == 0 do continue
			tab1 := strings.index_byte(line, '\t')
			if tab1 <= 0 do continue
			rest := line[tab1 + 1:]
			tab2 := strings.index_byte(rest, '\t')
			if tab2 <= 0 do continue
			id_hex := line[:tab1]
			expiry_str := rest[:tab2]
			val_hex := rest[tab2 + 1:]
			expiry, exp_ok := _parse_decimal_i64(expiry_str)
			if !exp_ok || expiry < now do continue
			id, id_ok := _read_hex_string(id_hex, store.allocator)
			if !id_ok do continue
			val, val_ok := _read_hex_string(val_hex, store.allocator)
			if !val_ok {
				delete(id, store.allocator)
				continue
			}
			store.entries[id] = Session_Record{value = val, expires_at = expiry}
		}
	}
}

// Initialize with file persistence and load existing sessions.
session_store_init_file :: proc(store: ^Session_Store, path: string, allocator := context.allocator) {
	session_store_init(store, allocator)
	store.file_path = strings.clone(path, allocator)
	session_store_load(store)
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
	if len(store.file_path) > 0 do delete(store.file_path, store.allocator)
	store^ = {}
}

session_store_prune :: proc(store: ^Session_Store) {
	if _custom_backend_active {
		if _custom_backend.prune != nil do _custom_backend.prune(_custom_backend.ctx, time.time_to_unix(time.now()))
		_custom_last_prune = time.time_to_unix(time.now())
		return
	}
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
	if len(expired) > 0 do session_store_save(store)
}

// Create a session; returns the opaque ID owned by the store.
session_store_create :: proc(store: ^Session_Store, value: string, max_age_seconds := 3600) -> string {
	if store == nil && !_custom_backend_active do return ""
	allocator := store != nil ? store.allocator : runtime.heap_allocator()
	id_bytes: [32]u8
	crypto.rand_bytes(id_bytes[:])
	b := strings.builder_make(allocator)
	for i in 0..<len(id_bytes) do _write_hex_byte(&b, id_bytes[i])
	id := strings.to_string(b)
	expiry := time.time_to_unix(time.now()) + i64(max_age_seconds)
	if _custom_backend_active {
		if !_custom_backend.put(_custom_backend.ctx, id, value, expiry) {
			strings.builder_destroy(&b)
			return ""
		}
		_backend_maybe_prune()
		return id
	}
	val := strings.clone(value, store.allocator)
	store.entries[id] = Session_Record{value = val, expires_at = expiry}
	if len(store.entries) > 128 do session_store_prune(store)
	session_store_maybe_prune(store)
	session_store_save(store)
	return id
}

@(private = "file")
session_store_maybe_prune :: proc(store: ^Session_Store) {
	if store == nil do return
	now := time.time_to_unix(time.now())
	interval := store.prune_interval > 0 ? store.prune_interval : 60
	if now - store.last_prune >= interval {
		session_store_prune(store)
		store.last_prune = now
	}
}

session_store_revoke :: proc(store: ^Session_Store, id: string) -> bool {
	if len(id) == 0 do return false
	if _custom_backend_active do return _custom_backend.revoke(_custom_backend.ctx, id)
	if store == nil do return false
	deleted_key, deleted_rec := delete_key(&store.entries, id)
	if len(deleted_key) == 0 do return false
	delete(deleted_key, store.allocator)
	delete(deleted_rec.value, store.allocator)
	session_store_save(store)
	return true
}

session_store_get_value :: proc(
	store: ^Session_Store,
	id: string,
	allocator := context.allocator,
) -> (value: string, ok: bool) {
	if len(id) == 0 do return "", false
	if _custom_backend_active {
		_backend_maybe_prune()
		return _custom_backend.get(_custom_backend.ctx, id, time.time_to_unix(time.now()), allocator)
	}
	if store == nil do return "", false
	session_store_maybe_prune(store)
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
		file_path := _custom_backend_active ? "" : os.get_env("HUGINN_SESSION_FILE", runtime.heap_allocator())
		if len(file_path) > 0 {
			session_store_init_file(&_default_store, file_path, runtime.heap_allocator())
		} else {
			session_store_init(&_default_store, runtime.heap_allocator())
		}
		_default_store.prune_interval = 60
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
