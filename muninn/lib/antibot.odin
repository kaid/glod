#+build !js
package app

import "base:runtime"
import "core:fmt"
import server "huginn:server"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"

ANTIBOT_DEFAULT_PATTERNS :: "claudebot\nanthropic\ngptbot\nchatgpt-user\noai-searchbot\nccbot\nperplexitybot\ngoogle-extended\nbytespider\namazonbot\nmeta-externalagent\ncohere-ai\nclaude-web\ndiffbot\nomgili\nimg2dataset\nbot\ncrawler\nspider\nslurp\nscrapy\npython-requests\nheadlesschrome\nsemrushbot\nahrefsbot\nmj12bot\ndotbot"
ANTIBOT_DEFAULT_ALLOW :: "googlebot\nbingbot\nbaiduspider\nduckduckbot\nyandexbot\napplebot\nsogou\n360spider"

anti_bot_env_enabled :: proc() -> bool {
	v := strings.to_lower(strings.trim_space(os.get_env("MUNINN_BLOCK_BOTS", context.allocator)), context.allocator)
	return v == "1" || v == "true" || v == "yes" || v == "on"
}

anti_bot_parse_int :: proc(raw: string, fallback, lo, hi: int) -> (value: int, ok: bool) {
	t := strings.trim_space(raw)
	if len(t) == 0 do return fallback, true
	v, ok_int := strconv.parse_int(t)
	if !ok_int do return fallback, false
	if v < lo || v > hi do return fallback, false
	return v, true
}

anti_bot_settings :: proc() -> Anti_Bot_Settings {
	env_forced := anti_bot_env_enabled()
	enabled := env_forced || setting_bool("anti_bot_enabled", false)
	block := setting_app("anti_bot_block_patterns", ANTIBOT_DEFAULT_PATTERNS)
	allow := setting_app("anti_bot_allow_patterns", ANTIBOT_DEFAULT_ALLOW)
	rate_enabled := setting_bool("anti_bot_rate_enabled", false)
	reqs := 120
	if v, ok := anti_bot_parse_int(setting_app("anti_bot_rate_requests", ""), 120, 1, 100000); ok do reqs = v
	win := 60
	if v, ok := anti_bot_parse_int(setting_app("anti_bot_rate_window", ""), 60, 1, 86400); ok do win = v
	trust_proxy := setting_bool("anti_bot_trust_proxy", true)
	noindex := setting_bool("anti_bot_noindex", env_forced)
	robots_txt := setting_app("anti_bot_robots_txt", "")
	return Anti_Bot_Settings{
		enabled = enabled,
		block_patterns = block,
		allow_patterns = allow,
		rate_enabled = rate_enabled,
		rate_requests = reqs,
		rate_window = win,
		trust_proxy = trust_proxy,
		noindex = noindex,
		robots_txt = robots_txt,
		env_forced = env_forced,
	}
}

anti_bot_robots_txt :: proc(s: Anti_Bot_Settings) -> string {
	custom := strings.trim_space(s.robots_txt)
	if len(custom) > 0 {
		if strings.has_suffix(custom, "\n") do return custom
		return strings.concatenate([]string{custom, "\n"}, context.allocator)
	}
	if s.enabled do return "User-agent: *\nDisallow: /\n"
	return "User-agent: *\nAllow: /\n"
}

anti_bot_is_sep :: proc(c: u8) -> bool {
	return c == ',' || c == ';' || c == '\n' || c == '\r' || c == '\t'
}

anti_bot_ua_matches_any :: proc(patterns_raw, ua_low: string) -> bool {
	if len(patterns_raw) == 0 || len(ua_low) == 0 do return false
	start := 0
	for i in 0..=len(patterns_raw) {
		if i == len(patterns_raw) || anti_bot_is_sep(patterns_raw[i]) {
			token := strings.trim_space(patterns_raw[start:i])
			start = i + 1
			if len(token) == 0 do continue
			low := strings.to_lower(token, context.temp_allocator)
			if strings.contains(ua_low, low) do return true
		}
	}
	return false
}

anti_bot_ua_blocked :: proc(s: Anti_Bot_Settings, ua: string) -> bool {
	if len(strings.trim_space(ua)) == 0 do return false
	ua_low := strings.to_lower(ua, context.temp_allocator)
	if anti_bot_ua_matches_any(s.allow_patterns, ua_low) do return false
	return anti_bot_ua_matches_any(s.block_patterns, ua_low)
}

anti_bot_header_value :: proc(req: ^server.Request, name: string) -> string {
	v, ok := server.header_get(req.headers, name)
	if !ok do return ""
	return strings.trim_space(v)
}

anti_bot_ip_looks_valid :: proc(ip: string) -> bool {
	if len(ip) == 0 || len(ip) > 64 do return false
	for i in 0..<len(ip) {
		c := ip[i]
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F') || c == '.' || c == ':' || c == '[' || c == ']'
		if !ok do return false
	}
	return true
}

client_ip_for_request :: proc(req: ^server.Request, trust_proxy := true) -> string {
	if req == nil do return ""
	if trust_proxy {
		if v := anti_bot_header_value(req, "CF-Connecting-IP"); anti_bot_ip_looks_valid(v) do return v
		if v := anti_bot_header_value(req, "X-Real-IP"); anti_bot_ip_looks_valid(v) do return v
		xff := anti_bot_header_value(req, "X-Forwarded-For")
		if len(xff) > 0 {
			first := xff
			if comma := strings.index_byte(xff, ','); comma >= 0 do first = xff[:comma]
			first = strings.trim_space(first)
			if anti_bot_ip_looks_valid(first) do return first
		}
	}
	if len(req.remote_addr) > 0 && anti_bot_ip_looks_valid(req.remote_addr) do return req.remote_addr
	return ""
}

anti_bot_client_ip :: proc(req: ^server.Request, trust_proxy: bool) -> string {
	return client_ip_for_request(req, trust_proxy)
}

anti_bot_path_rate_limited :: proc(path: string) -> bool {
	if len(path) == 0 do return false
	skip_prefixes := [?]string{
		"/workspace", "/api/", "/fragments/", "/uploads/", "/themes/", "/theme-packages/", "/ext-assets/", "/partners/",
		"/setup", "/healthz", "/robots.txt", "/favicon.ico", "/site-icon.svg", "/runes.css", "/huginn.js", "/app.wasm",
		"/icons.svg", "/andvari.js", "/bootstrap.js", "/branding.js", "/interactions.js", "/analytics.js",
		"/analytics-ui.js", "/media.js", "/presence.js", "/presence-list.js", "/admin-stories.js", "/setup.js",
	}
	for p in skip_prefixes do if strings.has_prefix(path, p) do return false
	return true
}

Anti_Bot_Bucket :: struct {
	window_start: i64,
	count:        int,
}

@(private = "file")
g_ab_buckets: map[string]Anti_Bot_Bucket
@(private = "file")
g_ab_mutex: sync.Mutex
@(private = "file")
g_ab_last_prune: i64

@(private = "file")
anti_bot_prune_locked :: proc(now: i64, window: int, force: bool) {
	if len(g_ab_buckets) == 0 do return
	expired := make([dynamic]string, context.temp_allocator)
	for k, b in g_ab_buckets {
		if now - b.window_start >= i64(window) do append(&expired, k)
	}
	heap := runtime.heap_allocator()
	for k in expired {
		if del_key, del_val := delete_key(&g_ab_buckets, k); len(del_key) > 0 {
			_ = del_val
			delete(del_key, heap)
		}
	}
	if force || len(g_ab_buckets) > 8192 {
		for k in g_ab_buckets do delete(k, heap)
		delete(g_ab_buckets)
		g_ab_buckets = make(map[string]Anti_Bot_Bucket, heap)
	}
}

anti_bot_rate_check :: proc(ip: string, limit, window: int) -> (limited: bool, retry_after: int) {
	if len(ip) == 0 || limit <= 0 || window <= 0 do return false, 0
	now := time.time_to_unix(time.now())
	sync.mutex_lock(&g_ab_mutex)
	if g_ab_buckets == nil do g_ab_buckets = make(map[string]Anti_Bot_Bucket, runtime.heap_allocator())
	if now - g_ab_last_prune >= 30 || len(g_ab_buckets) > 8192 {
		anti_bot_prune_locked(now, window, len(g_ab_buckets) > 8192)
		g_ab_last_prune = now
	}
	b, found := g_ab_buckets[ip]
	if !found || now - b.window_start >= i64(window) {
		b = Anti_Bot_Bucket{window_start = now, count = 0}
		key := strings.clone(ip, runtime.heap_allocator())
		g_ab_buckets[key] = b
	}
	b.count += 1
	g_ab_buckets[ip] = b
	limited = b.count > limit
	elapsed := now - b.window_start
	retry_after = int(i64(window) - elapsed)
	if retry_after < 1 do retry_after = 1
	sync.mutex_unlock(&g_ab_mutex)
	return limited, retry_after
}

anti_bot_normalize_patterns :: proc(raw: string) -> (clean: string, err: string) {
	b := strings.builder_make()
	count := 0
	start := 0
	for i in 0..=len(raw) {
		if i == len(raw) || anti_bot_is_sep(raw[i]) {
			token := strings.to_lower(strings.trim_space(raw[start:i]), context.allocator)
			start = i + 1
			if len(token) == 0 do continue
			if len(token) > 64 do return "", "UA patterns must be 64 characters or shorter."
			count += 1
			if count > 64 do return "", "Too many UA patterns (max 64)."
			if strings.builder_len(b) > 0 do strings.write_byte(&b, '\n')
			strings.write_string(&b, token)
		}
	}
	if len(raw) > 4000 do return "", "UA pattern list is too long."
	return strings.to_string(b), ""
}

update_anti_bot_settings :: proc(actor_id: i64, enabled: bool, block_patterns, allow_patterns: string, rate_enabled: bool, rate_requests_raw, rate_window_raw: string, trust_proxy, noindex: bool, robots_txt: string) -> string {
	actor, ok := find_user_by_id(actor_id)
	if !ok || !is_admin_role(actor.role) do return "Only admins can change anti-scraping settings."
	block_clean, berr := anti_bot_normalize_patterns(block_patterns)
	if len(berr) > 0 do return berr
	allow_clean, aerr := anti_bot_normalize_patterns(allow_patterns)
	if len(aerr) > 0 do return aerr
	reqs, req_ok := anti_bot_parse_int(rate_requests_raw, 120, 1, 100000)
	if !req_ok do return "Requests per window must be a positive integer (1–100000)."
	win, win_ok := anti_bot_parse_int(rate_window_raw, 60, 1, 86400)
	if !win_ok do return "Rate limit window must be between 1 and 86400 seconds."
	robots := strings.trim_space(robots_txt)
	if len(robots) > 4096 do return "robots.txt content is too long (max 4096 characters)."
	all_ok := true
	all_ok = setting_put("anti_bot_enabled", enabled ? "true" : "false") && all_ok
	all_ok = setting_put("anti_bot_block_patterns", block_clean) && all_ok
	all_ok = setting_put("anti_bot_allow_patterns", allow_clean) && all_ok
	all_ok = setting_put("anti_bot_rate_enabled", rate_enabled ? "true" : "false") && all_ok
	all_ok = setting_put("anti_bot_rate_requests", fmt.tprintf("%d", reqs)) && all_ok
	all_ok = setting_put("anti_bot_rate_window", fmt.tprintf("%d", win)) && all_ok
	all_ok = setting_put("anti_bot_trust_proxy", trust_proxy ? "true" : "false") && all_ok
	all_ok = setting_put("anti_bot_noindex", noindex ? "true" : "false") && all_ok
	all_ok = setting_put("anti_bot_robots_txt", robots) && all_ok
	if !all_ok do return "Could not write anti-scraping settings."
	record_audit(actor_id, "settings_update", "settings", 0, "anti_bot")
	return ""
}
