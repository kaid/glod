#+build !js
package app

import "base:runtime"
import "core:fmt"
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
	claps_enabled:    bool,
	analytics_enabled: bool,
	prefetch_enabled: bool,
	registration_mode: string,
	public_theme:    string,
	locale:          string,
	base_url:       string,
	db:             string,
	uploads:        string,
	storage_backend: string,
	s3_endpoint:    string,
	s3_bucket:      string,
	s3_region:      string,
	s3_access_key:  string,
	s3_secret_key:  string,
	s3_prefix:      string,
	s3_public_base: string,
	smtp_host:      string,
	smtp_port:      string,
	smtp_user:      string,
	smtp_password:  string,
	smtp_from:      string,
	smtp_tls:       string,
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
		claps_enabled = true,
		analytics_enabled = true,
		prefetch_enabled = true,
		registration_mode = "open",
		public_theme = "neobrutalism",
		locale = "en",
		db = "muninn.db",
		uploads = "uploads",
		storage_backend = "filesystem",
		s3_prefix = "",
		smtp_port = "587",
		smtp_tls = "starttls",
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
		case "claps_enabled": cfg.claps_enabled = strings.equal_fold(val, "true") || val == "1"
		case "analytics_enabled": cfg.analytics_enabled = strings.equal_fold(val, "true") || val == "1"
		case "prefetch_enabled": cfg.prefetch_enabled = strings.equal_fold(val, "true") || val == "1"
		case "registration_mode": if len(val) > 0 do cfg.registration_mode = strings.clone(normalize_registration_mode(val), heap)
		case "public_theme": if len(val) > 0 do cfg.public_theme = strings.clone(normalize_public_theme(val), heap)
		case "locale": if len(val) > 0 do cfg.locale = strings.clone(normalize_locale(val), heap)
		case "base_url": if len(val) > 0 do cfg.base_url = strings.clone(val, heap)
		case "db": if len(val) > 0 do cfg.db = strings.clone(val, heap)
		case "uploads": if len(val) > 0 do cfg.uploads = strings.clone(val, heap)
		case "storage_backend": if len(val) > 0 do cfg.storage_backend = strings.clone(val, heap)
		case "s3_endpoint": cfg.s3_endpoint = strings.clone(val, heap)
		case "s3_bucket": cfg.s3_bucket = strings.clone(val, heap)
		case "s3_region": cfg.s3_region = strings.clone(val, heap)
		case "s3_access_key": cfg.s3_access_key = strings.clone(val, heap)
		case "s3_secret_key": cfg.s3_secret_key = strings.clone(val, heap)
		case "s3_prefix": cfg.s3_prefix = strings.clone(val, heap)
		case "s3_public_base": cfg.s3_public_base = strings.clone(val, heap)
		case "smtp_host": cfg.smtp_host = strings.clone(val, heap)
		case "smtp_port": if len(val) > 0 do cfg.smtp_port = strings.clone(val, heap)
		case "smtp_user": cfg.smtp_user = strings.clone(val, heap)
		case "smtp_password": cfg.smtp_password = strings.clone(val, heap)
		case "smtp_from": cfg.smtp_from = strings.clone(val, heap)
		case "smtp_tls": if len(val) > 0 do cfg.smtp_tls = strings.clone(normalize_smtp_tls(val), heap)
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

save_bootstrap_config :: proc(cfg: Runtime_Config) -> bool {
	b := strings.builder_make()
	strings.write_string(&b, "# Muninn bootstrap configuration (db, uploads, storage/secrets).\n")
	strings.write_string(&b, "# Site settings, themes and sessions live in SQLite.\n")
	write_kv :: proc(b: ^strings.Builder, key, value: string) {
		strings.write_string(b, key)
		strings.write_string(b, " = \"")
		strings.write_string(b, cfg_escape(value))
		strings.write_string(b, "\"\n")
	}
	write_kv(&b, "db", cfg.db)
	write_kv(&b, "uploads", cfg.uploads)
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
	_ = os.chmod(path, {.Read_User, .Write_User})
	invalidate_runtime_config()
	return true
}

app_setting :: proc(key: string, fallback: string) -> string {
	if v, ok := setting_get(key); ok do return v
	return fallback
}

setup_complete :: proc() -> bool {
	skip := strings.to_lower(trimmed_env("MUNINN_SKIP_SETUP", "0"), context.allocator)
	if skip == "1" || skip == "true" || skip == "yes" do return true
	cfg := runtime_config()
	return setting_bool("setup_complete", cfg.setup_complete)
}

site_name :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_SITE_NAME", context.allocator))
	if len(env) > 0 do return env
	cfg := runtime_config()
	name := app_setting("site_name", cfg.site_name)
	if len(name) > 0 do return name
	return "Muninn"
}

site_year :: proc() -> int {
	return time.year(time.now())
}

site_tagline :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_SITE_TAGLINE", context.allocator))
	if len(env) > 0 do return env
	return app_setting("site_tagline", runtime_config().site_tagline)
}

site_description :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_SITE_DESCRIPTION", context.allocator))
	if len(env) > 0 do return env
	return app_setting("site_description", runtime_config().site_description)
}

comments_enabled :: proc() -> bool {
	env := strings.to_lower(strings.trim_space(os.get_env("MUNINN_COMMENTS_ENABLED", context.allocator)), context.allocator)
	if len(env) > 0 {
		if env == "0" || env == "false" || env == "no" || env == "off" do return false
		return true
	}
	cfg := runtime_config()
	return setting_bool("comments_enabled", cfg.comments_enabled)
}

claps_enabled :: proc() -> bool {
	env := strings.to_lower(strings.trim_space(os.get_env("MUNINN_CLAPS_ENABLED", context.allocator)), context.allocator)
	if len(env) > 0 {
		if env == "0" || env == "false" || env == "no" || env == "off" do return false
		return true
	}
	cfg := runtime_config()
	return setting_bool("claps_enabled", cfg.claps_enabled)
}

analytics_enabled :: proc() -> bool {
	env := strings.to_lower(strings.trim_space(os.get_env("MUNINN_ANALYTICS_ENABLED", context.allocator)), context.allocator)
	if len(env) > 0 {
		if env == "0" || env == "false" || env == "no" || env == "off" do return false
		return true
	}
	cfg := runtime_config()
	return setting_bool("analytics_enabled", cfg.analytics_enabled)
}

block_bots_enabled :: proc() -> bool {
	env := strings.to_lower(strings.trim_space(os.get_env("MUNINN_BLOCK_BOTS", context.allocator)), context.allocator)
	return env == "1" || env == "true" || env == "yes" || env == "on"
}

// Matches crawler/scraper user agents for the opt-in bot block used on
// non-public deployments (staging/preview).
bot_user_agent :: proc(ua: string) -> bool {
	if len(strings.trim_space(ua)) == 0 do return false
	low := strings.to_lower(ua, context.allocator)
	markers := [?]string{"bot", "crawler", "spider", "slurp", "yisou", "bytespider", "headlesschrome", "python-requests", "scrapy", "semrush", "ahrefs", "mj12", "dotbot"}
	for m in markers {
		if strings.contains(low, m) do return true
	}
	return false
}

prefetch_enabled :: proc() -> bool {
	env := strings.to_lower(strings.trim_space(os.get_env("MUNINN_PREFETCH_ENABLED", context.allocator)), context.allocator)
	if len(env) > 0 {
		if env == "0" || env == "false" || env == "no" || env == "off" do return false
		return true
	}
	cfg := runtime_config()
	return setting_bool("prefetch_enabled", cfg.prefetch_enabled)
}

registration_mode :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_REGISTRATION_MODE", context.allocator))
	if len(env) > 0 do return normalize_registration_mode(env)
	cfg := runtime_config()
	return normalize_registration_mode(app_setting("registration_mode", cfg.registration_mode))
}

normalize_public_theme :: proc(raw: string) -> string {
	v := strings.to_lower(strings.trim_space(raw), context.allocator)
	switch v {
	case "", "default", "neobrutalism": return "neobrutalism"
	case "swiss": return "swiss"
	case "marathon": return "marathon"
	}
	return v
}


site_locale :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_LOCALE", context.allocator))
	if len(env) > 0 do return normalize_locale(env)
	cfg := runtime_config()
	return normalize_locale(app_setting("locale", cfg.locale))
}

public_theme :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_PUBLIC_THEME", context.allocator))
	if len(env) > 0 do return normalize_public_theme(env)
	cfg := runtime_config()
	return normalize_public_theme(app_setting("public_theme", cfg.public_theme))
}

base_url :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_BASE_URL", context.allocator))
	if len(env) > 0 do return env
	cfg := runtime_config()
	return app_setting("base_url", cfg.base_url)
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

storage_backend :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_STORAGE_BACKEND", context.allocator))
	if len(env) > 0 do return strings.to_lower(env, context.allocator)
	// Legacy Exound deployments configure QingStor only through QINGSTOR_*.
	if len(strings.trim_space(os.get_env("QINGSTOR_ACCESS_KEY", context.allocator))) > 0 {
		return "qingstor"
	}
	cfg := runtime_config()
	if len(cfg.storage_backend) > 0 do return strings.to_lower(cfg.storage_backend, context.allocator)
	return "filesystem"
}

storage_is_object :: proc() -> bool {
	b := storage_backend()
	return b == "s3" || b == "qingstor"
}

storage_with_scheme :: proc(url: string) -> string {
	u := strings.trim_space(url)
	if len(u) == 0 || strings.contains(u, "://") do return u
	if strings.has_prefix(u, "//") do return strings.concatenate([]string{"https:", u}, context.allocator)
	return strings.concatenate([]string{"https://", u}, context.allocator)
}

s3_config :: proc() -> (endpoint, bucket, region, access_key, secret_key, prefix, public_base: string) {
	cfg := runtime_config()
	env_env :: proc(name, fallback: string) -> string {
		v := strings.trim_space(os.get_env(name, context.allocator))
		if len(v) > 0 do return v
		return fallback
	}
	backend := storage_backend()
	if backend == "qingstor" {
		zone_fallback := len(strings.trim_space(cfg.s3_region)) > 0 ? strings.trim_space(cfg.s3_region) : "pek3b"
		zone := env_env("MUNINN_S3_REGION", env_env("QINGSTOR_ZONE", zone_fallback))
		default_endpoint := fmt.aprintf("https://s3.%s.qsstor.com", zone)
		endpoint = storage_with_scheme(env_env("MUNINN_S3_ENDPOINT", env_env("QINGSTOR_ENDPOINT", len(strings.trim_space(cfg.s3_endpoint)) > 0 ? cfg.s3_endpoint : default_endpoint)))
		bucket = env_env("MUNINN_S3_BUCKET", env_env("QINGSTOR_BUCKET", cfg.s3_bucket))
		region = zone
		access_key = env_env("MUNINN_S3_ACCESS_KEY", env_env("QINGSTOR_ACCESS_KEY", cfg.s3_access_key))
		secret_key = env_env("MUNINN_S3_SECRET_KEY", env_env("QINGSTOR_SECRET_KEY", cfg.s3_secret_key))
		prefix = env_env("MUNINN_S3_PREFIX", env_env("QINGSTOR_PREFIX", cfg.s3_prefix))
		public_base = storage_with_scheme(env_env("MUNINN_S3_PUBLIC_BASE", env_env("QINGSTOR_HOST", cfg.s3_public_base)))
		return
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

telemetry_enabled :: proc() -> bool {
	v := strings.to_lower(trimmed_env("MUNINN_TELEMETRY", "0"), context.allocator)
	return v == "1" || v == "true" || v == "yes"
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

normalize_smtp_tls :: proc(raw: string) -> string {
	switch strings.to_lower(strings.trim_space(raw), context.allocator) {
	case "ssl", "smtps", "tls": return "ssl"
	case "none", "plain", "off", "insecure": return "none"
	}
	return "starttls"
}

// Stored SMTP settings (DB settings with muninn.toml fallback).
smtp_stored_config :: proc() -> (host, port, user, password, from_addr, tls_mode: string) {
	cfg := runtime_config()
	host = app_setting("smtp_host", cfg.smtp_host)
	port = app_setting("smtp_port", cfg.smtp_port)
	user = app_setting("smtp_user", cfg.smtp_user)
	password = app_setting("smtp_password", cfg.smtp_password)
	from_addr = app_setting("smtp_from", cfg.smtp_from)
	tls_mode = normalize_smtp_tls(app_setting("smtp_tls", cfg.smtp_tls))
	return
}

// Effective SMTP settings: environment variables override DB/file settings.
smtp_config :: proc() -> (host, port, user, password, from_addr, tls_mode: string) {
	host, port, user, password, from_addr, tls_mode = smtp_stored_config()
	env_env :: proc(name, fallback: string) -> string {
		v := strings.trim_space(os.get_env(name, context.allocator))
		if len(v) > 0 do return v
		return fallback
	}
	host = env_env("MUNINN_SMTP_HOST", host)
	port = env_env("MUNINN_SMTP_PORT", port)
	user = env_env("MUNINN_SMTP_USER", user)
	password = env_env("MUNINN_SMTP_PASSWORD", password)
	from_addr = env_env("MUNINN_SMTP_FROM", from_addr)
	tls_mode = normalize_smtp_tls(env_env("MUNINN_SMTP_TLS", tls_mode))
	if len(port) == 0 {
		switch tls_mode {
		case "ssl": port = "465"
		case "none": port = "25"
		case: port = "587"
		}
	}
	if len(from_addr) == 0 && len(host) > 0 do from_addr = "no-reply@localhost"
	return
}

smtp_configured :: proc() -> bool {
	host, _, _, _, _, _ := smtp_config()
	return len(strings.trim_space(host)) > 0
}

smtp_summary :: proc() -> string {
	host, port, _, _, from_addr, tls_mode := smtp_config()
	if len(host) == 0 do return "Local outbox (SMTP not configured)"
	mode_label := tls_mode == "ssl" ? "SMTPS" : (tls_mode == "none" ? "plain SMTP" : "STARTTLS")
	return fmt.aprintf("%s:%s (%s) from %s", host, port, mode_label, from_addr)
}


