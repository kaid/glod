#+build !js
package app

import "base:runtime"
import "core:c"
import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strings"

theme_db_get :: proc(slug: string) -> (rec: Theme_Record, ok: bool) {
	if !db_ensure() do return rec, false
	stmt := db_prepare("SELECT id, slug, name, version, description, extends, manifest, template_source, template_hash, builtin FROM themes WHERE slug = ?1")
	if stmt == nil do return rec, false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, slug)
	if sqlite3_step(stmt) != SQLITE_ROW do return rec, false
	rec.id = sqlite3_column_int64(stmt, 0)
	rec.slug = stmt_col_text_dup(stmt, 1, runtime.heap_allocator())
	rec.name = stmt_col_text_dup(stmt, 2, runtime.heap_allocator())
	rec.version = stmt_col_text_dup(stmt, 3, runtime.heap_allocator())
	rec.description = stmt_col_text_dup(stmt, 4, runtime.heap_allocator())
	rec.extends = stmt_col_text_dup(stmt, 5, runtime.heap_allocator())
	rec.manifest = stmt_col_text_dup(stmt, 6, runtime.heap_allocator())
	rec.template_source = stmt_col_text_dup(stmt, 7, runtime.heap_allocator())
	rec.template_hash = stmt_col_text_dup(stmt, 8, runtime.heap_allocator())
	rec.builtin = sqlite3_column_int64(stmt, 9) != 0
	return rec, true
}

theme_source_raw :: proc(slug: string) -> (manifest_text, template_source: string, ok: bool) {
	if is_builtin_theme(slug) {
		if m, t, bok := theme_builtin_source(normalize_public_theme(slug)); bok do return m, t, true
	}
	rec, found := theme_db_get(slug)
	if found do return rec.manifest, rec.template_source, true
	return "", "", false
}

theme_dev_dir :: proc() -> string {
	d := strings.trim_space(os.get_env("MUNINN_THEME_DEV", context.allocator))
	if len(d) == 0 do return ""
	if abs, err := os.get_absolute_path(d, context.allocator); err == nil do return abs
	return d
}

theme_dev_data :: proc(slug: string) -> (data: Theme_Install_Data, ok: bool) {
	dir := theme_dev_dir()
	if len(dir) == 0 do return data, false
	loaded, err := theme_load_dir(dir)
	if len(err) > 0 do return data, false
	if loaded.manifest.slug != slug do return data, false
	return loaded, true
}

theme_exists :: proc(slug: string) -> bool {
	s := strings.trim_space(slug)
	if is_builtin_theme(s) do return true
	if !theme_slug_valid(s) do return false
	if is_embedded_theme(s) do return true
	if _, dok := theme_dev_data(s); dok do return true
	_, ok := theme_db_get(s)
	return ok
}

list_themes :: proc() -> []Theme_Option {
	out := make([dynamic]Theme_Option)
	append(&out, Theme_Option{slug = "neobrutalism", label = theme_builtin_label("neobrutalism"), description = theme_builtin_description("neobrutalism")})
	append(&out, Theme_Option{slug = "swiss", label = theme_builtin_label("swiss"), description = theme_builtin_description("swiss")})
	append(&out, Theme_Option{slug = "marathon", label = theme_builtin_label("marathon"), description = theme_builtin_description("marathon")})
	for emb in g_embedded_themes {
		m, merr := parse_theme_manifest(emb.manifest_text)
		if len(merr) > 0 do continue
		append(&out, Theme_Option{slug = emb.slug, label = fmt.tprintf("%s — %s", m.name, m.description), description = m.description})
	}
	dev_slug := ""
	if dev_dir := theme_dev_dir(); len(dev_dir) > 0 {
		if data, derr := theme_load_dir(dev_dir); len(derr) == 0 {
			dev_slug = data.manifest.slug
			append(&out, Theme_Option{slug = dev_slug, label = fmt.aprintf("%s · v%s (dev)", data.manifest.name, data.manifest.version), description = data.manifest.description})
		}
	}
	if db_ensure() {
		stmt := db_prepare("SELECT slug, name, version, description FROM themes WHERE builtin = 0 ORDER BY name COLLATE NOCASE")
		if stmt != nil {
			defer _ = sqlite3_finalize(stmt)
			for sqlite3_step(stmt) == SQLITE_ROW {
				slug := stmt_col_text_dup(stmt, 0, context.allocator)
				name := stmt_col_text_dup(stmt, 1, context.allocator)
				version := stmt_col_text_dup(stmt, 2, context.allocator)
				desc := stmt_col_text_dup(stmt, 3, context.allocator)
				if len(dev_slug) > 0 && slug == dev_slug do continue
				label := name
				if len(version) > 0 do label = fmt.aprintf("%s · v%s", name, version)
				append(&out, Theme_Option{slug = slug, label = label, description = desc})
			}
		}
	}
	res := make([]Theme_Option, len(out))
	copy(res, out[:])
	return res
}


Theme_Admin_Row :: struct {
	slug:        string,
	name:        string,
	version:     string,
	description: string,
	active:      bool,
	builtin:     bool,
	dev:         bool,
}

theme_admin_rows :: proc() -> []Theme_Admin_Row {
	out := make([dynamic]Theme_Admin_Row)
	active := public_theme()
	dev_slug := ""
	if dev_dir := theme_dev_dir(); len(dev_dir) > 0 {
		if data, derr := theme_load_dir(dev_dir); len(derr) == 0 {
			dev_slug = data.manifest.slug
			append(&out, Theme_Admin_Row{slug = dev_slug, name = data.manifest.name, version = data.manifest.version, description = data.manifest.description, active = dev_slug == active, dev = true})
		}
	}
	for slug in ([]string{"neobrutalism", "swiss", "marathon"}) {
		append(&out, Theme_Admin_Row{slug = slug, name = theme_builtin_label(slug), version = "1.0.0", description = theme_builtin_description(slug), active = slug == active, builtin = true})
	}
	for emb in g_embedded_themes {
		m, merr := parse_theme_manifest(emb.manifest_text)
		if len(merr) > 0 do continue
		append(&out, Theme_Admin_Row{slug = emb.slug, name = m.name, version = m.version, description = m.description, active = emb.slug == active, builtin = true})
	}
	if db_ensure() {
		stmt := db_prepare("SELECT slug, name, version, description FROM themes WHERE builtin = 0 ORDER BY name COLLATE NOCASE")
		if stmt != nil {
			defer _ = sqlite3_finalize(stmt)
			for sqlite3_step(stmt) == SQLITE_ROW {
				slug := stmt_col_text_dup(stmt, 0, context.allocator)
				if len(dev_slug) > 0 && slug == dev_slug do continue
				name := stmt_col_text_dup(stmt, 1, context.allocator)
				version := stmt_col_text_dup(stmt, 2, context.allocator)
				desc := stmt_col_text_dup(stmt, 3, context.allocator)
				append(&out, Theme_Admin_Row{slug = slug, name = name, version = version, description = desc, active = slug == active})
			}
		}
	}
	res := make([]Theme_Admin_Row, len(out))
	copy(res, out[:])
	return res
}

theme_admin_activate :: proc(slug: string) -> string {
	s := strings.trim_space(slug)
	if !theme_exists(s) do return "Choose a valid theme."
	if !setting_put("public_theme", normalize_public_theme(s)) do return "Could not save theme setting."
	theme_cache_invalidate()
	return ""
}

theme_admin_install :: proc(data: []u8) -> (slug, err: string) {
	if len(data) == 0 do return "", "Choose a theme package (.tar.gz)."
	if len(data) > 8 * 1024 * 1024 do return "", "Theme package is too large (max 8 MB)."
	rnd: [12]u8
	crypto.rand_bytes(rnd[:])
	tmp := fmt.aprintf("/tmp/muninn-theme-upload-%s.tar.gz", hex_encode(rnd[:]))
	if werr := os.write_entire_file(tmp, data); werr != nil do return "", "Could not store the uploaded package."
	slug, err = theme_install_path(tmp)
	_ = os.remove(tmp)
	return
}

theme_db_delete :: proc(slug: string) -> string {
	s := strings.trim_space(slug)
	if is_builtin_theme(s) || is_embedded_theme(s) do return "Built-in and embedded themes cannot be removed."
	if !db_ensure() do return "Database unavailable."
	rec, ok := theme_db_get(s)
	if !ok do return "Theme is not installed."
	if !db_begin() do return "Could not begin transaction."
	ok_del := true
	del_assets := db_prepare("DELETE FROM theme_assets WHERE theme_id = ?1")
	if del_assets == nil {
		ok_del = false
	} else {
		_ = sqlite3_bind_int64(del_assets, 1, rec.id)
		ok_del = sqlite3_step(del_assets) == SQLITE_DONE
		_ = sqlite3_finalize(del_assets)
	}
	if ok_del {
		del_theme := db_prepare("DELETE FROM themes WHERE id = ?1")
		if del_theme == nil {
			ok_del = false
		} else {
			_ = sqlite3_bind_int64(del_theme, 1, rec.id)
			ok_del = sqlite3_step(del_theme) == SQLITE_DONE
			_ = sqlite3_finalize(del_theme)
		}
	}
	if ok_del {
		ok_del = db_commit()
	} else {
		db_rollback()
	}
	if !ok_del do return "Could not remove theme."
	if public_theme() == s do _ = setting_put("public_theme", "neobrutalism")
	theme_cache_invalidate()
	return ""
}

theme_db_install :: proc(data: Theme_Install_Data) -> (slug: string, err: string) {
	slug = data.manifest.slug
	if !db_ensure() do return slug, "database unavailable"
	if !db_begin() do return slug, "could not begin transaction"
	ok := true
	existing_id := i64(0)
	stmt := db_prepare("SELECT id FROM themes WHERE slug = ?1")
	if stmt != nil {
		stmt_bind_text(stmt, 1, slug)
		if sqlite3_step(stmt) == SQLITE_ROW do existing_id = sqlite3_column_int64(stmt, 0)
		_ = sqlite3_finalize(stmt)
	}
	if existing_id > 0 {
		upd := db_prepare("UPDATE themes SET name=?1, version=?2, description=?3, extends=?4, manifest=?5, template_source=?6, template_hash=?7, api=?8, updated_at=?9 WHERE id=?10")
		if upd == nil {
			ok = false
		} else {
			stmt_bind_text(upd, 1, data.manifest.name)
			stmt_bind_text(upd, 2, data.manifest.version)
			stmt_bind_text(upd, 3, data.manifest.description)
			stmt_bind_text(upd, 4, data.manifest.extends)
			stmt_bind_text(upd, 5, data.manifest_text)
			stmt_bind_text(upd, 6, data.template_source)
			stmt_bind_text(upd, 7, data.template_hash)
			_ = sqlite3_bind_int64(upd, 8, i64(data.manifest.api))
			_ = sqlite3_bind_int64(upd, 9, now_unix())
			_ = sqlite3_bind_int64(upd, 10, existing_id)
			ok = sqlite3_step(upd) == SQLITE_DONE
			_ = sqlite3_finalize(upd)
		}
		if ok {
			del := db_prepare("DELETE FROM theme_assets WHERE theme_id = ?1")
			if del == nil {
				ok = false
			} else {
				_ = sqlite3_bind_int64(del, 1, existing_id)
				ok = sqlite3_step(del) == SQLITE_DONE
				_ = sqlite3_finalize(del)
			}
		}
	} else {
		ins := db_prepare("INSERT INTO themes (slug, name, version, api, extends, description, manifest, template_source, template_hash, builtin, installed_at, updated_at) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,0,?10,?11)")
		if ins == nil {
			ok = false
		} else {
			stmt_bind_text(ins, 1, slug)
			stmt_bind_text(ins, 2, data.manifest.name)
			stmt_bind_text(ins, 3, data.manifest.version)
			_ = sqlite3_bind_int64(ins, 4, i64(data.manifest.api))
			stmt_bind_text(ins, 5, data.manifest.extends)
			stmt_bind_text(ins, 6, data.manifest.description)
			stmt_bind_text(ins, 7, data.manifest_text)
			stmt_bind_text(ins, 8, data.template_source)
			stmt_bind_text(ins, 9, data.template_hash)
			now := now_unix()
			_ = sqlite3_bind_int64(ins, 10, now)
			_ = sqlite3_bind_int64(ins, 11, now)
			ok = sqlite3_step(ins) == SQLITE_DONE
			_ = sqlite3_finalize(ins)
			if ok do existing_id = sqlite3_last_insert_rowid(g_db)
		}
	}
	if ok {
		for asset in data.assets {
			ains := db_prepare("INSERT INTO theme_assets (theme_id, path, mime, content, sha256, size) VALUES (?1, ?2, ?3, ?4, ?5, ?6)")
			if ains == nil { ok = false; break }
			_ = sqlite3_bind_int64(ains, 1, existing_id)
			stmt_bind_text(ains, 2, asset.path)
			stmt_bind_text(ains, 3, theme_asset_content_type(asset.path))
			if len(asset.content) > 0 {
				_ = sqlite3_bind_blob(ains, 4, rawptr(raw_data(asset.content)), c.int(len(asset.content)), nil)
			} else {
				_ = sqlite3_bind_blob(ains, 4, nil, 0, nil)
			}
			stmt_bind_text(ains, 5, sha256_hex(asset.content))
			_ = sqlite3_bind_int64(ains, 6, i64(len(asset.content)))
			ok = sqlite3_step(ains) == SQLITE_DONE
			_ = sqlite3_finalize(ains)
			if !ok do break
		}
	}
	if ok {
		ok = db_commit()
	} else {
		db_rollback()
	}
	if !ok do return slug, "could not install theme into database"
	theme_cache_invalidate()
	return slug, ""
}
