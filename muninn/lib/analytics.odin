// Privacy-friendly visitor analytics: server-side pageviews from middleware,
// small client behavior events from /api/analytics/beacon, and SQLite rollups.
// Raw IP addresses are never stored; country is coarse (CF-IPCountry) and
// visitors are identified by an opaque first-party cookie.
#+build !js
package app

import "core:c"
import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import geo "huginn:geo"
import server "huginn:server"
import ext "../ext"

ANALYTICS_VISITOR_COOKIE :: "muninn_vid"
ANALYTICS_SESSION_COOKIE :: "muninn_asid"
ANALYTICS_VISITOR_MAX_AGE :: 31536000
ANALYTICS_SESSION_MAX_AGE :: 1800
ANALYTICS_RETENTION_DAYS :: 90

@(private = "file")
g_analytics_ticks: int

analytics_geo_provider :: proc() -> string {
	p := strings.to_lower(strings.trim_space(os.get_env("MUNINN_GEO_PROVIDER", context.allocator)), context.allocator)
	if len(p) == 0 do return "auto"
	return p
}

analytics_trust_cf_headers :: proc() -> bool {
	v := strings.to_lower(strings.trim_space(os.get_env("MUNINN_TRUST_CF_HEADERS", context.allocator)), context.allocator)
	if len(v) == 0 do return true
	return !(v == "0" || v == "false" || v == "no" || v == "off")
}

anti_bot_geo_country_valid :: proc(code: string) -> bool {
	if len(code) != 2 do return false
	for i in 0..<2 {
		if code[i] < 'A' || code[i] > 'Z' do return false
	}
	return true
}

analytics_country :: proc(req: ^server.Request) -> string {
	if req == nil do return ""
	provider := analytics_geo_provider()
	if provider == "off" || provider == "none" do return ""
	// Cloudflare headers are only consulted in auto/cloudflare modes. Behind a
	// non-Cloudflare proxy (or direct), registered extension resolvers provide
	// the country from a local GeoIP database or another lookup.
	if provider == "auto" || provider == "cloudflare" {
		if analytics_trust_cf_headers() {
			res := geo.resolve_country(geo.cloudflare_resolver(), req)
			if anti_bot_geo_country_valid(res.country) do return res.country
		}
	}
	if provider == "auto" || provider == "plugin" || provider == "database" || provider == "mmdb" {
		for def in ext.list_geo_resolvers() {
			if def.resolve == nil do continue
			res := def.resolve(req)
			if anti_bot_geo_country_valid(res.country) do return res.country
		}
	}
	return ""
}

@(private = "file")
g_analytics_db: ^SQLite3
@(private = "file")
g_analytics_db_ready: bool

analytics_db_path :: proc() -> string {
	env := strings.trim_space(os.get_env("MUNINN_ANALYTICS_DB", context.allocator))
	if len(env) > 0 do return env
	p := db_path()
	if slash := strings.last_index_byte(p, '/'); slash >= 0 {
		return strings.concatenate([]string{p[:slash + 1], "analytics.db"}, context.allocator)
	}
	return "analytics.db"
}

@(private = "file")
analytics_db_ensure :: proc() -> bool {
	if g_analytics_db_ready && g_analytics_db != nil do return true
	path := analytics_db_path()
	cpath, _ := strings.clone_to_cstring(path, context.allocator)
	if sqlite3_open_v2(cpath, &g_analytics_db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK || g_analytics_db == nil {
		g_analytics_db = nil
		return false
	}
	_ = sqlite3_busy_timeout(g_analytics_db, 10000)
	pragma := "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA temp_store=MEMORY;"
	cpragma, _ := strings.clone_to_cstring(pragma, context.allocator)
	perrmsg: cstring
	if sqlite3_exec(g_analytics_db, cpragma, nil, nil, &perrmsg) != SQLITE_OK {
		if perrmsg != nil do sqlite3_free(rawptr(perrmsg))
	}
	schema := `
CREATE TABLE IF NOT EXISTS analytics_pageviews (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts INTEGER NOT NULL,
  day TEXT NOT NULL,
  path TEXT NOT NULL,
  visitor TEXT NOT NULL DEFAULT '',
  session TEXT NOT NULL DEFAULT '',
  referrer_host TEXT NOT NULL DEFAULT '',
  utm_source TEXT NOT NULL DEFAULT '',
  utm_medium TEXT NOT NULL DEFAULT '',
  utm_campaign TEXT NOT NULL DEFAULT '',
  country TEXT NOT NULL DEFAULT '',
  device TEXT NOT NULL DEFAULT '',
  duration_ms INTEGER NOT NULL DEFAULT 0,
  is_bot INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_analytics_pv_ts ON analytics_pageviews(ts);
CREATE INDEX IF NOT EXISTS idx_analytics_pv_day ON analytics_pageviews(day, path);
CREATE INDEX IF NOT EXISTS idx_analytics_pv_visitor ON analytics_pageviews(visitor, ts);
CREATE TABLE IF NOT EXISTS analytics_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts INTEGER NOT NULL,
  day TEXT NOT NULL,
  visitor TEXT NOT NULL DEFAULT '',
  session TEXT NOT NULL DEFAULT '',
  path TEXT NOT NULL,
  event TEXT NOT NULL,
  target TEXT NOT NULL DEFAULT '',
  value INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_analytics_ev_ts ON analytics_events(ts);
CREATE INDEX IF NOT EXISTS idx_analytics_ev_day ON analytics_events(day, event);
`
	csql, _ := strings.clone_to_cstring(schema, context.allocator)
	errmsg: cstring
	if sqlite3_exec(g_analytics_db, csql, nil, nil, &errmsg) != SQLITE_OK {
		if errmsg != nil do sqlite3_free(rawptr(errmsg))
		_ = sqlite3_close(g_analytics_db)
		g_analytics_db = nil
		return false
	}
	g_analytics_db_ready = true
	return true
}

@(private = "file")
analytics_db_prepare :: proc(sql: string) -> ^SQLite3_Stmt {
	if !analytics_db_ensure() do return nil
	csql, _ := strings.clone_to_cstring(sql, context.allocator)
	stmt: ^SQLite3_Stmt
	if sqlite3_prepare_v2(g_analytics_db, csql, -1, &stmt, nil) != SQLITE_OK do return nil
	return stmt
}

@(private = "file")
analytics_new_id :: proc() -> string {
	rnd: [16]u8
	crypto.rand_bytes(rnd[:])
	return hex_encode(rnd[:])
}

@(private = "file")
analytics_identity :: proc(req: ^server.Request, res: ^server.Response) -> (visitor, session: string) {
	visitor = server.cookie_get(req, ANALYTICS_VISITOR_COOKIE)
	if len(visitor) == 0 || len(visitor) > 64 {
		visitor = analytics_new_id()
		if res != nil {
			server.set_cookie(res, ANALYTICS_VISITOR_COOKIE, visitor, server.Cookie_Options{
				path      = "/",
				max_age   = ANALYTICS_VISITOR_MAX_AGE,
				http_only = true,
				secure    = session_cookie_secure(),
				same_site = "Lax",
			})
		}
	}
	session = server.cookie_get(req, ANALYTICS_SESSION_COOKIE)
	if len(session) == 0 || len(session) > 64 {
		session = analytics_new_id()
		if res != nil {
			server.set_cookie(res, ANALYTICS_SESSION_COOKIE, session, server.Cookie_Options{
				path      = "/",
				max_age   = ANALYTICS_SESSION_MAX_AGE,
				http_only = true,
				secure    = session_cookie_secure(),
				same_site = "Lax",
			})
		}
	}
	return visitor, session
}

@(private = "file")
analytics_dnt :: proc(req: ^server.Request) -> bool {
	if req == nil do return false
	if v, ok := server.header_get(req.headers, "DNT"); ok && strings.trim_space(v) == "1" do return true
	if v, ok := server.header_get(req.headers, "Sec-GPC"); ok && strings.trim_space(v) == "1" do return true
	return false
}

@(private = "file")
analytics_prefetch :: proc(req: ^server.Request) -> bool {
	if req == nil do return false
	if v, ok := server.header_get(req.headers, "X-Huginn-Prefetch"); ok && strings.trim_space(v) == "1" do return true
	if v, ok := server.header_get(req.headers, "X-Huginn-Navigation"); ok && strings.trim_space(v) == "1" do return true
	if v, ok := server.header_get(req.headers, "X-Huginn-Fragment"); ok && strings.trim_space(v) == "1" do return true
	if v, ok := server.header_get(req.headers, "Sec-Purpose"); ok && strings.contains(strings.to_lower(v, context.allocator), "prefetch") do return true
	if v, ok := server.header_get(req.headers, "Purpose"); ok && strings.contains(strings.to_lower(v, context.allocator), "prefetch") do return true
	if v, ok := server.header_get(req.headers, "X-Moz"); ok && strings.equal_fold(strings.trim_space(v), "prefetch") do return true
	return false
}

@(private = "file")
analytics_is_bot :: proc(ua: string) -> bool {
	if len(strings.trim_space(ua)) == 0 do return true
	low := strings.to_lower(ua, context.allocator)
	bots := [?]string{"bot", "crawler", "spider", "slurp", "bingpreview", "facebookexternalhit", "twitterbot", "headlesschrome", "curl/", "wget/", "libwww", "python-requests"}
	for b in bots do if strings.contains(low, b) do return true
	return false
}

@(private = "file")
analytics_device :: proc(ua: string) -> string {
	low := strings.to_lower(ua, context.allocator)
	if strings.contains(low, "ipad") || strings.contains(low, "tablet") do return "tablet"
	if strings.contains(low, "mobi") || strings.contains(low, "android") || strings.contains(low, "iphone") do return "mobile"
	return "desktop"
}

@(private = "file")
analytics_path_allowed :: proc(path: string) -> bool {
	if len(path) == 0 || path[0] != '/' || len(path) > 200 do return false
	if strings.contains(path, "?") || strings.contains(path, "#") do return false
	skip_prefixes := [?]string{"/workspace", "/api/", "/fragments/", "/setup", "/login", "/register", "/forgot-password", "/reset-password", "/verify-email", "/uploads/", "/themes/", "/theme-packages/", "/__huginn_"}
	for p in skip_prefixes do if strings.has_prefix(path, p) do return false
	skip_exact := [?]string{"/healthz", "/feed.xml", "/sitemap.xml", "/favicon.ico", "/site-icon.svg", "/runes.css", "/huginn.js", "/app.wasm", "/icons.svg", "/andvari.js", "/bootstrap.js", "/branding.js", "/interactions.js", "/pages.js", "/editor.js", "/setup.js", "/presence.js", "/presence-list.js", "/admin-stories.js", "/media.js", "/telemetry-ui.js", "/analytics.js", "/analytics-ui.js"}
	for p in skip_exact do if strings.equal_fold(path, p) do return false
	return path == "/" || strings.has_prefix(path, "/story/") || strings.has_prefix(path, "/tag/") || strings.has_prefix(path, "/u/") || strings.has_prefix(path, "/p/")
}

@(private = "file")
analytics_referrer_host :: proc(req: ^server.Request) -> string {
	ref, ok := server.header_get(req.headers, "Referer")
	if !ok do return ""
	r := strings.trim_space(ref)
	if len(r) == 0 do return ""
	start := 0
	if i := strings.index(r, "://"); i >= 0 do start = i + 3
	rest := r[start:]
	if slash := strings.index_byte(rest, '/'); slash >= 0 do rest = rest[:slash]
	if q := strings.index_byte(rest, '?'); q >= 0 do rest = rest[:q]
	if at := strings.index_byte(rest, '@'); at >= 0 do rest = rest[at + 1:]
	// drop port for IPv4/hostname; keep IPv6 bracket form simple
	if colon := strings.last_index_byte(rest, ':'); colon >= 0 && strings.index_byte(rest, ']') < 0 {
		rest = rest[:colon]
	}
	host := strings.to_lower(rest, context.allocator)
	if len(host) == 0 || len(host) > 120 do return ""
	if host == "localhost" || host == "127.0.0.1" || strings.has_suffix(host, ".localhost") do return ""
	if req_host, hok := server.header_get(req.headers, "Host"); hok {
		rh := strings.to_lower(strings.trim_space(req_host), context.allocator)
		if colon := strings.last_index_byte(rh, ':'); colon >= 0 && strings.index_byte(rh, ']') < 0 do rh = rh[:colon]
		if host == rh do return ""
	}
	return strings.clone(host, context.allocator)
}

@(private = "file")
analytics_query_value :: proc(query, key: string) -> string {
	pos := 0
	for pos <= len(query) {
		end := strings.index_byte(query[pos:], '&')
		if end < 0 do end = len(query) - pos
		part := query[pos:pos + end]
		eq := strings.index_byte(part, '=')
		k := eq >= 0 ? part[:eq] : part
		if k == key {
			v := eq >= 0 ? part[eq + 1:] : ""
			return theme_url_decode(v)
		}
		pos += end + 1
	}
	return ""
}

@(private = "file")
analytics_day_string :: proc(t: time.Time) -> string {
	dt, ok := time.time_to_datetime(t)
	if !ok do return ""
	return fmt.tprintf("%04d-%02d-%02d", int(dt.year), int(dt.month), int(dt.day))
}

@(private = "file")
analytics_clean_text :: proc(raw: string, max_len: int) -> string {
	b := strings.builder_make()
	for i in 0..<len(raw) {
		if strings.builder_len(b) >= max_len do break
		ch := raw[i]
		if ch < 32 || ch == 127 do continue
		if ch == ' ' || ch == '_' || ch == '-' || ch == '.' || ch == ':' || ch == '/' || ch == '@' || ch == '=' || ch == ',' || ch == '+' || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') {
			strings.write_byte(&b, ch)
		}
	}
	return strings.to_string(b)
}

// Called once at the start of every request; records a monotonic tick in locals.
analytics_before_request :: proc(req: ^server.Request) {
	if req == nil do return
	if !analytics_enabled() || !setup_complete() do return
	server.set_local(req, "analytics_t0", i64_string(i64(time.tick_now()._nsec)))
}

@(private = "file")
analytics_prune_if_due :: proc(now: i64) {
	g_analytics_ticks += 1
	if g_analytics_ticks % 500 != 0 do return
	cutoff := now - i64(ANALYTICS_RETENTION_DAYS) * 86400
	for sql in ([2]string{"DELETE FROM analytics_pageviews WHERE ts < ?1", "DELETE FROM analytics_events WHERE ts < ?1"}) {
		stmt := analytics_db_prepare(sql)
		if stmt == nil do continue
		_ = sqlite3_bind_int64(stmt, 1, cutoff)
		_ = sqlite3_step(stmt)
		_ = sqlite3_finalize(stmt)
	}
}

analytics_after_response :: proc(req: ^server.Request, res: ^server.Response) {
	if req == nil || res == nil do return
	if !analytics_enabled() || !setup_complete() do return
	if req.method != .GET do return
	if res.status != 200 || res.stream do return
	if !analytics_path_allowed(req.path) do return
	if analytics_prefetch(req) || analytics_dnt(req) do return
	ua, _ := server.header_get(req.headers, "User-Agent")
	if analytics_is_bot(ua) do return
	if !analytics_db_ensure() do return
	visitor, session := analytics_identity(req, res)
	if len(visitor) == 0 || len(session) == 0 do return
	pv_key := strings.concatenate([]string{"apv:", visitor}, context.allocator)
	if rate_limited(pv_key, 120, 60) do return
	now := time.now()
	ts := time.time_to_unix(now)
	day := analytics_day_string(now)
	ref := analytics_referrer_host(req)
	utm_source := analytics_clean_text(analytics_query_value(req.query, "utm_source"), 64)
	utm_medium := analytics_clean_text(analytics_query_value(req.query, "utm_medium"), 64)
	utm_campaign := analytics_clean_text(analytics_query_value(req.query, "utm_campaign"), 64)
	country := analytics_country(req)
	device := analytics_device(ua)
	dur := i64(0)
	if t0_raw := server.get_local(req, "analytics_t0"); len(t0_raw) > 0 {
		if t0, ok := parse_i64(t0_raw); ok && t0 > 0 {
			dur = time.duration_nanoseconds(time.tick_diff(time.Tick{_nsec = t0}, time.tick_now())) / 1_000_000
			if dur < 0 do dur = 0
		}
	}
	stmt := analytics_db_prepare("INSERT INTO analytics_pageviews (ts, day, path, visitor, session, referrer_host, utm_source, utm_medium, utm_campaign, country, device, duration_ms, is_bot) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,0)")
	if stmt != nil {
		_ = sqlite3_bind_int64(stmt, 1, ts)
		stmt_bind_text(stmt, 2, day)
		stmt_bind_text(stmt, 3, req.path)
		stmt_bind_text(stmt, 4, visitor)
		stmt_bind_text(stmt, 5, session)
		stmt_bind_text(stmt, 6, ref)
		stmt_bind_text(stmt, 7, utm_source)
		stmt_bind_text(stmt, 8, utm_medium)
		stmt_bind_text(stmt, 9, utm_campaign)
		stmt_bind_text(stmt, 10, country)
		stmt_bind_text(stmt, 11, device)
		_ = sqlite3_bind_int64(stmt, 12, dur)
		_ = sqlite3_step(stmt)
		_ = sqlite3_finalize(stmt)
	}
	analytics_prune_if_due(ts)
}

// Record one client behavior event. Returns false for invalid/abusive requests.
analytics_record_event :: proc(req: ^server.Request, res: ^server.Response) -> bool {
	if req == nil || res == nil || !analytics_enabled() || !setup_complete() do return false
	if len(req.body) == 0 || len(req.body) > 2048 do return false
	if analytics_dnt(req) do return false
	event := strings.trim_space(theme_query_param(string(req.body), "event"))
	allowed := [?]string{"dwell", "scroll", "outbound", "click", "pageview"}
	valid_event := false
	for e in allowed do if event == e do valid_event = true
	if !valid_event do return false
	path := strings.trim_space(theme_query_param(string(req.body), "path"))
	if !analytics_path_allowed(path) do return false
	target := analytics_clean_text(strings.trim_space(theme_query_param(string(req.body), "target")), 80)
	value := parse_i64_or_zero(strings.trim_space(theme_query_param(string(req.body), "value")))
	if event == "scroll" {
		if value < 0 do value = 0
		if value > 100 do value = 100
	} else if event == "dwell" {
		if value < 0 do value = 0
		if value > 3600000 do value = 3600000
	} else {
		if value < 0 || value > 100000 do value = 0
	}
	if !analytics_db_ensure() do return false
	visitor, session := analytics_identity(req, res)
	if len(visitor) == 0 || len(session) == 0 do return false
	key := strings.concatenate([]string{"aev:", visitor}, context.allocator)
	if rate_limited(key, 120, 60) do return false
	now := time.now()
	day := analytics_day_string(now)
	ts := time.time_to_unix(now)
	ua, _ := server.header_get(req.headers, "User-Agent")
	if event == "pageview" {
		// Soft navigations (history.pushState / back-forward / fragment swaps) do
		// not reload the document, so the client reports them here instead.
		if analytics_is_bot(ua) do return false
		stmt := analytics_db_prepare("INSERT INTO analytics_pageviews (ts, day, path, visitor, session, referrer_host, utm_source, utm_medium, utm_campaign, country, device, duration_ms, is_bot) VALUES (?1,?2,?3,?4,?5,'','','','',?6,?7,0,0)")
		if stmt == nil do return false
		_ = sqlite3_bind_int64(stmt, 1, ts)
		stmt_bind_text(stmt, 2, day)
		stmt_bind_text(stmt, 3, path)
		stmt_bind_text(stmt, 4, visitor)
		stmt_bind_text(stmt, 5, session)
		stmt_bind_text(stmt, 6, analytics_country(req))
		stmt_bind_text(stmt, 7, analytics_device(ua))
		ok := sqlite3_step(stmt) == SQLITE_DONE
		_ = sqlite3_finalize(stmt)
		return ok
	}
	stmt := analytics_db_prepare("INSERT INTO analytics_events (ts, day, visitor, session, path, event, target, value) VALUES (?1,?2,?3,?4,?5,?6,?7,?8)")
	if stmt == nil do return false
	_ = sqlite3_bind_int64(stmt, 1, ts)
	stmt_bind_text(stmt, 2, day)
	stmt_bind_text(stmt, 3, visitor)
	stmt_bind_text(stmt, 4, session)
	stmt_bind_text(stmt, 5, path)
	stmt_bind_text(stmt, 6, event)
	stmt_bind_text(stmt, 7, target)
	_ = sqlite3_bind_int64(stmt, 8, value)
	ok := sqlite3_step(stmt) == SQLITE_DONE
	_ = sqlite3_finalize(stmt)
	return ok
}

analytics_days_from_query :: proc(query: string) -> int {
	days := 7
	v := theme_query_param(query, "days")
	if len(v) > 0 {
		if d, ok := parse_i64(v); ok do days = int(d)
	}
	if days < 1 do days = 1
	if days > 90 do days = 90
	return days
}

@(private = "file")
analytics_json_append :: proc(sb: ^strings.Builder, s: string) {
	strings.write_string(sb, json_escape(s))
}

@(private = "file")
analytics_append_rows :: proc(sb: ^strings.Builder, sql: string, since: i64, columns: int) {
	stmt := analytics_db_prepare(sql)
	if stmt == nil do return
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, since)
	first := true
	for sqlite3_step(stmt) == SQLITE_ROW {
		if !first do strings.write_byte(sb, ',')
		first = false
		strings.write_byte(sb, '[')
		for col in 0..<columns {
			if col > 0 do strings.write_byte(sb, ',')
			typ := sqlite3_column_type(stmt, c.int(col))
			if typ == SQLITE_TEXT {
				strings.write_byte(sb, '"')
				analytics_json_append(sb, stmt_col_text(stmt, c.int(col)))
				strings.write_byte(sb, '"')
			} else {
				fmt.sbprintf(sb, "%d", sqlite3_column_int64(stmt, c.int(col)))
			}
		}
		strings.write_byte(sb, ']')
	}
}

analytics_snapshot_json :: proc(days_in: int) -> string {
	days := days_in
	if days < 1 do days = 1
	if days > 90 do days = 90
	now := now_unix()
	since := now - i64(days) * 86400
	b := strings.builder_make()
	strings.write_string(&b, `{"ok":true,"days":`)
	fmt.sbprintf(&b, "%d", days)
	strings.write_string(&b, `,"generated_at":`)
	fmt.sbprintf(&b, "%d", now)
	// summary
	pv, uv, sess, ev := 0, 0, 0, 0
	if stmt := analytics_db_prepare("SELECT COUNT(*), COUNT(DISTINCT visitor), COUNT(DISTINCT session) FROM analytics_pageviews WHERE ts >= ?1 AND is_bot = 0"); stmt != nil {
		_ = sqlite3_bind_int64(stmt, 1, since)
		if sqlite3_step(stmt) == SQLITE_ROW {
			pv = int(sqlite3_column_int64(stmt, 0))
			uv = int(sqlite3_column_int64(stmt, 1))
			sess = int(sqlite3_column_int64(stmt, 2))
		}
		_ = sqlite3_finalize(stmt)
	}
	if stmt := analytics_db_prepare("SELECT COUNT(*) FROM analytics_events WHERE ts >= ?1"); stmt != nil {
		_ = sqlite3_bind_int64(stmt, 1, since)
		if sqlite3_step(stmt) == SQLITE_ROW do ev = int(sqlite3_column_int64(stmt, 0))
		_ = sqlite3_finalize(stmt)
	}
	strings.write_string(&b, `,"summary":{"pageviews":`)
	fmt.sbprintf(&b, "%d", pv)
	strings.write_string(&b, `,"visitors":`)
	fmt.sbprintf(&b, "%d", uv)
	strings.write_string(&b, `,"sessions":`)
	fmt.sbprintf(&b, "%d", sess)
	strings.write_string(&b, `,"events":`)
	fmt.sbprintf(&b, "%d", ev)
	strings.write_byte(&b, '}')
	strings.write_string(&b, `,"series":[`)
	analytics_append_rows(&b, "SELECT day, COUNT(*), COUNT(DISTINCT visitor) FROM analytics_pageviews WHERE ts >= ?1 AND is_bot = 0 GROUP BY day ORDER BY day ASC", since, 3)
	strings.write_string(&b, `],"pages":[`)
	analytics_append_rows(&b, "SELECT path, COUNT(*), COUNT(DISTINCT visitor) FROM analytics_pageviews WHERE ts >= ?1 AND is_bot = 0 GROUP BY path ORDER BY COUNT(*) DESC LIMIT 20", since, 3)
	strings.write_string(&b, `],"referrers":[`)
	analytics_append_rows(&b, "SELECT referrer_host, COUNT(*) FROM analytics_pageviews WHERE ts >= ?1 AND is_bot = 0 AND referrer_host != '' GROUP BY referrer_host ORDER BY COUNT(*) DESC LIMIT 15", since, 2)
	strings.write_string(&b, `],"countries":[`)
	analytics_append_rows(&b, "SELECT country, COUNT(*), COUNT(DISTINCT visitor) FROM analytics_pageviews WHERE ts >= ?1 AND is_bot = 0 AND country != '' GROUP BY country ORDER BY COUNT(*) DESC LIMIT 15", since, 3)
	strings.write_string(&b, `],"devices":[`)
	analytics_append_rows(&b, "SELECT device, COUNT(*) FROM analytics_pageviews WHERE ts >= ?1 AND is_bot = 0 AND device != '' GROUP BY device ORDER BY COUNT(*) DESC LIMIT 10", since, 2)
	strings.write_string(&b, `],"events":[`)
	analytics_append_rows(&b, "SELECT event, COUNT(*), COALESCE(CAST(AVG(value) AS INTEGER), 0) FROM analytics_events WHERE ts >= ?1 GROUP BY event ORDER BY COUNT(*) DESC LIMIT 15", since, 3)
	strings.write_string(&b, `],"clicks":[`)
	analytics_append_rows(&b, "SELECT target, COUNT(*) FROM analytics_events WHERE ts >= ?1 AND event IN ('click','outbound') AND target != '' GROUP BY target ORDER BY COUNT(*) DESC LIMIT 20", since, 2)
	strings.write_string(&b, `]}`)
	return strings.to_string(b)
}
