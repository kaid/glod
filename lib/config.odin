#+build !js
package app

import "core:os"
import "core:strconv"
import "core:strings"

// Unified environment-driven runtime configuration for Muninn.
// All values have safe local-development defaults; production deployment can
// override them without code changes.

trimmed_env :: proc(name, fallback: string) -> string {
	v := strings.trim_space(os.get_env(name, context.allocator))
	if len(v) == 0 do return fallback
	return v
}

site_name :: proc() -> string {
	return trimmed_env("MUNINN_SITE_NAME", "Muninn")
}

base_url :: proc() -> string {
	return trimmed_env("MUNINN_BASE_URL", "")
}

db_path :: proc() -> string {
	return trimmed_env("MUNINN_DB", "muninn.db")
}

uploads_dir :: proc() -> string {
	return trimmed_env("MUNINN_UPLOADS", "uploads")
}

session_file_path :: proc() -> string {
	if v := strings.trim_space(os.get_env("HUGINN_SESSION_FILE", context.allocator)); len(v) > 0 do return v
	return trimmed_env("MUNINN_SESSION_FILE", "muninn_sessions.tsv")
}

max_upload_bytes :: proc() -> int {
	raw := trimmed_env("MUNINN_MAX_UPLOAD_BYTES", "5242880")
	v, ok := strconv.parse_i64(raw)
	if !ok || v < 1024 do return 5 * 1024 * 1024
	if v > 64 * 1024 * 1024 do return 64 * 1024 * 1024
	return int(v)
}

request_log_enabled :: proc() -> bool {
	v := strings.to_lower(trimmed_env("MUNINN_LOG_REQUESTS", "0"), context.allocator)
	return v == "1" || v == "true" || v == "yes"
}
