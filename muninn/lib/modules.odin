// Story extension modules: story-level attachments (e.g. a sidebar review
// radar) and structured content-model blocks share the same registry/contract.
// Instances are stored in `story_modules` and snapshotted per revision.
#+build !js
package app

import "core:crypto"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:time"
import ext "../ext"

MODULE_DATA_MAX :: 64 * 1024

Module_Instance :: struct {
	id:             string,
	story_id:       i64,
	host:           string,
	module_type:    string,
	schema_version: int,
	placement:      string,
	position:       int,
	data_json:      string,
	disabled:       bool,
	created_at:     i64,
	updated_at:     i64,
}

@(private = "file")
module_new_id :: proc() -> string {
	rnd: [12]u8
	crypto.rand_bytes(rnd[:])
	return hex_encode(rnd[:])
}

@(private = "file")
module_instance_from_row :: proc(stmt: ^SQLite3_Stmt) -> Module_Instance {
	return Module_Instance{
		id = stmt_col_text(stmt, 0),
		story_id = sqlite3_column_int64(stmt, 1),
		host = stmt_col_text(stmt, 2),
		module_type = stmt_col_text(stmt, 3),
		schema_version = int(sqlite3_column_int64(stmt, 4)),
		placement = stmt_col_text(stmt, 5),
		position = int(sqlite3_column_int64(stmt, 6)),
		data_json = stmt_col_text(stmt, 7),
		created_at = sqlite3_column_int64(stmt, 8),
		updated_at = sqlite3_column_int64(stmt, 9),
		disabled = sqlite3_column_int64(stmt, 10) != 0,
	}
}

MODULE_SELECT :: "SELECT id, story_id, host, module_type, schema_version, placement, position, data_json, created_at, updated_at, disabled FROM story_modules "

list_story_modules :: proc(story_id: i64, host_filter := "", placement_filter := "") -> []Module_Instance {
	out := make([dynamic]Module_Instance, 0, 8)
	if story_id <= 0 || !db_ensure() do return out[:]
	sql := strings.concatenate([]string{MODULE_SELECT, "WHERE story_id = ?1 ORDER BY host ASC, placement ASC, position ASC, created_at ASC, id ASC"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	for sqlite3_step(stmt) == SQLITE_ROW {
		inst := module_instance_from_row(stmt)
		if len(host_filter) > 0 && inst.host != host_filter do continue
		if len(placement_filter) > 0 && inst.placement != placement_filter do continue
		append(&out, inst)
	}
	return out[:]
}

story_module_find :: proc(story_id: i64, module_id: string, host_filter := "") -> (Module_Instance, bool) {
	if story_id <= 0 || len(module_id) == 0 || !db_ensure() do return {}, false
	sql := strings.concatenate([]string{MODULE_SELECT, "WHERE id = ?1 AND story_id = ?2"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, module_id)
	_ = sqlite3_bind_int64(stmt, 2, story_id)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	inst := module_instance_from_row(stmt)
	if len(host_filter) > 0 && inst.host != host_filter do return {}, false
	return inst, true
}

story_module_find_by_type :: proc(story_id: i64, module_type: string, host_filter := "") -> (Module_Instance, bool) {
	if story_id <= 0 || len(module_type) == 0 || !db_ensure() do return {}, false
	sql := strings.concatenate([]string{MODULE_SELECT, "WHERE story_id = ?1 AND module_type = ?2"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, story_id)
	stmt_bind_text(stmt, 2, module_type)
	for sqlite3_step(stmt) == SQLITE_ROW {
		inst := module_instance_from_row(stmt)
		if len(host_filter) > 0 && inst.host != host_filter do continue
		return inst, true
	}
	return {}, false
}

@(private = "file")
module_valid_json :: proc(raw: string) -> bool {
	trimmed := strings.trim_space(raw)
	if len(trimmed) == 0 do return false
	v, err := json.parse_string(trimmed, .JSON, true, context.temp_allocator)
	if err != nil do return false
	_, is_obj := v.(json.Object)
	_, is_arr := v.(json.Array)
	return is_obj || is_arr
}

save_story_module :: proc(
	actor_id, story_id: i64,
	module_id, host_in, module_type, placement_in, data_json_in: string,
	schema_version_in: int,
	position_in: int,
	disabled := false,
) -> (string, string) {
	if actor_id <= 0 do return "", "Not signed in."
	if story_id <= 0 do return "", "Story not found."
	if !can_edit_story(actor_id, story_id) do return "", "You can only edit your own stories."
	def, found := ext.find_module(module_type)
	if !found do return "", fmt.tprintf("Unknown module type: %s", module_type)

	host := strings.trim_space(host_in)
	if len(host) == 0 do host = ext.Module_Host_Attachment
	if host != ext.Module_Host_Attachment && host != ext.Module_Host_Content do return "", "Invalid module host."
	if !ext.module_allows_host(def, host) do return "", fmt.tprintf("Module %s cannot be used as %s.", module_type, host)

	placement := strings.trim_space(placement_in)
	if host == ext.Module_Host_Content {
		placement = ext.Placement_Content
	} else if len(placement) == 0 {
		placement = ext.Placement_Sidebar
	}
	if !ext.module_allows_placement(def, placement) do return "", fmt.tprintf("Module %s does not allow placement %s.", module_type, placement)

	data_json := strings.trim_space(data_json_in)
	if len(data_json) == 0 do data_json = "{}"
	if len(data_json) > MODULE_DATA_MAX do return "", "Module data is too large."
	if !module_valid_json(data_json) do return "", "Module data must be a JSON object or array."

	version := schema_version_in
	if version <= 0 do version = 1
	if version > def.schema_version do return "", "Module schema version is newer than this build supports."
	if version < def.schema_version {
		if def.migrate == nil do return "", fmt.tprintf("Module %s schema v%d requires migration support.", module_type, version)
		migrated := def.migrate(version, data_json)
		if len(migrated) == 0 do return "", "Module data migration failed."
		data_json = strings.trim_space(migrated)
		if !module_valid_json(data_json) do return "", "Module data migration produced invalid JSON."
		version = def.schema_version
	}
	if def.validate != nil {
		if verr := def.validate(data_json); len(verr) > 0 do return "", verr
	}

	id := strings.trim_space(module_id)
	existing: Module_Instance
	exists := false
	if len(id) > 0 {
		if old, oid := story_module_find(story_id, id); oid {
			existing = old
			exists = true
		} else if other, oid2 := story_module_find_any(id); oid2 {
			_ = other
			return "", "Module id is already used by another story."
		}
	} else {
		id = module_new_id()
	}
	if def.cardinality == .Single {
		for m in list_story_modules(story_id, host) {
			if m.module_type == module_type && m.id != id do return "", fmt.tprintf("Only one %s module is allowed per story.", module_type)
		}
	}
	now := time.time_to_unix(time.now())
	position := position_in
	if position < 0 do position = 0
	if exists {
		up := db_prepare("UPDATE story_modules SET host = ?1, module_type = ?2, schema_version = ?3, placement = ?4, position = ?5, data_json = ?6, updated_at = ?7, disabled = ?8 WHERE id = ?9 AND story_id = ?10")
		if up == nil do return "", "Database error."
		defer _ = sqlite3_finalize(up)
		stmt_bind_text(up, 1, host)
		stmt_bind_text(up, 2, module_type)
		_ = sqlite3_bind_int64(up, 3, i64(version))
		stmt_bind_text(up, 4, placement)
		_ = sqlite3_bind_int64(up, 5, i64(position))
		stmt_bind_text(up, 6, data_json)
		_ = sqlite3_bind_int64(up, 7, now)
		_ = sqlite3_bind_int64(up, 8, disabled ? 1 : 0)
		stmt_bind_text(up, 9, id)
		_ = sqlite3_bind_int64(up, 10, story_id)
		if sqlite3_step(up) != SQLITE_DONE do return "", "Could not save module."
		_ = existing
	} else {
		ins := db_prepare("INSERT INTO story_modules (id, story_id, host, module_type, schema_version, placement, position, data_json, created_at, updated_at, disabled) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?9, ?10)")
		if ins == nil do return "", "Database error."
		defer _ = sqlite3_finalize(ins)
		stmt_bind_text(ins, 1, id)
		_ = sqlite3_bind_int64(ins, 2, story_id)
		stmt_bind_text(ins, 3, host)
		stmt_bind_text(ins, 4, module_type)
		_ = sqlite3_bind_int64(ins, 5, i64(version))
		stmt_bind_text(ins, 6, placement)
		_ = sqlite3_bind_int64(ins, 7, i64(position))
		stmt_bind_text(ins, 8, data_json)
		_ = sqlite3_bind_int64(ins, 9, now)
		_ = sqlite3_bind_int64(ins, 10, disabled ? 1 : 0)
		if sqlite3_step(ins) != SQLITE_DONE do return "", "Could not save module."
	}
	if def.on_saved != nil do def.on_saved(story_id, id, module_type, data_json)
	return id, ""
}

@(private = "file")
story_module_find_any :: proc(module_id: string) -> (Module_Instance, bool) {
	if len(module_id) == 0 || !db_ensure() do return {}, false
	sql := strings.concatenate([]string{MODULE_SELECT, "WHERE id = ?1"}, context.allocator)
	stmt := db_prepare(sql)
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, module_id)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	return module_instance_from_row(stmt), true
}

set_story_module_disabled :: proc(actor_id, story_id: i64, module_id: string, disabled: bool) -> string {
	if actor_id <= 0 do return "Not signed in."
	if story_id <= 0 || len(module_id) == 0 do return "Module not found."
	if !can_edit_story(actor_id, story_id) do return "You can only edit your own stories."
	stmt := db_prepare("UPDATE story_modules SET disabled = ?1, updated_at = ?2 WHERE id = ?3 AND story_id = ?4")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, disabled ? 1 : 0)
	_ = sqlite3_bind_int64(stmt, 2, now_unix())
	stmt_bind_text(stmt, 3, module_id)
	_ = sqlite3_bind_int64(stmt, 4, story_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not update module."
	return ""
}

delete_story_module :: proc(actor_id, story_id: i64, module_id: string) -> string {
	if actor_id <= 0 do return "Not signed in."
	if story_id <= 0 || len(module_id) == 0 do return "Module not found."
	if !can_edit_story(actor_id, story_id) do return "You can only edit your own stories."
	stmt := db_prepare("DELETE FROM story_modules WHERE id = ?1 AND story_id = ?2")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, module_id)
	_ = sqlite3_bind_int64(stmt, 2, story_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not delete module."
	return ""
}

story_module_render_html :: proc(inst: Module_Instance, story_title := "") -> string {
	if inst.disabled do return ""
	def, found := ext.find_module(inst.module_type)
	if !found do return ""
	renderer := def.render
	if ov, ok := ext.find_module_renderer(inst.module_type); ok do renderer = ov
	if renderer == nil do return ""
	ctx := ext.Render_Context{
		story_id = inst.story_id,
		story_title = story_title,
		module_id = inst.id,
		module_type = inst.module_type,
		host = inst.host,
		placement = inst.placement,
	}
	result := renderer(&ctx, inst.data_json)
	return result.html
}

render_story_attachment_modules :: proc(story_id: i64, placement: string, story_title := "") -> string {
	out := strings.builder_make()
	for inst in list_story_modules(story_id, ext.Module_Host_Attachment, placement) {
		html := story_module_render_html(inst, story_title)
		if len(html) > 0 do strings.write_string(&out, html)
	}
	return strings.to_string(out)
}

has_story_attachment_modules :: proc(story_id: i64, placement: string) -> bool {
	for m in list_story_modules(story_id, ext.Module_Host_Attachment, placement) {
		if !m.disabled do return true
	}
	return false
}

// Snapshot signature used by revision dedupe so module-only changes still
// create a revision entry.
story_modules_signature :: proc(story_id: i64) -> string {
	b := strings.builder_make()
	for m in list_story_modules(story_id) {
		strings.write_string(&b, m.id)
		strings.write_byte(&b, '|')
		strings.write_string(&b, m.host)
		strings.write_byte(&b, '|')
		strings.write_string(&b, m.module_type)
		strings.write_byte(&b, '|')
		strings.write_string(&b, fmt.tprintf("%d", m.schema_version))
		strings.write_byte(&b, '|')
		strings.write_string(&b, m.placement)
		strings.write_byte(&b, '|')
		strings.write_string(&b, fmt.tprintf("%d", m.position))
		strings.write_byte(&b, '|')
		strings.write_string(&b, m.data_json)
		strings.write_byte(&b, '|')
		strings.write_byte(&b, m.disabled ? '1' : '0')
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

revision_modules_signature :: proc(revision_id: i64) -> string {
	b := strings.builder_make()
	stmt := db_prepare("SELECT module_id, host, module_type, schema_version, placement, position, data_json, disabled FROM story_revision_modules WHERE revision_id = ?1 ORDER BY module_id ASC")
	if stmt != nil {
		defer _ = sqlite3_finalize(stmt)
		_ = sqlite3_bind_int64(stmt, 1, revision_id)
		for sqlite3_step(stmt) == SQLITE_ROW {
			strings.write_string(&b, stmt_col_text(stmt, 0))
			strings.write_byte(&b, '|')
			strings.write_string(&b, stmt_col_text(stmt, 1))
			strings.write_byte(&b, '|')
			strings.write_string(&b, stmt_col_text(stmt, 2))
			strings.write_byte(&b, '|')
			strings.write_string(&b, stmt_col_text(stmt, 3))
			strings.write_byte(&b, '|')
			strings.write_string(&b, stmt_col_text(stmt, 4))
			strings.write_byte(&b, '|')
			strings.write_string(&b, stmt_col_text(stmt, 5))
			strings.write_byte(&b, '|')
			strings.write_string(&b, stmt_col_text(stmt, 6))
			strings.write_byte(&b, '|')
			strings.write_string(&b, stmt_col_text(stmt, 7))
			strings.write_byte(&b, '\n')
		}
	}
	return strings.to_string(b)
}

snapshot_story_modules_to_revision :: proc(story_id, revision_id: i64) {
	if story_id <= 0 || revision_id <= 0 || !db_ensure() do return
	clear := db_prepare("DELETE FROM story_revision_modules WHERE revision_id = ?1")
	if clear != nil {
		_ = sqlite3_bind_int64(clear, 1, revision_id)
		_ = sqlite3_step(clear)
		_ = sqlite3_finalize(clear)
	}
	for m in list_story_modules(story_id) {
		ins := db_prepare("INSERT OR REPLACE INTO story_revision_modules (revision_id, module_id, host, module_type, schema_version, placement, position, data_json, disabled) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)")
		if ins == nil do continue
		_ = sqlite3_bind_int64(ins, 1, revision_id)
		stmt_bind_text(ins, 2, m.id)
		stmt_bind_text(ins, 3, m.host)
		stmt_bind_text(ins, 4, m.module_type)
		_ = sqlite3_bind_int64(ins, 5, i64(m.schema_version))
		stmt_bind_text(ins, 6, m.placement)
		_ = sqlite3_bind_int64(ins, 7, i64(m.position))
		stmt_bind_text(ins, 8, m.data_json)
		_ = sqlite3_bind_int64(ins, 9, m.disabled ? 1 : 0)
		_ = sqlite3_step(ins)
		_ = sqlite3_finalize(ins)
	}
}

restore_story_modules_from_revision :: proc(story_id, revision_id: i64) {
	if story_id <= 0 || revision_id <= 0 || !db_ensure() do return
	del := db_prepare("DELETE FROM story_modules WHERE story_id = ?1")
	if del != nil {
		_ = sqlite3_bind_int64(del, 1, story_id)
		_ = sqlite3_step(del)
		_ = sqlite3_finalize(del)
	}
	sel := db_prepare("SELECT module_id, host, module_type, schema_version, placement, position, data_json, disabled FROM story_revision_modules WHERE revision_id = ?1 ORDER BY module_id ASC")
	if sel == nil do return
	_ = sqlite3_bind_int64(sel, 1, revision_id)
	now := now_unix()
	for sqlite3_step(sel) == SQLITE_ROW {
		ins := db_prepare("INSERT OR REPLACE INTO story_modules (id, story_id, host, module_type, schema_version, placement, position, data_json, created_at, updated_at, disabled) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?9, ?10)")
		if ins == nil do continue
		stmt_bind_text(ins, 1, stmt_col_text(sel, 0))
		_ = sqlite3_bind_int64(ins, 2, story_id)
		stmt_bind_text(ins, 3, stmt_col_text(sel, 1))
		stmt_bind_text(ins, 4, stmt_col_text(sel, 2))
		_ = sqlite3_bind_int64(ins, 5, sqlite3_column_int64(sel, 3))
		stmt_bind_text(ins, 6, stmt_col_text(sel, 4))
		_ = sqlite3_bind_int64(ins, 7, sqlite3_column_int64(sel, 5))
		stmt_bind_text(ins, 8, stmt_col_text(sel, 6))
		_ = sqlite3_bind_int64(ins, 9, now)
		_ = sqlite3_bind_int64(ins, 10, sqlite3_column_int64(sel, 7))
		_ = sqlite3_step(ins)
		_ = sqlite3_finalize(ins)
	}
	_ = sqlite3_finalize(sel)
}
