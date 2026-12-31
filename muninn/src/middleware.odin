package app

import "core:fmt"
import "core:strings"
import "core:time"
import app "muninn:lib"
import ext "muninn:ext"
import server "huginn:server"
import telemetry_mw "huginn:telemetry/middleware"
import telemetry "huginn:telemetry"

before_request :: proc(req: ^server.Request, res: ^server.Response) -> bool {
	telemetry_mw.configure(app.telemetry_enabled())
	telemetry_mw.request_begin(req)
	app.ensure_runtime()
	server.set_local(req, "locale", app.site_locale())
	ab := app.anti_bot_settings()
	if strings.equal_fold(req.path, "/robots.txt") {
		server.respond_text(res, 200, app.anti_bot_robots_txt(ab), "text/plain; charset=utf-8")
		return true
	}
	if ab.enabled && !strings.equal_fold(req.path, "/healthz") {
		ua, _ := server.header_get(req.headers, "User-Agent")
		if app.anti_bot_ua_blocked(ab, ua) {
			server.respond_text(res, 403, "forbidden")
			return true
		}
		if ab.rate_enabled && (req.method == .GET || req.method == .HEAD) && app.anti_bot_path_rate_limited(req.path) {
			ip := app.anti_bot_client_ip(req, ab.trust_proxy)
			if len(ip) > 0 {
				if limited, retry_after := app.anti_bot_rate_check(ip, ab.rate_requests, ab.rate_window); limited {
					server.set_header(res, "Retry-After", app.i64_string(i64(retry_after)))
					server.respond_text(res, 429, "too many requests")
					return true
				}
			}
		}
	}
	app.analytics_before_request(req)
	publish_span := telemetry.begin_child_named("jobs.publish_due")
	app.publish_due_stories()
	telemetry.span_end(publish_span)
	if !server.guard_same_origin(req, res) do return true

	if !app.setup_complete() {
		allowed := strings.equal_fold(req.path, "/setup") || strings.equal_fold(req.path, "/healthz") ||
			strings.equal_fold(req.path, "/runes.css") ||
			strings.equal_fold(req.path, "/huginn.js") || strings.equal_fold(req.path, "/app.wasm") ||
			strings.equal_fold(req.path, "/icons.svg") || strings.equal_fold(req.path, "/andvari.js") || strings.equal_fold(req.path, "/bootstrap.js") || strings.equal_fold(req.path, "/branding.js") || strings.equal_fold(req.path, "/site-icon.svg") || strings.equal_fold(req.path, "/favicon.ico") || strings.equal_fold(req.path, "/setup.js") || strings.equal_fold(req.path, "/presence.js") || strings.equal_fold(req.path, "/presence-list.js") || strings.equal_fold(req.path, "/admin-stories.js")
		if !allowed {
			if req.method == .GET || req.method == .HEAD {
				server.respond_redirect(res, "/setup")
			} else {
				server.respond_json(res, 503, `{"ok":false,"error":"setup required"}`)
			}
			return true
		}
	}
	if app.setup_complete() {
		email_span := telemetry.begin_child_named("email.drain")
		app.start_email_worker()
		app.drain_email_outbox()
		telemetry.span_end(email_span)
	}
	if strings.has_prefix(req.path, "/fragments/") {
		if frag, fok := server.header_get(req.headers, "X-Huginn-Fragment"); !fok || frag != "1" {
			server.respond_text(res, 404, "not found")
			return true
		}
	}

	session_span := telemetry.begin_child_named("auth.session")
	if uid_raw, ok := server.session_store_get(req, app.SESSION_COOKIE); ok && len(uid_raw) > 0 {
		if uid, iok := app.parse_i64(uid_raw); iok {
			if user, uok := app.find_user_by_id(uid); uok && !user.disabled {
				server.set_local(req, "uid", app.i64_string(user.id))
				server.set_local(req, "username", user.username)
				server.set_local(req, "display_name", user.display_name)
				server.set_local(req, "role", user.role)
			}
		}
	}
	telemetry.span_end(session_span)
	uid_now := app.parse_i64_or_zero(server.get_local(req, "uid"))
	role_now := server.get_local(req, "role")
	if ext.run_middleware_phase(.After_Session, req, res, uid_now, role_now) do return true

	logged_in := len(server.get_local(req, "uid")) > 0
	if len(server.get_local(req, "uid")) > 0 {
		if strings.equal_fold(req.path, "/login") || strings.equal_fold(req.path, "/register") {
			server.respond_redirect(res, "/")
			return true
		}
	}
	if ext.run_middleware_phase(.Before_Dispatch, req, res, uid_now, role_now) do return true
	if ext.dispatch_routes(req, res, uid_now, role_now) do return true
	if ext.resolve_request_path(req, res, uid_now, role_now) do return true
	// Public profile pages are retired from core: extensions can still claim /u/*
	// via register_route (handled above); legacy links fall back to home.
	if strings.has_prefix(req.path, "/u/") {
		server.respond_redirect(res, "/", 301)
		return true
	}
	theme_span := telemetry.begin_child_named("theme.dispatch")
	theme_handled := app.setup_complete() && app.theme_handle_request(req, res)
	telemetry.span_end(theme_span)
	if theme_handled do return true
	role := server.get_local(req, "role")
	workspace_path := strings.has_prefix(req.path, "/workspace")
	needs_auth := workspace_path
	if needs_auth && !logged_in {
		server.respond_redirect(res, "/login")
		return true
	}
	if workspace_path && logged_in {
		if req.path == "/workspace" || req.path == "/workspace/" {
			target := "/workspace/stories"
			if len(req.query) > 0 do target = strings.concatenate([]string{target, "?", req.query}, context.allocator)
			server.respond_redirect(res, target)
			return true
		}
		admin_only := strings.has_prefix(req.path, "/workspace/settings") || strings.has_prefix(req.path, "/workspace/audit") || strings.has_prefix(req.path, "/workspace/analytics")
		staff_only := admin_only || strings.has_prefix(req.path, "/workspace/overview") || strings.has_prefix(req.path, "/workspace/comments") || strings.has_prefix(req.path, "/workspace/reports") || strings.has_prefix(req.path, "/workspace/tags") || strings.has_prefix(req.path, "/workspace/pages")
		if admin_only && !app.is_admin_role(role) {
			server.respond_redirect(res, "/workspace/stories")
			return true
		}
		if staff_only && !app.is_staff_role(role) {
			server.respond_redirect(res, "/workspace/stories")
			return true
		}
		if ext.dispatch_workspace_pages(req, res, uid_now, role) do return true
	}
	if telemetry_mw.handle_request(req, res) do return true
	return false
}

after_response :: proc(req: ^server.Request, res: ^server.Response) {
	telemetry_mw.request_end(req, res)
	ab_after := app.anti_bot_settings()
	if ab_after.enabled && ab_after.noindex do server.set_header(res, "X-Robots-Tag", "noindex, nofollow")
	server.set_header(res, "X-Content-Type-Options", "nosniff")
	server.set_header(res, "X-Frame-Options", "DENY")
	server.set_header(res, "Referrer-Policy", "strict-origin-when-cross-origin")
	server.set_header(res, "Permissions-Policy", "camera=(), microphone=(), geolocation=()")
	frame_sources := ext.csp_frame_sources()
	frame_src := "frame-src 'none'"
	if len(frame_sources) > 0 {
		fb := strings.builder_make()
		strings.write_string(&fb, "frame-src 'self'")
		for source in frame_sources {
			strings.write_byte(&fb, ' ')
			strings.write_string(&fb, source)
		}
		frame_src = strings.to_string(fb)
	}
	csp := strings.concatenate([]string{
		"default-src 'self'; img-src 'self' data: blob: https: http:; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'; script-src-attr 'none'; connect-src 'self'; font-src 'self'; media-src 'self'; worker-src 'self'; manifest-src 'self'; object-src 'none'; base-uri 'self'; form-action 'self'; ",
		frame_src,
		"; frame-ancestors 'none'",
	}, context.allocator)
	server.set_header(res, "Content-Security-Policy", csp)
	if strings.has_prefix(app.base_url(), "https://") {
		server.set_header(res, "Strict-Transport-Security", "max-age=31536000; includeSubDomains")
	}
	if app.request_log_enabled() {
		fmt.printf("{\"ts\":%d,\"method\":\"%v\",\"path\":\"%s\",\"status\":%d}\n", time.time_to_unix(time.now()), req.method, app.json_escape(req.path), res.status)
	}
	app.analytics_after_response(req, res)
	uid_now := app.parse_i64_or_zero(server.get_local(req, "uid"))
	role_now := server.get_local(req, "role")
	_ = ext.run_middleware_phase(.After_Response, req, res, uid_now, role_now)
}
