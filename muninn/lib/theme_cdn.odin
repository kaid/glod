#+build !js
package app

import "core:fmt"
import "core:os"
import "core:strings"
import server "huginn:server"

// Optional CDN/S3 serving for compile-time theme static assets.
// Theme packages and embedded theme assets stay build-time immutable: the CLI
// `assets sync` command uploads them under content-versioned object keys, and
// rendered URLs point at the configured public CDN base. Without a CDN base,
// URLs stay app-relative and the embedded server fallback serves them.

Theme_CDN_Object :: struct {
	key:          string,
	content_type: string,
	data:         []u8,
}

theme_cdn_base :: proc() -> string {
	base := strings.trim_space(os.get_env("MUNINN_THEME_CDN_BASE", context.allocator))
	if len(base) == 0 && storage_is_object() {
		base = strings.trim_space(s3_current().public_base)
	}
	if len(base) == 0 do return ""
	return strings.trim_right(storage_with_scheme(base), "/")
}

theme_package_object_name :: proc(path, version: string) -> string {
	rel := strings.trim_left(path, "/")
	if len(version) == 0 do return rel
	dot := strings.last_index_byte(rel, '.')
	slash := strings.last_index_byte(rel, '/')
	if dot > slash {
		return fmt.tprintf("%s.%s%s", rel[:dot], version, rel[dot:])
	}
	return fmt.tprintf("%s.%s", rel, version)
}

theme_public_asset_url :: proc(path: string, version := "") -> string {
	base := theme_cdn_base()
	if len(base) == 0 {
		if len(version) > 0 do return fmt.tprintf("%s?v=%s", path, version)
		return path
	}
	if strings.has_prefix(path, "/themes/") || strings.has_prefix(path, "/theme-packages/") {
		return strings.concatenate([]string{base, "/", theme_package_object_name(path, version)}, context.allocator)
	}
	return path
}

theme_asset_url :: proc(path: string) -> string {
	if ver, ok := server.asset_version(path); ok do return theme_public_asset_url(path, ver)
	return asset_url(path)
}

theme_cdn_manifest :: proc() -> []Theme_CDN_Object {
	out := make([dynamic]Theme_CDN_Object, 0, 16)
	for path in server.asset_paths() {
		if !strings.has_prefix(path, "/theme-packages/") do continue
		version, vok := server.asset_version(path)
		if !vok do continue
		data, dok := server.asset_content(path)
		if !dok do continue
		append(&out, Theme_CDN_Object{
			key = theme_package_object_name(path, version),
			content_type = theme_asset_content_type(path),
			data = data,
		})
	}
	for opt in list_themes() {
		slug := opt.slug
		if !is_embedded_theme(slug) do continue
		cache := theme_runtime_get(slug)
		if len(cache.err) > 0 || len(cache.hash) == 0 do continue
		append(&out, Theme_CDN_Object{
			key = fmt.tprintf("themes/%s/%s/theme.css", slug, cache.hash),
			content_type = "text/css; charset=utf-8",
			data = transmute([]u8)cache.css,
		})
		emb, eok := embedded_theme_get(slug)
		if !eok do continue
		for asset in emb.assets {
			if asset.path == "theme.css" do continue
			append(&out, Theme_CDN_Object{
				key = fmt.tprintf("themes/%s/%s/%s", slug, cache.hash, asset.path),
				content_type = theme_asset_content_type(asset.path),
				data = asset.content,
			})
		}
	}
	return out[:]
}

theme_cdn_sync :: proc() -> (count: int, err: string) {
	if len(theme_cdn_base()) == 0 do return 0, "theme CDN base is not configured (set MUNINN_THEME_CDN_BASE or object storage public base)"
	if !storage_is_object() do return 0, "theme CDN sync requires s3 or qingstor storage backend"
	cfg := s3_current()
	if len(cfg.endpoint) == 0 || len(cfg.bucket) == 0 || len(cfg.access_key) == 0 || len(cfg.secret_key) == 0 {
		return 0, "object storage endpoint, bucket, access key and secret key are required"
	}
	for obj in theme_cdn_manifest() {
		status, _, ok := s3_signed_request("PUT", obj.key, "", obj.data, obj.content_type)
		if !ok || (status != 200 && status != 201 && status != 204) {
			return count, fmt.tprintf("failed to upload %s (HTTP %d)", obj.key, status)
		}
		count += 1
	}
	return count, ""
}
