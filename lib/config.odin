#+build !js
package app

import "base:runtime"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

// Unified environment-driven runtime configuration for Muninn.
// Precedence: explicit environment variables > muninn.toml runtime config > defaults.

Runtime_Config :: struct {
	setup_complete: bool,
	site_name:      string,
	site_tagline:   string,
	site_description: string,
	comments_enabled: bool,
	prefetch_enabled: bool,
	registration_mode: string,
	base_url:       string,
	db:             string,
	uploads:        string,
	session_file:   string,
	storage_backend: string,
	s3_endpoint:    string,
	s3_bucket:      string,
	s3_region:      string,
	s3_access_key:  string,
	s3_secret_key:  string,
	s3_prefix:      string,
	s3_public_base: string,
}

g_runtime_cfg: Runtime_Config
g_runtime_cfg_loaded: bool

trimmed_env :: proc(name, fallback: string) -> string {
	v := strings.trim_space(os.get_env(name, context.allocator))
	if len(v) == 0 do return fallback
	return v
}

config_file_path :: proc() -> string {
	return trimmed_env("MUNINN_CONFIG", "muninn.toml")
}

config_unquote :: proc(v: string) -> string {
	s := strings.trim_space(v)
	if len(s) >= 2 && s[0] == '"' && s[len(s) - 1] == '"' {
		b := strings.builder_make()
		i := 1
		for i < len(s) - 1 {
			if s[i] == '\\' && i + 1 < len(s) - 1 {
				i += 1
				switch s[i] {
				case 'n': strings.write_byte(&b, '\n')
				case 't': strings.write_byte(&b, '\t')
				case: strings.write_byte(&b, s[i])
				}
				i += 1
				continue
			}
			strings.write_byte(&b, s[i])
			i += 1
		}
		return strings.to_string(b)
	}
	return s
}

runtime_config_raw :: proc() -> Runtime_Config {
	cfg := Runtime_Config{
		site_name = "Muninn",
		comments_enabled = true,
		prefetch_enabled = true,
		registration_mode = "open",
		db = "muninn.db",
		uploads = "uploads",
		session_file = "muninn_sessions.tsv",
		storage_backend = "filesystem",
		s3_prefix = "",
	}
	path := config_file_path()
	heap := runtime.heap_allocator()
	data, err := os.read_entire_file(path, heap)
	if err != nil do return cfg
	defer delete(data, heap)
	lines, _ := strings.split_lines(string(data))
	for line in lines {
		t := strings.trim_space(line)
		if len(t) == 0 || t[0] == '#' || t[0] == '[' do continue
		eq := strings.index_byte(t, '=')
		if eq <= 0 do continue
		key := strings.trim_space(t[:eq])
		val_raw := config_unquote(t[eq + 1:])
		val := strings.clone(val_raw, heap)
		switch key {
		case "setup_complete": cfg.setup_complete = strings.equal_fold(val, "true") || val == "1"
		case "site_name": if len(val) > 0 do cfg.site_name = strings.clone(val, heap)
		case "site_tagline": cfg.site_tagline = strings.clone(val, heap)
		case "site_description": cfg.site_description = strings.clone(val, heap)
		case "comments_enabled": cfg.comments_enabled = strings.equal_fold(val, "true") || val == "1"
		case "prefetch_enabled": cfg.prefetch_enabled = strings.equal_fold(val, "true") || val == "1"
		case "registration_mode": if len(val) > 0 do cfg.registration_mode = strings.clone(normalize_registration_mode(val), heap)
		case "base_url": if len(val) > 0 do cfg.base_url = strings.clone(val, heap)
		case "db": if len(val) > 0 do cfg.db = strings.clone(val, heap)
		case "uploads": if len(val) > 0 do cfg.uploads = strings.clone(val, heap)
		case "session_file": if len(val) > 0 do cfg.session_file = strings.clone(val, heap)
		case "storage_backend": if len(val) > 0 do cfg.storage_backend = strings.clone(val, heap)
		case "s3_endpoint": cfg.s3_endpoint = strings.clone(val, heap)
		case "s3_bucket": cfg.s3_bucket = strings.clone(val, heap)
		case "s3_region": cfg.s3_region = strings.clone(val, heap)
		case "s3_access_key": cfg.s3_access_key = strings.clone(val, heap)
		case "s3_secret_key": cfg.s3_secret_key = strings.clone(val, heap)
		case "s3_prefix": cfg.s3_prefix = strings.clone(val, heap)
		case "s3_public_base": cfg.s3_public_base = strings.clone(val, heap)
		}
	}
	return cfg
}

runtime_config :: proc() -> Runtime_Config {
	if !g_runtime_cfg_loaded {
		g_runtime_cfg = runtime_config_raw()
		g_runtime_cfg_loaded = true
	}
	return g_runtime_cfg
}

invalidate_runtime_config :: proc() {
	g_runtime_cfg_loaded = false
}

cfg_escape :: proc(s: string) -> string {
	b := strings.builder_make()
	for i in 0..<len(s) {
		switch s[i] {
		case '"': strings.write_string(&b, "\\\"")
		case '\\': strings.write_string(&b, "\\\\")
		case '\n': strings.write_string(&b, "\\n")
		case: strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

save_runtime_config :: proc(cfg: Runtime_Config) -> bool {
	b := strings.builder_make()
	strings.write_string(&b, "# Muninn runtime configuration (written by /setup)\n")
	strings.write_string(&b, "setup_complete = ")
	strings.write_string(&b, cfg.setup_complete ? "true" : "false")
	strings.write_byte(&b, '\n')
	write_kv :: proc(b: ^strings.Builder, key, value: string) {
		strings.write_string(b, key)
		strings.write_string(b, " = \"")
		strings.write_string(b, cfg_escape(value))
		strings.write_string(b, "\"\n")
	}
	write_kv(&b, "site_name", cfg.site_name)
	write_kv(&b, "site_tagline", cfg.site_tagline)
	write_kv(&b, "site_description", cfg.site_description)
	write_kv(&b, "comments_enabled", cfg.comments_enabled ? "true" : "false")
	write_kv(&b, "prefetch_enabled", cfg.prefetch_enabled ? "true" : "false")
	write_kv(&b, "registration_mode", normalize_registration_mode(cfg.registration_mode))
	write_kv(&b, "base_url", cfg.base_url)
	write_kv(&b, "db", cfg.db)
	write_kv(&b, "uploads", cfg.uploads)
	write_kv(&b, "session_file", cfg.session_file)
	write_kv(&b, "storage_backend", cfg.storage_backend)
	write_kv(&b, "s3_endpoint", cfg.s3_endpoint)
	write_kv(&b, "s3_bucket", cfg.s3_bucket)
	write_kv(&b, "s3_region", cfg.s3_region)
	write_kv(&b, "s3_access_key", cfg.s3_access_key)
	write_kv(&b, "s3_secret_key", cfg.s3_secret_key)
	write_kv(&b, "s3_prefix", cfg.s3_prefix)
	write_kv(&b, "s3_public_base", cfg.s3_public_base)
	path := config_file_path()
	err := os.write_entire_file(path, strings.to_string(b))
	if err != nil do return false
	invalidate_runtime_config()
	return true
}

setup_complete :: proc() -> bool {
	skip := strings.to_lower(trimmed_env("MUNINN_SKIP_SETUP", "0"), context.allocator)
	if skip == "1" || skip == "true" || skip == "yes" do return true
	return runtime_config().setup_complete
}

site_name :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_SITE_NAME", context.allocator))
	if len(env) > 0 do return env
	cfg := runtime_config()
	if len(cfg.site_name) > 0 do return cfg.site_name
	return "Muninn"
}

site_tagline :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_SITE_TAGLINE", context.allocator))
	if len(env) > 0 do return env
	return runtime_config().site_tagline
}

site_description :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_SITE_DESCRIPTION", context.allocator))
	if len(env) > 0 do return env
	return runtime_config().site_description
}

comments_enabled :: proc() -> bool {
	env := strings.to_lower(strings.trim_space(os.get_env("MUNINN_COMMENTS_ENABLED", context.allocator)), context.allocator)
	if len(env) > 0 {
		if env == "0" || env == "false" || env == "no" || env == "off" do return false
		return true
	}
	return runtime_config().comments_enabled
}

prefetch_enabled :: proc() -> bool {
	env := strings.to_lower(strings.trim_space(os.get_env("MUNINN_PREFETCH_ENABLED", context.allocator)), context.allocator)
	if len(env) > 0 {
		if env == "0" || env == "false" || env == "no" || env == "off" do return false
		return true
	}
	return runtime_config().prefetch_enabled
}

registration_mode :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_REGISTRATION_MODE", context.allocator))
	if len(env) > 0 do return normalize_registration_mode(env)
	return normalize_registration_mode(runtime_config().registration_mode)
}

base_url :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_BASE_URL", context.allocator))
	if len(env) > 0 do return env
	cfg := runtime_config()
	return cfg.base_url
}

db_path :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_DB", context.allocator))
	if len(env) > 0 do return env
	cfg := runtime_config()
	if len(cfg.db) > 0 do return cfg.db
	return "muninn.db"
}

uploads_dir :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_UPLOADS", context.allocator))
	if len(env) > 0 do return env
	cfg := runtime_config()
	if len(cfg.uploads) > 0 do return cfg.uploads
	return "uploads"
}

session_file_path :: proc() -> string {
	if v := strings.trim_space(os.get_env("HUGINN_SESSION_FILE", context.allocator)); len(v) > 0 do return v
	if v := strings.trim_space(os.get_env("MUNINN_SESSION_FILE", context.allocator)); len(v) > 0 do return v
	cfg := runtime_config()
	if len(cfg.session_file) > 0 do return cfg.session_file
	return "muninn_sessions.tsv"
}

storage_backend :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_STORAGE_BACKEND", context.allocator))
	if len(env) > 0 do return strings.to_lower(env, context.allocator)
	cfg := runtime_config()
	if len(cfg.storage_backend) > 0 do return strings.to_lower(cfg.storage_backend, context.allocator)
	return "filesystem"
}

s3_config :: proc() -> (endpoint, bucket, region, access_key, secret_key, prefix, public_base: string) {
	cfg := runtime_config()
	env_env :: proc(name, fallback: string) -> string {
		v := strings.trim_space(os.get_env(name, context.allocator))
		if len(v) > 0 do return v
		return fallback
	}
	return env_env("MUNINN_S3_ENDPOINT", cfg.s3_endpoint),
		env_env("MUNINN_S3_BUCKET", cfg.s3_bucket),
		env_env("MUNINN_S3_REGION", len(cfg.s3_region) > 0 ? cfg.s3_region : "us-east-1"),
		env_env("MUNINN_S3_ACCESS_KEY", cfg.s3_access_key),
		env_env("MUNINN_S3_SECRET_KEY", cfg.s3_secret_key),
		env_env("MUNINN_S3_PREFIX", cfg.s3_prefix),
		env_env("MUNINN_S3_PUBLIC_BASE", cfg.s3_public_base)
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

setup_defaults :: proc() -> (site_name, base_url, db, backend, s3_endpoint, s3_bucket, s3_region, s3_access_key, s3_prefix: string) {
	cfg := runtime_config()
	backend = storage_backend()
	return cfg.site_name,
		cfg.base_url,
		db_path(),
		backend,
		cfg.s3_endpoint,
		cfg.s3_bucket,
		cfg.s3_region,
		cfg.s3_access_key,
		cfg.s3_prefix
}
