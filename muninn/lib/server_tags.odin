#+build !js
package app

import "core:fmt"
import "core:strings"
import telemetry "huginn:telemetry"
import ext "../ext"

list_tags_with_counts :: proc() -> []Tag_Info {
	span := telemetry.begin_child_named("db.tags_with_counts")
	defer telemetry.span_end(span)
	out := make([dynamic]Tag_Info, 0, 8)
	stmt := db_prepare(`SELECT t.name, t.slug, t.description, COUNT(st.story_id) AS cnt
		FROM tags t JOIN story_tags st ON st.tag_id = t.id JOIN stories s ON s.id = st.story_id
		WHERE s.status = 'published' AND s.deleted_at = 0
		GROUP BY t.id ORDER BY cnt DESC, t.name COLLATE NOCASE ASC LIMIT 24`)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Tag_Info{
			name = stmt_col_text(stmt, 0),
			slug = stmt_col_text(stmt, 1),
			description = stmt_col_text(stmt, 2),
			count = int(sqlite3_column_int64(stmt, 3)),
		})
	}
	return out[:]
}

list_public_tags :: proc() -> []Tag_Info {
	span := telemetry.begin_child_named("db.public_tags")
	defer telemetry.span_end(span)
	out := make([dynamic]Tag_Info, 0, 16)
	stmt := db_prepare(`SELECT t.name, t.slug, t.description, COUNT(st.story_id) AS cnt
		FROM tags t JOIN story_tags st ON st.tag_id = t.id JOIN stories s ON s.id = st.story_id
		WHERE s.status = 'published' AND s.deleted_at = 0
		GROUP BY t.id ORDER BY cnt DESC, t.name COLLATE NOCASE ASC`)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Tag_Info{
			name = stmt_col_text(stmt, 0),
			slug = stmt_col_text(stmt, 1),
			description = stmt_col_text(stmt, 2),
			count = int(sqlite3_column_int64(stmt, 3)),
		})
	}
	return out[:]
}

list_admin_tags :: proc(query := "") -> []Admin_Tag {
	out := make([dynamic]Admin_Tag, 0, 16)
	q := strings.trim_space(query)
	stmt := db_prepare(`SELECT t.id, t.name, t.slug, t.description, COUNT(st.story_id) AS cnt
		FROM tags t
		LEFT JOIN story_tags st ON st.tag_id = t.id
		WHERE (?1 = '' OR t.name LIKE ?2 OR t.slug LIKE ?2)
		GROUP BY t.id
		ORDER BY cnt DESC, t.name COLLATE NOCASE ASC, t.id ASC
		LIMIT 200`)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, q)
	pat := fmt.tprintf("%%%s%%", q)
	stmt_bind_text(stmt, 2, pat)
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&out, Admin_Tag{
			id = sqlite3_column_int64(stmt, 0),
			name = stmt_col_text(stmt, 1),
			slug = stmt_col_text(stmt, 2),
			description = stmt_col_text(stmt, 3),
			count = int(sqlite3_column_int64(stmt, 4)),
		})
	}
	return out[:]
}

tag_by_id :: proc(tag_id: i64) -> (Admin_Tag, bool) {
	if tag_id <= 0 do return {}, false
	stmt := db_prepare("SELECT t.id, t.name, t.slug, t.description, COUNT(st.story_id) FROM tags t LEFT JOIN story_tags st ON st.tag_id = t.id WHERE t.id = ?1 GROUP BY t.id")
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, tag_id)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	return Admin_Tag{
		id = sqlite3_column_int64(stmt, 0),
		name = stmt_col_text(stmt, 1),
		slug = stmt_col_text(stmt, 2),
		description = stmt_col_text(stmt, 3),
		count = int(sqlite3_column_int64(stmt, 4)),
	}, true
}

tag_by_slug :: proc(slug: string) -> (Tag_Info, bool) {
	s := strings.trim_space(slug)
	if len(s) == 0 do return {}, false
	stmt := db_prepare("SELECT t.id, t.name, t.slug, t.description FROM tags t WHERE t.slug = ?1 COLLATE NOCASE LIMIT 1")
	if stmt == nil do return {}, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, s)
	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false
	id := sqlite3_column_int64(stmt, 0)
	info := Tag_Info{
		name = stmt_col_text(stmt, 1),
		slug = stmt_col_text(stmt, 2),
		description = stmt_col_text(stmt, 3),
	}
	cstmt := db_prepare("SELECT COUNT(*) FROM story_tags st JOIN stories s ON s.id = st.story_id WHERE st.tag_id = ?1 AND s.status = 'published' AND s.deleted_at = 0")
	if cstmt != nil {
		_ = sqlite3_bind_int64(cstmt, 1, id)
		if sqlite3_step(cstmt) == SQLITE_ROW do info.count = int(sqlite3_column_int64(cstmt, 0))
		_ = sqlite3_finalize(cstmt)
	}
	return info, true
}

set_tag_description :: proc(tag_id, actor_id: i64, description: string) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Only staff can manage tags."
	tag, ok := tag_by_id(tag_id)
	if !ok do return "Tag not found."
	desc := strings.trim_space(description)
	if len(desc) > 240 do return "Tag description is too long (max 240 characters)."
	up := db_prepare("UPDATE tags SET description = ?1 WHERE id = ?2")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, desc)
	_ = sqlite3_bind_int64(up, 2, tag_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not update tag description."
	record_audit(actor_id, "tag_describe", "tag", tag_id, tag.slug)
	return ""
}

rename_tag :: proc(tag_id, actor_id: i64, new_name: string) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Only staff can manage tags."
	tag, ok := tag_by_id(tag_id)
	if !ok do return "Tag not found."
	name, slug := normalize_tag(new_name)
	if len(slug) == 0 do return "Tag name is required."
	conflict := db_prepare("SELECT id FROM tags WHERE slug = ?1 AND id != ?2")
	if conflict != nil {
		stmt_bind_text(conflict, 1, slug)
		_ = sqlite3_bind_int64(conflict, 2, tag_id)
		if sqlite3_step(conflict) == SQLITE_ROW {
			_ = sqlite3_finalize(conflict)
			return "A tag with that URL already exists."
		}
		_ = sqlite3_finalize(conflict)
	}
	up := db_prepare("UPDATE tags SET name = ?1, slug = ?2 WHERE id = ?3")
	if up == nil do return "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, name)
	stmt_bind_text(up, 2, slug)
	_ = sqlite3_bind_int64(up, 3, tag_id)
	if sqlite3_step(up) != SQLITE_DONE do return "Could not rename tag."
	record_audit(actor_id, "tag_rename", "tag", tag_id, strings.concatenate([]string{tag.slug, " -> ", slug}, context.allocator))
	return ""
}

merge_tags :: proc(source_id, target_id, actor_id: i64) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Only staff can manage tags."
	if source_id <= 0 || target_id <= 0 do return "Choose a tag to merge into."
	if source_id == target_id do return "Choose a different target tag."
	source, sok := tag_by_id(source_id)
	if !sok do return "Tag not found."
	target, tok := tag_by_id(target_id)
	if !tok do return "Target tag not found."
	if !db_begin() do return "Database error."
	ins := db_prepare("INSERT OR IGNORE INTO story_tags (story_id, tag_id) SELECT story_id, ?1 FROM story_tags WHERE tag_id = ?2")
	if ins == nil { db_rollback(); return "Database error." }
	_ = sqlite3_bind_int64(ins, 1, target_id)
	_ = sqlite3_bind_int64(ins, 2, source_id)
	if sqlite3_step(ins) != SQLITE_DONE {
		_ = sqlite3_finalize(ins)
		db_rollback()
		return "Could not merge tag."
	}
	_ = sqlite3_finalize(ins)
	del_links := db_prepare("DELETE FROM story_tags WHERE tag_id = ?1")
	if del_links != nil {
		_ = sqlite3_bind_int64(del_links, 1, source_id)
		_ = sqlite3_step(del_links)
		_ = sqlite3_finalize(del_links)
	}
	del_tag := db_prepare("DELETE FROM tags WHERE id = ?1")
	if del_tag == nil { db_rollback(); return "Database error." }
	_ = sqlite3_bind_int64(del_tag, 1, source_id)
	if sqlite3_step(del_tag) != SQLITE_DONE {
		_ = sqlite3_finalize(del_tag)
		db_rollback()
		return "Could not merge tag."
	}
	_ = sqlite3_finalize(del_tag)
	if !db_commit() {
		db_rollback()
		return "Could not merge tag."
	}
	record_audit(actor_id, "tag_merge", "tag", source_id, strings.concatenate([]string{source.slug, " -> ", target.slug}, context.allocator))
	return ""
}

delete_tag :: proc(tag_id, actor_id: i64) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_staff_role(actor.role) do return "Only staff can manage tags."
	tag, ok := tag_by_id(tag_id)
	if !ok do return "Tag not found."
	if tag.count > 0 do return "Tag is still in use."
	del := db_prepare("DELETE FROM tags WHERE id = ?1")
	if del == nil do return "Database error."
	defer _ = sqlite3_finalize(del)
	_ = sqlite3_bind_int64(del, 1, tag_id)
	if sqlite3_step(del) != SQLITE_DONE do return "Could not delete tag."
	record_audit(actor_id, "tag_delete", "tag", tag_id, tag.name)
	return ""
}

normalize_tag :: proc(raw: string) -> (name, slug: string) {
	t := strings.trim_space(raw)
	for len(t) > 0 && t[0] == '#' do t = strings.trim_space(t[1:])
	if len(t) == 0 do return "", ""
	if len(t) > 24 {
		cut := 24
		for cut > 0 && (t[cut] & 0xC0) == 0x80 do cut -= 1
		t = strings.trim_space(t[:cut])
	}
	b := strings.builder_make()
	last_dash := false
	for i in 0..<len(t) {
		ch := t[i]
		if ch >= 0x80 {
			strings.write_byte(&b, ch)
			last_dash = false
		} else if ch >= 'A' && ch <= 'Z' {
			strings.write_byte(&b, ch + 32)
			last_dash = false
		} else if (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') {
			strings.write_byte(&b, ch)
			last_dash = false
		} else if ch == ' ' || ch == '-' || ch == '_' || ch == '\t' {
			if !last_dash && strings.builder_len(b) > 0 {
				strings.write_byte(&b, '-')
				last_dash = true
			}
		}
	}
	slug = strings.to_string(b)
	for len(slug) > 0 && slug[len(slug) - 1] == '-' do slug = slug[:len(slug) - 1]
	if len(slug) == 0 do return "", ""
	return t, slug
}

ensure_tag_id :: proc(name, slug: string) -> i64 {
	stmt := db_prepare("INSERT OR IGNORE INTO tags (name, slug) VALUES (?1, ?2)")
	if stmt != nil {
		stmt_bind_text(stmt, 1, name)
		stmt_bind_text(stmt, 2, slug)
		_ = sqlite3_step(stmt)
		_ = sqlite3_finalize(stmt)
	}
	sel := db_prepare("SELECT id FROM tags WHERE slug = ?1")
	if sel == nil do return 0
	defer _ = sqlite3_finalize(sel)
	stmt_bind_text(sel, 1, slug)
	if sqlite3_step(sel) == SQLITE_ROW do return sqlite3_column_int64(sel, 0)
	return 0
}

normalize_tag_refs :: proc(raw: string) -> []Tag_Ref {
	out := make([dynamic]Tag_Ref, 0, 4)
	seen := make(map[string]bool)
	defer delete(seen)
	start := 0
	for i := 0; i <= len(raw); i += 1 {
		if i == len(raw) || raw[i] == ',' {
			part := raw[start:i]
			start = i + 1
			name, slug := normalize_tag(part)
			if len(slug) == 0 do continue
			if seen[slug] do continue
			if len(out) >= 12 do break
			seen[slug] = true
			append(&out, Tag_Ref{name = name, slug = slug})
		}
	}
	return out[:]
}

tag_refs_equal :: proc(a, b: []Tag_Ref) -> bool {
	if len(a) != len(b) do return false
	for i in 0..<len(a) {
		if a[i].slug != b[i].slug do return false
	}
	return true
}

write_story_tags :: proc(id: i64, refs: []Tag_Ref) -> string {
	if !db_begin() do return "Database error."
	del := db_prepare("DELETE FROM story_tags WHERE story_id = ?1")
	if del == nil {
		_ = db_rollback()
		return "Database error."
	}
	_ = sqlite3_bind_int64(del, 1, id)
	_ = sqlite3_step(del)
	_ = sqlite3_finalize(del)
	for ref in refs {
		tag_id := ensure_tag_id(ref.name, ref.slug)
		if tag_id <= 0 do continue
		ins := db_prepare("INSERT OR IGNORE INTO story_tags (story_id, tag_id) VALUES (?1, ?2)")
		if ins != nil {
			_ = sqlite3_bind_int64(ins, 1, id)
			_ = sqlite3_bind_int64(ins, 2, tag_id)
			_ = sqlite3_step(ins)
			_ = sqlite3_finalize(ins)
		}
	}
	_ = db_commit()
	ext.run_story_tags_hooks(id)
	return ""
}

set_story_tags :: proc(id, author_id: i64, raw: string) -> string {
	existing, ok := get_story(id)
	if !ok do return "Story not found."
	if !can_edit_loaded_story(author_id, existing) do return "You can only edit your own stories."
	refs := normalize_tag_refs(raw)
	if tag_refs_equal(existing.tags, refs) do return ""
	return write_story_tags(id, refs)
}

update_story_subtitle :: proc(id, author_id: i64, subtitle: string) -> string {
	existing, ok := get_story(id)
	if !ok do return "Story not found."
	if !can_edit_loaded_story(author_id, existing) do return "You can only edit your own stories."
	sub := strings.trim_space(subtitle)
	if len(sub) > STORY_SUBTITLE_MAX do return "Subtitle is too long (max 300 characters)."
	if existing.subtitle == sub do return ""
	stmt := db_prepare("UPDATE stories SET subtitle = ?1, updated_at = ?2 WHERE id = ?3")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, sub)
	_ = sqlite3_bind_int64(stmt, 2, now_unix())
	_ = sqlite3_bind_int64(stmt, 3, id)
	_ = sqlite3_bind_int64(stmt, 4, author_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not update subtitle."
	sync_story_fts(id)
	return ""
}
