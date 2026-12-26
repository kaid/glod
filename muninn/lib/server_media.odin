#+build !js
package app

import "core:c"
import "core:crypto"
import "core:fmt"
import "core:os"
import "base:runtime"
import "core:slice"
import "core:strings"
import stbi "vendor:stb/image"
import telemetry "huginn:telemetry"

upload_join :: proc(dir, name: string) -> string {
	if len(dir) > 0 && dir[len(dir) - 1] == '/' do return strings.concatenate([]string{dir, name}, context.allocator)
	return strings.concatenate([]string{dir, "/", name}, context.allocator)
}

uint32_le :: proc(data: []u8, off: int) -> u32 {
	if off + 4 > len(data) do return 0
	return u32(data[off]) | (u32(data[off + 1]) << 8) | (u32(data[off + 2]) << 16) | (u32(data[off + 3]) << 24)
}

detect_image :: proc(data: []u8) -> (ext, mime: string, ok: bool) {
	if len(data) >= 8 && data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4E && data[3] == 0x47 &&
	   data[4] == 0x0D && data[5] == 0x0A && data[6] == 0x1A && data[7] == 0x0A {
		return "png", "image/png", true
	}
	if len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF {
		return "jpg", "image/jpeg", true
	}
	if len(data) >= 12 && string(data[0:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return "webp", "image/webp", true
	}
	if len(data) >= 6 && (string(data[0:6]) == "GIF87a" || string(data[0:6]) == "GIF89a") {
		return "gif", "image/gif", true
	}
	return "", "", false
}

UPLOAD_VARIANT_DEF :: struct {
	label: string,
	width: int,
}

UPLOAD_VARIANT_DEFS := [3]UPLOAD_VARIANT_DEF{
	{label = "thumb", width = 320},
	{label = "medium", width = 640},
	{label = "large", width = 1280},
}

variant_file_name :: proc(name, label: string) -> (string, bool) {
	dot := -1
	for i := len(name) - 1; i >= 0; i -= 1 {
		if name[i] == '.' {
			dot = i
			break
		}
	}
	if dot <= 0 do return "", false
	ext := strings.to_lower(name[dot + 1:], context.allocator)
	if ext != "png" && ext != "jpg" && ext != "jpeg" do return "", false
	return fmt.tprintf("%s_%s%s", name[:dot], label, name[dot:]), true
}

is_variant_file :: proc(name: string) -> (base: string, label: string, ok: bool) {
	dot := -1
	for i := len(name) - 1; i >= 0; i -= 1 {
		if name[i] == '.' {
			dot = i
			break
		}
	}
	if dot <= 0 do return "", "", false
	ext := name[dot:]
	stem := name[:dot]
	for def in UPLOAD_VARIANT_DEFS {
		suffix := strings.concatenate([]string{"_", def.label}, context.allocator)
		if strings.has_suffix(stem, suffix) {
			return strings.concatenate([]string{stem[:len(stem) - len(suffix)], ext}, context.allocator), def.label, true
		}
	}
	return "", "", false
}

variant_count :: proc(name: string) -> int {
	n := 0
	for def in UPLOAD_VARIANT_DEFS {
		if vname, ok := variant_file_name(name, def.label); ok {
			if storage_exists(vname) do n += 1
		}
	}
	return n
}

variant_url :: proc(url, label: string) -> (string, bool) {
	name, nok := upload_url_name(url)
	if !nok do return "", false
	vname, ok := variant_file_name(name, label)
	if !ok do return "", false
	if !storage_exists(vname) do return "", false
	return upload_public_url(vname), true
}

image_srcset :: proc(url: string) -> string {
	b := strings.builder_make()
	for def in UPLOAD_VARIANT_DEFS {
		vurl, ok := variant_url(url, def.label)
		if !ok do continue
		if strings.builder_len(b) > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, vurl)
		strings.write_byte(&b, ' ')
		fmt.sbprintf(&b, "%dw", def.width)
	}
	return strings.to_string(b)
}

enhance_img_srcset :: proc(html: string, sizes := "100vw") -> string {
	if !strings.contains(html, "<img") do return html
	b := strings.builder_make()
	i := 0
	for i < len(html) {
		if html[i] == '<' && i + 4 <= len(html) && html[i:i+4] == "<img" {
			end := strings.index_byte(html[i:], '>')
			if end < 0 {
				strings.write_string(&b, html[i:])
				break
			}
			tag := html[i:i + end + 1]
			src := ""
			if src_idx := strings.index(tag, "src=\""); src_idx >= 0 {
				start := src_idx + 5
				if q := strings.index_byte(tag[start:], '"'); q >= 0 do src = tag[start:start + q]
			}
			srcset := image_srcset(src)
			extra := strings.builder_make()
			if len(srcset) > 0 && !strings.contains(tag, "srcset=") {
				strings.write_string(&extra, " srcset=\"")
				strings.write_string(&extra, srcset)
				strings.write_string(&extra, "\" sizes=\"")
				strings.write_string(&extra, sizes)
				strings.write_string(&extra, "\"")
			}
			if !strings.contains(tag, "loading=") do strings.write_string(&extra, " loading=\"lazy\"")
			if !strings.contains(tag, "decoding=") do strings.write_string(&extra, " decoding=\"async\"")
			if strings.builder_len(extra) > 0 {
				close_idx := len(tag) - 1
				if strings.has_suffix(tag, "/>") do close_idx = len(tag) - 2
				strings.write_string(&b, tag[:close_idx])
				strings.write_string(&b, strings.to_string(extra))
				strings.write_string(&b, tag[close_idx:])
			} else {
				strings.write_string(&b, tag)
			}
			strings.builder_destroy(&extra)
			i += end + 1
			continue
		}
		strings.write_byte(&b, html[i])
		i += 1
	}
	return strings.to_string(b)
}

Image_Encode_Buf :: struct {
	data: [dynamic]u8,
}

stbi_write_cb :: proc "c" (ctx: rawptr, data: rawptr, size: c.int) {
	context = runtime.default_context()
	b := cast(^Image_Encode_Buf)ctx
	p := cast([^]u8)data
	for i in 0..<int(size) do append(&b.data, p[i])
}

encode_image_bytes :: proc(ext_lower: string, w, h: int, pixels: []u8) -> []u8 {
	buf: Image_Encode_Buf
	if ext_lower == "png" {
		_ = stbi.write_png_to_func(stbi_write_cb, &buf, i32(w), i32(h), 4, raw_data(pixels), 0)
	} else {
		_ = stbi.write_jpg_to_func(stbi_write_cb, &buf, i32(w), i32(h), 4, raw_data(pixels), 82)
	}
	return buf.data[:]
}

write_upload_variants :: proc(name, ext: string, data: []u8) -> (width, height: int, variants: []Upload_Variant) {
	ext_lower := strings.to_lower(ext)
	w, h, ch: i32
	pixels := stbi.load_from_memory(raw_data(data), i32(len(data)), &w, &h, &ch, 4)
	if pixels == nil do return 0, 0, nil
	defer stbi.image_free(pixels)
	if w > 0 && h > 0 {
		width = int(w)
		height = int(h)
	}
	if (ext_lower == "png" || ext_lower == "jpg" || ext_lower == "jpeg") && w > 0 && h > 0 {
		vars := make([dynamic]Upload_Variant, 0, 3)
		for def in UPLOAD_VARIANT_DEFS {
			if def.width >= int(w) do continue
			out_w := def.width
			out_h := int((i64(h) * i64(out_w) + i64(w) - 1) / i64(w))
			if out_h < 1 do out_h = 1
			out := make([]u8, out_w * out_h * 4)
			rp := stbi.resize_uint8_srgb(pixels, i64(w), i64(h), 0, raw_data(out), i64(out_w), i64(out_h), 0, .RGBA)
			if rp != nil {
				if vname, ok := variant_file_name(name, def.label); ok {
					encoded := encode_image_bytes(ext_lower, out_w, out_h, out)
					if len(encoded) > 0 && storage_write(vname, encoded) {
						append(&vars, Upload_Variant{label = def.label, url = upload_public_url(vname)})
					}
					delete(encoded)
				}
			}
			delete(out)
		}
		variants = vars[:]
	}
	return
}

image_dimensions_safe :: proc(data: []u8) -> bool {
	w, h, ch: c.int
	ok := stbi.info_from_memory(raw_data(data), c.int(len(data)), &w, &h, &ch)
	if ok == 0 do return true
	if w <= 0 || h <= 0 || w > 12000 || h > 12000 do return false
	return i64(w) * i64(h) <= 40_000_000
}

save_upload :: proc(actor_id: i64, data: []u8, ext: string) -> (result: Upload_Result, err: string) {
	span := telemetry.begin_child_named("media.upload")
	defer telemetry.span_end(span)
	if actor_id <= 0 do return {}, "Not signed in."
	if len(data) == 0 do return {}, "empty image"
	if !image_dimensions_safe(data) do return {}, "image dimensions are too large"
	if strings.equal_fold(storage_backend(), "filesystem") {
		dir := uploads_dir()
		if !os.exists(dir) {
			if mk := os.make_directory_all(dir); mk != nil do return {}, "cannot create uploads directory"
		}
	}
	rnd: [16]u8
	crypto.rand_bytes(rnd[:])
	name := strings.concatenate([]string{hex_encode(rnd[:]), ".", ext}, context.allocator)
	if !storage_write(name, data) do return {}, "cannot save uploaded image"
	now := now_unix()
	if mstmt := db_prepare("INSERT OR REPLACE INTO media_meta (name, alt, caption, uploader_id, created_at, updated_at) VALUES (?1, '', '', ?2, ?3, ?3)"); mstmt != nil {
		stmt_bind_text(mstmt, 1, name)
		_ = sqlite3_bind_int64(mstmt, 2, actor_id)
		_ = sqlite3_bind_int64(mstmt, 3, now)
		_ = sqlite3_step(mstmt)
		_ = sqlite3_finalize(mstmt)
	}
	result.url = upload_public_url(name)
	result.width, result.height, result.variants = write_upload_variants(name, ext, data)
	return result, ""
}

replace_media :: proc(name: string, actor_id: i64, data: []u8) -> (result: Upload_Result, err: string) {
	span := telemetry.begin_child_named("media.replace")
	defer telemetry.span_end(span)
	if actor_id <= 0 do return {}, "Not signed in."
	if !valid_upload_name(name) do return {}, "Image not found."
	if _, _, is_var := is_variant_file(name); is_var do return {}, "Image not found."
	if !storage_exists(name) do return {}, "Image not found."
	if !can_manage_media(actor_id, name) do return {}, "You can only manage your own media."
	old_ext := upload_ext(name)
	new_ext, _, ok := detect_image(data)
	if !ok do return {}, "unsupported image format"
	if !image_dimensions_safe(data) do return {}, "image dimensions are too large"
	norm_old := old_ext == "jpeg" ? "jpg" : old_ext
	norm_new := new_ext == "jpeg" ? "jpg" : new_ext
	if norm_old != norm_new do return {}, "Replace with the same image format."
	for def in UPLOAD_VARIANT_DEFS {
		if vname, okv := variant_file_name(name, def.label); okv {
			if storage_exists(vname) do _ = storage_delete(vname)
		}
	}
	if !storage_write(name, data) do return {}, "cannot replace image"
	result.url = upload_public_url(name)
	result.width, result.height, result.variants = write_upload_variants(name, old_ext, data)
	record_audit(actor_id, "media_replace", "upload", 0, name)
	return result, ""
}

upload_result_json :: proc(result: Upload_Result) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"ok":true,"url":"`)
	strings.write_string(&b, json_escape(result.url))
	strings.write_string(&b, `","width":`)
	strings.write_string(&b, i64_string(i64(result.width)))
	strings.write_string(&b, `,"height":`)
	strings.write_string(&b, i64_string(i64(result.height)))
	strings.write_string(&b, `,"variants":{`)
	for v, i in result.variants {
		if i > 0 do strings.write_byte(&b, ',')
		strings.write_byte(&b, '"')
		strings.write_string(&b, json_escape(v.label))
		strings.write_string(&b, `":"`)
		strings.write_string(&b, json_escape(v.url))
		strings.write_byte(&b, '"')
	}
	strings.write_string(&b, `}}`)
	return strings.to_string(b)
}

upload_ext :: proc(name: string) -> string {
	for i := len(name) - 1; i >= 0; i -= 1 {
		if name[i] == '.' do return strings.to_lower(name[i + 1:], context.allocator)
	}
	return ""
}

upload_content_type_for_name :: proc(name: string) -> string {
	switch upload_ext(name) {
	case "png": return "image/png"
	case "jpg", "jpeg": return "image/jpeg"
	case "webp": return "image/webp"
	case "gif": return "image/gif"
	}
	return "application/octet-stream"
}

valid_upload_name :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > 96 do return false
	if name == "." || name == ".." do return false
	for i in 0..<len(name) {
		ch := name[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '.' || ch == '_' || ch == '-'
		if !ok do return false
	}
	return true
}

upload_in_use :: proc(name: string) -> bool {
	if len(name) == 0 do return false
	if !db_ensure() do return true
	needle := name
	// Check stories, revisions, and profile avatars so deletion can't break content.
	queries := [3]string{
		"SELECT body, cover_image FROM stories",
		"SELECT body, cover_image FROM story_revisions",
		"SELECT avatar FROM users",
	}
	for q in queries {
		stmt := db_prepare(q)
		if stmt == nil do continue
		for sqlite3_step(stmt) == SQLITE_ROW {
			cols := 2
			if q == queries[2] do cols = 1
			for col in 0..<cols {
				val := stmt_col_text(stmt, c.int(col))
				if strings.contains(val, needle) {
					_ = sqlite3_finalize(stmt)
					return true
				}
			}
		}
		_ = sqlite3_finalize(stmt)
	}
	return false
}

get_media_meta :: proc(name: string) -> (alt, caption: string) {
	stmt := db_prepare("SELECT alt, caption FROM media_meta WHERE name = ?1")
	if stmt == nil do return "", ""
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, name)
	if sqlite3_step(stmt) == SQLITE_ROW {
		return stmt_col_text(stmt, 0), stmt_col_text(stmt, 1)
	}
	return "", ""
}

get_media_owner :: proc(name: string) -> i64 {
	stmt := db_prepare("SELECT uploader_id FROM media_meta WHERE name = ?1")
	if stmt == nil do return 0
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, name)
	if sqlite3_step(stmt) == SQLITE_ROW do return sqlite3_column_int64(stmt, 0)
	return 0
}

can_manage_media :: proc(actor_id: i64, name: string) -> bool {
	if actor_id <= 0 do return false
	actor, ok := find_user_by_id(actor_id)
	if !ok do return false
	if is_staff_role(actor.role) do return true
	return get_media_owner(name) == actor_id
}

upload_rate_limited :: proc(user_id: i64) -> bool {
	key := strings.concatenate([]string{"upload:", i64_string(user_id)}, runtime.heap_allocator())
	return rate_limited(key, 100, 3600)
}

set_media_meta :: proc(actor_id: i64, name, alt, caption: string) -> string {
	if actor_id <= 0 do return "Not signed in."
	if !valid_upload_name(name) do return "Image not found."
	if _, _, is_var := is_variant_file(name); is_var do return "Image not found."
	if !storage_exists(name) do return "Image not found."
	if !can_manage_media(actor_id, name) do return "You can only manage your own media."
	a := strings.trim_space(alt)
	c := strings.trim_space(caption)
	if len(a) > 200 do a = truncate_utf8(a, 200)
	if len(c) > 500 do c = truncate_utf8(c, 500)
	now := now_unix()
	stmt := db_prepare("INSERT INTO media_meta (name, alt, caption, uploader_id, created_at, updated_at) VALUES (?1, ?2, ?3, ?4, ?5, ?5) ON CONFLICT(name) DO UPDATE SET alt = ?2, caption = ?3, updated_at = ?5")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, name)
	stmt_bind_text(stmt, 2, a)
	stmt_bind_text(stmt, 3, c)
	_ = sqlite3_bind_int64(stmt, 4, actor_id)
	_ = sqlite3_bind_int64(stmt, 5, now)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not update media details."
	record_audit(actor_id, "media_meta", "upload", 0, name)
	return ""
}

media_references :: proc(name: string) -> []Media_Use {
	out := make([dynamic]Media_Use, 0, 4)
	if len(name) == 0 do return out[:]
	needle := name
	pattern := strings.concatenate([]string{"%", needle, "%"}, context.allocator)
	stmt := db_prepare("SELECT id, title, author_id FROM stories WHERE deleted_at = 0 AND (body LIKE ?1 OR cover_image LIKE ?1) ORDER BY updated_at DESC LIMIT 12")
	if stmt != nil {
		stmt_bind_text(stmt, 1, pattern)
		for sqlite3_step(stmt) == SQLITE_ROW {
			id := sqlite3_column_int64(stmt, 0)
			title := stmt_col_text(stmt, 1)
			if len(title) == 0 do title = "Untitled story"
			append(&out, Media_Use{kind = "story", label = title, href = story_path(id)})
		}
		_ = sqlite3_finalize(stmt)
	}
	rstmt := db_prepare("SELECT story_id, title, note FROM story_revisions WHERE body LIKE ?1 OR cover_image LIKE ?1 ORDER BY created_at DESC LIMIT 8")
	if rstmt != nil {
		stmt_bind_text(rstmt, 1, pattern)
		for sqlite3_step(rstmt) == SQLITE_ROW {
			sid := sqlite3_column_int64(rstmt, 0)
			title := stmt_col_text(rstmt, 1)
			if len(title) == 0 do title = "Untitled story"
			append(&out, Media_Use{kind = "revision", label = fmt.tprintf("Revision: %s", title), href = fmt.tprintf("/workspace/story/%d/revisions", sid)})
		}
		_ = sqlite3_finalize(rstmt)
	}
	ustmt := db_prepare("SELECT id, username FROM users WHERE avatar LIKE ?1 LIMIT 8")
	if ustmt != nil {
		stmt_bind_text(ustmt, 1, pattern)
		for sqlite3_step(ustmt) == SQLITE_ROW {
			uname := stmt_col_text(ustmt, 1)
			append(&out, Media_Use{kind = "avatar", label = fmt.tprintf("Avatar: @%s", uname), href = fmt.tprintf("/u/%s", uname)})
		}
		_ = sqlite3_finalize(ustmt)
	}
	return out[:]
}

list_media_with_meta :: proc() -> []Media_File {
	out := make([dynamic]Media_File, 0, 16)
	objs := storage_list()
	for o in objs {
		if !valid_upload_name(o.name) do continue
		if _, _, is_var := is_variant_file(o.name); is_var do continue
		ext := upload_ext(o.name)
		if ext != "png" && ext != "jpg" && ext != "jpeg" && ext != "webp" && ext != "gif" do continue
		used := upload_in_use(o.name)
		alt, caption := get_media_meta(o.name)
		append(&out, Media_File{
			name = strings.clone(o.name, context.allocator),
			url = upload_public_url(o.name),
			size = o.size,
			size_text = format_bytes(o.size),
			date_text = format_date(o.modified_at),
			modified_at = o.modified_at,
			used = used,
			variants = variant_count(o.name),
			alt = alt,
			caption = caption,
		})
	}
	return out[:]
}

list_media :: proc() -> []Media_File {
	return list_media_with_meta()
}

list_media_query :: proc(query := "", sort := "newest", page := 1, page_size := 12) -> (out: []Media_File, total: int, cur_page: int, pages: int) {
	all := list_media_with_meta()
	q := strings.to_lower(strings.trim_space(query), context.allocator)
	filtered := make([dynamic]Media_File, 0, len(all))
	for f in all {
		if len(q) > 0 {
			hay := strings.to_lower(strings.concatenate([]string{f.name, " ", f.alt, " ", f.caption}, context.allocator), context.allocator)
			if !strings.contains(hay, q) do continue
		}
		append(&filtered, f)
	}
	switch sort {
	case "oldest":
		slice.sort_by(filtered[:], proc(a, b: Media_File) -> bool {
			if a.modified_at != b.modified_at do return a.modified_at < b.modified_at
			return a.name < b.name
		})
	case "name":
		slice.sort_by(filtered[:], proc(a, b: Media_File) -> bool { return a.name < b.name })
	case "size":
		slice.sort_by(filtered[:], proc(a, b: Media_File) -> bool {
			if a.size != b.size do return a.size > b.size
			return a.name < b.name
		})
	case:
		slice.sort_by(filtered[:], proc(a, b: Media_File) -> bool {
			if a.modified_at != b.modified_at do return a.modified_at > b.modified_at
			return a.name < b.name
		})
	}
	total = len(filtered)
	psize := page_size
	if psize <= 0 do psize = 12
	pages = (total + psize - 1) / psize
	if pages < 1 do pages = 1
	p := page
	if p < 1 do p = 1
	if p > pages do p = pages
	cur_page = p
	start := (p - 1) * psize
	end := start + psize
	if end > total do end = total
	res := make([dynamic]Media_File, 0, max(0, end - start))
	if start < total {
		for i in start..<end {
			f := filtered[i]
			f.uses = media_references(f.name)
			append(&res, f)
		}
	}
	return res[:], total, cur_page, pages
}

media_storage_stats :: proc() -> (images, variants: int, total_bytes, variant_bytes: i64) {
	objs := storage_list()
	for o in objs {
		if !valid_upload_name(o.name) do continue
		if _, _, is_var := is_variant_file(o.name); is_var {
			variants += 1
			variant_bytes += o.size
		} else {
			ext := upload_ext(o.name)
			if ext != "png" && ext != "jpg" && ext != "jpeg" && ext != "webp" && ext != "gif" do continue
			images += 1
			total_bytes += o.size
		}
	}
	return
}

delete_media :: proc(actor_id: i64, name: string) -> string {
	if actor_id <= 0 do return "Not signed in."
	if !valid_upload_name(name) do return "Image not found."
	if _, _, is_var := is_variant_file(name); is_var do return "Image not found."
	if !storage_exists(name) do return "Image not found."
	if !can_manage_media(actor_id, name) do return "You can only manage your own media."
	if upload_in_use(name) do return "Image is still in use."
	if !storage_delete(name) do return "Could not delete image."
	for def in UPLOAD_VARIANT_DEFS {
		if vname, ok := variant_file_name(name, def.label); ok {
			if storage_exists(vname) do _ = storage_delete(vname)
		}
	}
	stmt := db_prepare("DELETE FROM media_meta WHERE name = ?1")
	if stmt != nil {
		stmt_bind_text(stmt, 1, name)
		_ = sqlite3_step(stmt)
		_ = sqlite3_finalize(stmt)
	}
	record_audit(actor_id, "media_delete", "upload", 0, name)
	return ""
}

read_upload :: proc(name: string) -> (data: []u8, content_type: string, ok: bool) {
	if !valid_upload_name(name) do return nil, "", false
	ext := upload_ext(name)
	if ext != "png" && ext != "jpg" && ext != "jpeg" && ext != "webp" && ext != "gif" do return nil, "", false
	bytes, rok := storage_read(name)
	if !rok do return nil, "", false
	return bytes, upload_content_type_for_name(name), true
}
