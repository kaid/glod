#+build !js
package app

import "base:runtime"
import "core:strings"

PRESENCE_TTL :: 60
PRESENCE_LEASE_TTL :: 90
PRESENCE_MAX_ENTRIES :: 512
PRESENCE_MAX_LEASES :: 256
PRESENCE_RATE_LIMIT :: 120
PRESENCE_RATE_WINDOW :: 60

Presence_Rate_Bucket :: struct {
	user_id:      i64,
	window_start: i64,
	count:        int,
}

Presence_Entry :: struct {
	story_id:     i64,
	user_id:      i64,
	username:     string,
	display_name: string,
	avatar:       string,
	tab_id:       string,
	editing:      bool,
	seen_at:      i64,
}

Presence_Lease :: struct {
	story_id:     i64,
	user_id:      i64,
	username:     string,
	display_name: string,
	avatar:       string,
	tab_id:       string,
	seen_at:      i64,
	taken_at:     i64,
}

g_presence_entries: [PRESENCE_MAX_ENTRIES]Presence_Entry
g_presence_entry_count: int
g_presence_leases: [PRESENCE_MAX_LEASES]Presence_Lease
g_presence_lease_count: int
g_presence_rate_buckets: [256]Presence_Rate_Bucket

presence_check_rate :: proc(user_id: i64) -> (allowed: bool, retry_after: int) {
	now := now_unix()
	slot := -1
	for i := 0; i < len(g_presence_rate_buckets); i += 1 {
		b := g_presence_rate_buckets[i]
		if b.user_id == user_id {
			slot = i
			break
		}
		if b.user_id == 0 && slot < 0 {
			slot = i
		}
	}
	if slot < 0 do slot = int(user_id % 256)
	b := &g_presence_rate_buckets[slot]
	if b.user_id != user_id || now - b.window_start >= PRESENCE_RATE_WINDOW {
		b.user_id = user_id
		b.window_start = now
		b.count = 0
	}
	if b.count >= PRESENCE_RATE_LIMIT {
		wait := int(PRESENCE_RATE_WINDOW - (now - b.window_start))
		if wait < 1 do wait = 1
		return false, wait
	}
	b.count += 1
	return true, 0
}

presence_clone :: proc(s: string) -> string {
	return strings.clone(s, runtime.heap_allocator())
}

presence_free_entry :: proc(e: Presence_Entry) {
	delete(e.username, runtime.heap_allocator())
	delete(e.display_name, runtime.heap_allocator())
	delete(e.avatar, runtime.heap_allocator())
	delete(e.tab_id, runtime.heap_allocator())
}

presence_free_lease :: proc(l: Presence_Lease) {
	delete(l.username, runtime.heap_allocator())
	delete(l.display_name, runtime.heap_allocator())
	delete(l.avatar, runtime.heap_allocator())
	delete(l.tab_id, runtime.heap_allocator())
}

presence_remove_entry_at :: proc(i: int) {
	presence_free_entry(g_presence_entries[i])
	for j := i; j < g_presence_entry_count - 1; j += 1 {
		g_presence_entries[j] = g_presence_entries[j + 1]
	}
	g_presence_entry_count -= 1
}

presence_remove_lease_at :: proc(i: int) {
	presence_free_lease(g_presence_leases[i])
	for j := i; j < g_presence_lease_count - 1; j += 1 {
		g_presence_leases[j] = g_presence_leases[j + 1]
	}
	g_presence_lease_count -= 1
}

presence_cleanup :: proc() {
	now := now_unix()
	for i := g_presence_entry_count - 1; i >= 0; i -= 1 {
		if now - g_presence_entries[i].seen_at > PRESENCE_TTL {
			presence_remove_entry_at(i)
		}
	}
	for i := g_presence_lease_count - 1; i >= 0; i -= 1 {
		if now - g_presence_leases[i].seen_at > PRESENCE_LEASE_TTL {
			presence_remove_lease_at(i)
		}
	}
}

presence_touch :: proc(user: User, story_id: i64, tab_id: string, editing: bool) {
	if story_id <= 0 || user.id <= 0 do return
	tid := tab_id
	if len(tid) == 0 do tid = "default"
	presence_cleanup()
	now := now_unix()
	for i := 0; i < g_presence_entry_count; i += 1 {
		e := &g_presence_entries[i]
		if e.story_id == story_id && e.user_id == user.id && e.tab_id == tid {
			e.editing = editing
			e.seen_at = now
			if e.display_name != user.display_name {
				delete(e.display_name, runtime.heap_allocator())
				e.display_name = presence_clone(user.display_name)
			}
			if e.avatar != user.avatar {
				delete(e.avatar, runtime.heap_allocator())
				e.avatar = presence_clone(user.avatar)
			}
			return
		}
	}
	if g_presence_entry_count >= PRESENCE_MAX_ENTRIES {
		// Drop the oldest entry to keep memory bounded.
		oldest := 0
		for i in 1 ..< g_presence_entry_count {
			if g_presence_entries[i].seen_at < g_presence_entries[oldest].seen_at do oldest = i
		}
		presence_remove_entry_at(oldest)
	}
	g_presence_entries[g_presence_entry_count] = Presence_Entry{
		story_id = story_id,
		user_id = user.id,
		username = presence_clone(user.username),
		display_name = presence_clone(user.display_name),
		avatar = presence_clone(user.avatar),
		tab_id = presence_clone(tid),
		editing = editing,
		seen_at = now,
	}
	g_presence_entry_count += 1
}

presence_release_lease :: proc(story_id, user_id: i64, tab_id: string) {
	for i := g_presence_lease_count - 1; i >= 0; i -= 1 {
		l := g_presence_leases[i]
		if l.story_id == story_id && l.user_id == user_id && l.tab_id == tab_id {
			presence_remove_lease_at(i)
		}
	}
}

presence_leave :: proc(story_id, user_id: i64, tab_id: string) {
	for i := g_presence_entry_count - 1; i >= 0; i -= 1 {
		e := g_presence_entries[i]
		if e.story_id == story_id && e.user_id == user_id && e.tab_id == tab_id {
			presence_remove_entry_at(i)
		}
	}
	presence_release_lease(story_id, user_id, tab_id)
}

presence_acquire_lease :: proc(user: User, story_id: i64, tab_id: string, takeover: bool) {
	if story_id <= 0 || user.id <= 0 do return
	tid := tab_id
	if len(tid) == 0 do tid = "default"
	presence_cleanup()
	now := now_unix()
	for i := 0; i < g_presence_lease_count; i += 1 {
		l := g_presence_leases[i]
		if l.story_id != story_id do continue
		if l.user_id == user.id && l.tab_id == tid {
			g_presence_leases[i].seen_at = now
			return
		}
		if takeover {
			presence_free_lease(l)
			g_presence_leases[i] = Presence_Lease{
				story_id = story_id,
				user_id = user.id,
				username = presence_clone(user.username),
				display_name = presence_clone(user.display_name),
				avatar = presence_clone(user.avatar),
				tab_id = presence_clone(tid),
				seen_at = now,
				taken_at = now,
			}
			return
		}
		return
	}
	if g_presence_lease_count >= PRESENCE_MAX_LEASES do return
	g_presence_leases[g_presence_lease_count] = Presence_Lease{
		story_id = story_id,
		user_id = user.id,
		username = presence_clone(user.username),
		display_name = presence_clone(user.display_name),
		avatar = presence_clone(user.avatar),
		tab_id = presence_clone(tid),
		seen_at = now,
		taken_at = now,
	}
	g_presence_lease_count += 1
}

presence_lease_for :: proc(story_id: i64) -> (Presence_Lease, bool) {
	presence_cleanup()
	for i := 0; i < g_presence_lease_count; i += 1 {
		if g_presence_leases[i].story_id == story_id do return g_presence_leases[i], true
	}
	return {}, false
}


presence_list_json :: proc(story_ids: []i64, viewer_id: i64) -> string {
	presence_cleanup()
	b := strings.builder_make()
	strings.write_string(&b, `{"ok":true,"by_story":{`)
	seen: [PRESENCE_MAX_ENTRIES]i64
	first_story := true
	for sid in story_ids {
		seen_count := 0
		first_user := true
		// Build each story's user list first so empty stories are omitted.
		story_buf := strings.builder_make()
		for i := 0; i < g_presence_entry_count; i += 1 {
			e := g_presence_entries[i]
			if e.story_id != sid || e.user_id == viewer_id do continue
			dup := false
			for j := 0; j < seen_count; j += 1 {
				if seen[j] == e.user_id do dup = true
			}
			if dup do continue
			seen[seen_count] = e.user_id
			seen_count += 1
			if !first_user do strings.write_byte(&story_buf, ',')
			first_user = false
			strings.write_string(&story_buf, `{"id":`)
			strings.write_string(&story_buf, i64_string(e.user_id))
			strings.write_string(&story_buf, `,"username":`)
			presence_write_json_string(&story_buf, e.username)
			strings.write_string(&story_buf, `,"display_name":`)
			presence_write_json_string(&story_buf, e.display_name)
			strings.write_string(&story_buf, `,"initial":`)
			presence_write_json_string(&story_buf, initial_of(e.display_name))
			strings.write_string(&story_buf, `,"avatar":`)
			presence_write_json_string(&story_buf, e.avatar)
			strings.write_string(&story_buf, `,"editing":`)
			strings.write_string(&story_buf, e.editing ? "true" : "false")
			strings.write_string(&story_buf, "}")
		}
		if seen_count > 0 {
			if !first_story do strings.write_byte(&b, ',')
			first_story = false
			strings.write_string(&b, `"`)
			strings.write_string(&b, i64_string(sid))
			strings.write_string(&b, `":[`)
			strings.write_string(&b, strings.to_string(story_buf))
			strings.write_string(&b, "]")
		}
		strings.builder_destroy(&story_buf)
	}
	strings.write_string(&b, `},"server_time":`)
	strings.write_string(&b, i64_string(now_unix()))
	strings.write_string(&b, "}")
	return strings.to_string(b)
}

presence_write_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_string(b, "\"")
	strings.write_string(b, json_escape(s))
	strings.write_string(b, "\"")
}

presence_json :: proc(story_id, viewer_id: i64) -> string {
	presence_cleanup()
	own_editing_tabs := 0
	for i := 0; i < g_presence_entry_count; i += 1 {
		e := g_presence_entries[i]
		if e.story_id == story_id && e.user_id == viewer_id && e.editing do own_editing_tabs += 1
	}
	b := strings.builder_make()
	strings.write_string(&b, `{"ok":true,"active":[`)
	seen: [PRESENCE_MAX_ENTRIES]i64
	seen_count := 0
	first := true
	for i := 0; i < g_presence_entry_count; i += 1 {
		e := g_presence_entries[i]
		if e.story_id != story_id || e.user_id == viewer_id do continue
		dup := false
		for j := 0; j < seen_count; j += 1 {
			if seen[j] == e.user_id do dup = true
		}
		if dup do continue
		seen[seen_count] = e.user_id
		seen_count += 1
		if !first do strings.write_byte(&b, ',')
		first = false
		strings.write_string(&b, `{"id":`)
		strings.write_string(&b, i64_string(e.user_id))
		strings.write_string(&b, `,"username":`)
		presence_write_json_string(&b, e.username)
		strings.write_string(&b, `,"display_name":`)
		presence_write_json_string(&b, e.display_name)
		strings.write_string(&b, `,"initial":`)
		presence_write_json_string(&b, initial_of(e.display_name))
		strings.write_string(&b, `,"avatar":`)
		presence_write_json_string(&b, e.avatar)
		strings.write_string(&b, `,"editing":`)
		strings.write_string(&b, e.editing ? "true" : "false")
		strings.write_string(&b, `,"last_seen":`)
		strings.write_string(&b, i64_string(e.seen_at))
		strings.write_string(&b, "}")
	}
	strings.write_string(&b, `],"lease":`)
	if l, ok := presence_lease_for(story_id); ok {
		strings.write_string(&b, `{"user_id":`)
		strings.write_string(&b, i64_string(l.user_id))
		strings.write_string(&b, `,"username":`)
		presence_write_json_string(&b, l.username)
		strings.write_string(&b, `,"display_name":`)
		presence_write_json_string(&b, l.display_name)
		strings.write_string(&b, `,"initial":`)
		presence_write_json_string(&b, initial_of(l.display_name))
		strings.write_string(&b, `,"avatar":`)
		presence_write_json_string(&b, l.avatar)
		strings.write_string(&b, `,"tab_id":`)
		presence_write_json_string(&b, l.tab_id)
		strings.write_string(&b, `,"mine":`)
		strings.write_string(&b, l.user_id == viewer_id ? "true" : "false")
		strings.write_string(&b, `,"taken_at":`)
		strings.write_string(&b, i64_string(l.taken_at))
		strings.write_string(&b, "}")
	} else {
		strings.write_string(&b, "null")
	}
	strings.write_string(&b, `,"own_editing_tabs":`)
	strings.write_string(&b, i64_string(i64(own_editing_tabs)))
	strings.write_string(&b, `,"server_time":`)
	strings.write_string(&b, i64_string(now_unix()))
	strings.write_string(&b, "}")
	return strings.to_string(b)
}
