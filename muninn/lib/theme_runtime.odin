#+build !js
package app

import "base:runtime"
import "core:archive"
import archive_tar "core:archive/tar"
import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

theme_manifest_json :: proc(m: Theme_Manifest) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "{")
	strings.write_string(&b, "\"api\":")
	strings.write_string(&b, fmt.tprintf("%d", m.api))
	strings.write_string(&b, ",\"slug\":\"")
	strings.write_string(&b, json_escape(m.slug))
	strings.write_string(&b, "\",\"name\":\"")
	strings.write_string(&b, json_escape(m.name))
	strings.write_string(&b, "\",\"version\":\"")
	strings.write_string(&b, json_escape(m.version))
	strings.write_string(&b, "\",\"description\":\"")
	strings.write_string(&b, json_escape(m.description))
	strings.write_string(&b, "\",\"extends\":\"")
	strings.write_string(&b, json_escape(m.extends))
	strings.write_string(&b, "\",\"poster\":\"")
	strings.write_string(&b, json_escape(m.poster))
	strings.write_string(&b, "\",\"template\":\"")
	strings.write_string(&b, json_escape(m.template))
	strings.write_string(&b, "\",\"tokens\":{")
	first := true
	for k, v in m.tokens {
		if !first do strings.write_string(&b, ",")
		first = false
		strings.write_string(&b, "\"")
		strings.write_string(&b, json_escape(k))
		strings.write_string(&b, "\":\"")
		strings.write_string(&b, json_escape(v))
		strings.write_string(&b, "\"")
	}
	strings.write_string(&b, "}}")
	return strings.to_string(b)
}

theme_asset_content_type :: proc(path: string) -> string {
	low := strings.to_lower(path, context.allocator)
	if strings.has_suffix(low, ".css") do return "text/css; charset=utf-8"
	if strings.has_suffix(low, ".js") do return "text/javascript; charset=utf-8"
	if strings.has_suffix(low, ".svg") do return "image/svg+xml"
	if strings.has_suffix(low, ".png") do return "image/png"
	if strings.has_suffix(low, ".jpg") || strings.has_suffix(low, ".jpeg") do return "image/jpeg"
	if strings.has_suffix(low, ".webp") do return "image/webp"
	if strings.has_suffix(low, ".woff2") do return "font/woff2"
	if strings.has_suffix(low, ".woff") do return "font/woff"
	if strings.has_suffix(low, ".json") do return "application/json"
	return "application/octet-stream"
}

theme_runtime_get :: proc(slug: string) -> ^Theme_Cache {
	// Cached template maps/strings must outlive the request arena.
	prev_alloc := context.allocator
	context.allocator = runtime.heap_allocator()
	defer context.allocator = prev_alloc
	manifest_text := ""
	template_source := ""
	extra_css := ""
	hash := ""
	rec := Theme_Record{slug = slug}
	ok := false
	if dev, dok := theme_dev_data(slug); dok {
		manifest_text = dev.manifest_text
		template_source = dev.template_source
		hash = dev.template_hash
		rec = Theme_Record{slug = slug, name = dev.manifest.name, version = dev.manifest.version, description = dev.manifest.description, extends = dev.manifest.extends, manifest = dev.manifest_text, template_source = dev.template_source, template_hash = dev.template_hash}
		ok = true
	} else if is_builtin_theme(slug) {
		if m, t, bok := theme_builtin_source(normalize_public_theme(slug)); bok {
			manifest_text = m
			template_source = t
			css_source, _ := theme_builtin_css(normalize_public_theme(slug))
			extra_css = css_source
			hb := strings.concatenate([]string{m, "\n", t, "\n", css_source}, context.allocator)
			hash = sha256_hex(transmute([]u8)hb)
			rec = Theme_Record{slug = slug, name = slug, version = "1.0.0", manifest = m, template_source = t, template_hash = hash, builtin = true}
			ok = true
		}
	} else if emb, eok := embedded_theme_get(slug); eok {
		manifest_text = emb.manifest_text
		template_source = emb.template_source
		hash = emb.hash
		rec = Theme_Record{slug = slug, name = slug, version = "1.0.0", manifest = manifest_text, template_source = template_source, template_hash = hash, builtin = false}
		ok = true
	} else {
		if drec, dok := theme_db_get(slug); dok {
			rec = drec
			manifest_text = drec.manifest
			template_source = drec.template_source
			hash = drec.template_hash
			ok = true
		}
	}
	if !ok {
		cache := Theme_Cache{valid = true, slug = slug, err = "theme not installed"}
		g_theme_cache = cache
		return &g_theme_cache
	}
	if g_theme_cache.valid && g_theme_cache.slug == slug && g_theme_cache.hash == hash do return &g_theme_cache
	css, manifest, tpl, err := theme_compile_css(slug, manifest_text, template_source, extra_css)
	if len(err) == 0 {
		if len(rec.name) == 0 || rec.name == slug do rec.name = manifest.name
		if len(manifest.version) > 0 do rec.version = manifest.version
		if len(manifest.description) > 0 do rec.description = manifest.description
		if len(manifest.extends) > 0 do rec.extends = manifest.extends
	}
	rec.template_hash = hash
	cache := Theme_Cache{valid = true, slug = slug, hash = hash, record = rec, manifest = manifest, template = tpl, css = css, err = err}
	g_theme_cache = cache
	return &g_theme_cache
}

theme_stylesheet_url :: proc(slug: string) -> string {
	rec, ok := theme_db_get(slug)
	if !ok do return ""
	return fmt.aprintf("/themes/%s/%s/theme.css", slug, rec.template_hash)
}

theme_theme_css_response :: proc(slug, hash: string) -> (css: string, ok: bool) {
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 || cache.hash != hash do return "", false
	return cache.css, true
}

theme_asset_get :: proc(slug, path: string) -> (content: []u8, content_type: string, found: bool) {
	if dev, dok := theme_dev_data(slug); dok {
		for a in dev.assets {
			if a.path == path do return a.content, theme_asset_content_type(a.path), true
		}
		return nil, "", false
	}
	if emb, eok := embedded_theme_get(slug); eok {
		for a in emb.assets {
			if a.path == path do return a.content, theme_asset_content_type(a.path), true
		}
		return nil, "", false
	}
	if !db_ensure() do return nil, "", false
	stmt := db_prepare("SELECT a.content, a.mime FROM theme_assets a JOIN themes t ON t.id = a.theme_id WHERE t.slug = ?1 AND a.path = ?2")
	if stmt == nil do return nil, "", false
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, slug)
	stmt_bind_text(stmt, 2, path)
	if sqlite3_step(stmt) != SQLITE_ROW do return nil, "", false
	ptr := sqlite3_column_blob(stmt, 0)
	n := int(sqlite3_column_bytes(stmt, 0))
	out := make([]u8, n)
	if n > 0 && ptr != nil {
		src := ([^]u8)(ptr)[:n]
		copy(out, src)
	}
	ct := stmt_col_text_dup(stmt, 1, context.allocator)
	if len(ct) == 0 do ct = theme_asset_content_type(path)
	return out, ct, true
}

// ---------------- Package packing / install from archive ----------------

theme_collect_files :: proc(dir: string, files: ^[dynamic]Theme_Asset) {
	walk_dir := dir
	if abs_dir, abs_err := os.get_absolute_path(dir, context.allocator); abs_err == nil do walk_dir = abs_dir
	w := os.walker_create(walk_dir)
	defer os.walker_destroy(&w)
	for info in os.walker_walk(&w) {
		if info.type != .Regular do continue
		full := info.fullpath
		if !strings.has_prefix(full, walk_dir) do continue
		rel := strings.trim_left(full[len(walk_dir):], "/")
		raw, err := os.read_entire_file(full, context.allocator)
		if err != nil do continue
		append(files, Theme_Asset{path = strings.clone(rel), content = raw})
	}
	for i in 1..<len(files^) {
		j := i
		for j > 0 && files[j-1].path > files[j].path {
			tmp := files[j-1]
			files[j-1] = files[j]
			files[j] = tmp
			j -= 1
		}
	}
}

theme_pack_dir :: proc(dir, out_path: string, level := 6) -> (err: string) {
	if !os.is_directory(dir) do return fmt.aprintf("%s is not a directory", dir)
	// Validate before packing so broken themes never ship.
	if _, verr := theme_load_dir(dir); len(verr) > 0 do return verr
	files := make([dynamic]Theme_Asset)
	theme_collect_files(dir, &files)
	tw: archive_tar.Writer
	opts := archive_tar.Writer_Options{
		compression = .Deflate,
		level = level,
		format = .Pax,
		deterministic = true,
	}
	cerr := archive_tar.create_from_path(&tw, out_path, opts)
	if cerr != nil do return fmt.aprintf("cannot create archive: %v", cerr)
	for f in files {
		fi := archive.File_Info{}
		fi.path = f.path
		fi.type = .Regular
		fi.size = i64(len(f.content))
		fi.unix_mode = 0o644
		fi.modification_time = time.Time{}
		if werr := archive_tar.write_entry_with_info(&tw, fi, f.content); werr != nil {
			archive_tar.close_writer(&tw)
			return fmt.aprintf("cannot write %s: %v", f.path, werr)
		}
	}
	if cerr = archive_tar.commit(&tw); cerr != nil do return fmt.aprintf("cannot commit archive: %v", cerr)
	archive_tar.close_writer(&tw)
	return ""
}

theme_extract_archive :: proc(archive_path: string) -> (dir: string, err: string) {
	rnd: [12]u8
	crypto.rand_bytes(rnd[:])
	tmp := fmt.aprintf("/tmp/muninn-theme-%s", hex_encode(rnd[:]))
	if mk := os.make_directory_all(tmp); mk != nil do return "", "cannot create temporary directory"
	a, oerr := archive.open(archive_path)
	if oerr != nil {
		_ = os.remove_all(tmp)
		return "", fmt.aprintf("cannot open theme archive: %v", oerr)
	}
	extract_err := archive.extract_all(&a, tmp, archive.Extract_Options{max_total_size = 16 * 1024 * 1024, max_ratio = 200})
	archive.close(&a)
	if extract_err != nil {
		_ = os.remove_all(tmp)
		return "", fmt.aprintf("cannot extract theme archive: %v", extract_err)
	}
	// Support archives wrapped in a single top-level directory.
	if !os.exists(theme_path_join(tmp, "theme.toml")) {
		entries, rerr := os.read_all_directory_by_path(tmp, context.allocator)
		if rerr == nil {
			for e in entries {
				if e.type == .Directory {
					cand := theme_path_join(tmp, e.name)
					if os.exists(theme_path_join(cand, "theme.toml")) {
						return cand, ""
					}
				}
			}
		}
	}
	return tmp, ""
}

theme_install_path :: proc(path: string) -> (slug: string, err: string) {
	dir := path
	tmp_dir := ""
	if os.is_directory(path) {
		dir = path
	} else {
		extracted, xerr := theme_extract_archive(path)
		if len(xerr) > 0 do return "", xerr
		dir = extracted
		tmp_dir = extracted
	}
	defer if len(tmp_dir) > 0 { _ = os.remove_all(tmp_dir) }
	data, lerr := theme_load_dir(dir)
	if len(lerr) > 0 do return "", lerr
	return theme_db_install(data)
}

theme_list_installed :: proc() -> []Theme_Record {
	out := make([dynamic]Theme_Record)
	if !db_ensure() do return nil
	stmt := db_prepare("SELECT id, slug, name, version, description, extends, manifest, template_source, template_hash, builtin FROM themes ORDER BY builtin DESC, name COLLATE NOCASE")
	if stmt == nil do return nil
	defer _ = sqlite3_finalize(stmt)
	for sqlite3_step(stmt) == SQLITE_ROW {
		rec := Theme_Record{}
		rec.id = sqlite3_column_int64(stmt, 0)
		rec.slug = stmt_col_text_dup(stmt, 1, context.allocator)
		rec.name = stmt_col_text_dup(stmt, 2, context.allocator)
		rec.version = stmt_col_text_dup(stmt, 3, context.allocator)
		rec.description = stmt_col_text_dup(stmt, 4, context.allocator)
		rec.extends = stmt_col_text_dup(stmt, 5, context.allocator)
		rec.manifest = stmt_col_text_dup(stmt, 6, context.allocator)
		rec.template_source = stmt_col_text_dup(stmt, 7, context.allocator)
		rec.template_hash = stmt_col_text_dup(stmt, 8, context.allocator)
		rec.builtin = sqlite3_column_int64(stmt, 9) != 0
		append(&out, rec)
	}
	res := make([]Theme_Record, len(out))
	copy(res, out[:])
	return res
}
