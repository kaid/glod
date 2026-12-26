#+build !js
package app

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import server "huginn:server"

@(init)
cli_register :: proc "contextless" () {
	context = runtime.default_context()
	server.set_cli_handler(cli_main)
}

cli_user_reset_password :: proc(args: []string) -> bool {
	if len(args) < 5 {
		fmt.eprintln("usage: muninn user reset-password <username> <new-password>")
		return false
	}
	username := strings.trim_space(args[3])
	new_password := args[4]
	db_path_resolved := db_path()
	user, ok := find_user_by_username(username)
	if !ok {
		fmt.eprintfln("muninn user reset-password: user %q not found in %s (set MUNINN_DB or run with the service environment)", username, db_path_resolved)
		return false
	}
	if len(new_password) < PASSWORD_MIN_LENGTH {
		fmt.eprintfln("muninn user reset-password: password must be at least %d characters", PASSWORD_MIN_LENGTH)
		return false
	}
	stmt := db_prepare("UPDATE users SET password_hash = ?1 WHERE id = ?2")
	if stmt == nil {
		fmt.eprintln("muninn user reset-password: database error")
		return false
	}
	stmt_bind_text(stmt, 1, make_password_record(new_password))
	_ = sqlite3_bind_int64(stmt, 2, user.id)
	step := sqlite3_step(stmt)
	_ = sqlite3_finalize(stmt)
	if step != SQLITE_DONE {
		fmt.eprintln("muninn user reset-password: could not update password")
		return false
	}
	revoke_user_sessions(user.id)
	record_audit(user.id, "password_change", "user", user.id)
	fmt.printfln("password reset for %s in %s", user.username, db_path_resolved)
	return true
}

cli_init :: proc(args: []string) -> bool {
	_ = args
	base := runtime_config()
	env_or :: proc(name, fallback: string) -> string {
		v := strings.trim_space(os.get_env(name, context.allocator))
		if len(v) > 0 do return v
		return fallback
	}
	env_bool_or :: proc(name: string, fallback: bool) -> bool {
		v := strings.to_lower(strings.trim_space(os.get_env(name, context.allocator)), context.allocator)
		if len(v) == 0 do return fallback
		if v == "0" || v == "false" || v == "no" || v == "off" do return false
		return true
	}
	cfg := base
	cfg.site_name = env_or("MUNINN_SITE_NAME", base.site_name)
	cfg.base_url = env_or("MUNINN_BASE_URL", base.base_url)
	cfg.site_tagline = env_or("MUNINN_SITE_TAGLINE", base.site_tagline)
	cfg.site_description = env_or("MUNINN_SITE_DESCRIPTION", base.site_description)
	cfg.comments_enabled = env_bool_or("MUNINN_COMMENTS_ENABLED", base.comments_enabled)
	cfg.claps_enabled = env_bool_or("MUNINN_CLAPS_ENABLED", base.claps_enabled)
	cfg.analytics_enabled = env_bool_or("MUNINN_ANALYTICS_ENABLED", base.analytics_enabled)
	cfg.prefetch_enabled = env_bool_or("MUNINN_PREFETCH_ENABLED", base.prefetch_enabled)
	cfg.registration_mode = normalize_registration_mode(env_or("MUNINN_REGISTRATION_MODE", base.registration_mode))
	cfg.public_theme = normalize_public_theme(env_or("MUNINN_PUBLIC_THEME", base.public_theme))
	cfg.locale = normalize_locale(env_or("MUNINN_LOCALE", base.locale))
	cfg.db = env_or("MUNINN_DB", len(base.db) > 0 ? base.db : "muninn.db")
	cfg.uploads = env_or("MUNINN_UPLOADS", len(base.uploads) > 0 ? base.uploads : "uploads")
	cfg.storage_backend = storage_backend()
	ep, bucket, region, access, secret, prefix, public_base := s3_config()
	cfg.s3_endpoint = ep
	cfg.s3_bucket = bucket
	cfg.s3_region = region
	cfg.s3_access_key = access
	cfg.s3_secret_key = secret
	cfg.s3_prefix = prefix
	cfg.s3_public_base = public_base
	err := setup_initialize_schema(cfg)
	if len(err) > 0 {
		fmt.eprintfln("muninn init: %s", err)
		return false
	}
	fmt.printfln("initialized %s without a bootstrap admin account", db_path())
	return true
}

cli_assets_sync :: proc(args: []string) -> bool {
	if len(args) < 3 || args[2] != "sync" {
		fmt.eprintln("usage: muninn assets sync")
		return false
	}
	count, err := theme_cdn_sync()
	if len(err) > 0 {
		fmt.eprintfln("assets sync failed: %s", err)
		return false
	}
	fmt.printfln("synced %d theme assets to CDN storage", count)
	return true
}

cli_main :: proc(args: []string) -> bool {
	if len(args) < 2 do return false
	if args[1] == "init" {
		if !cli_init(args) do os.exit(1)
		return true
	}
	if args[1] == "assets" {
		if !cli_assets_sync(args) do os.exit(1)
		return true
	}
	if args[1] == "user" {
		if len(args) < 3 {
			fmt.eprintln("usage: muninn user reset-password <username> <new-password>")
			return true
		}
		if args[2] != "reset-password" {
			fmt.eprintfln("muninn user: unknown command %q", args[2])
			return true
		}
		if !cli_user_reset_password(args) do os.exit(1)
		return true
	}
	return false
}
