package review_ext

import "core:fmt"
import "core:strings"
import app "muninn:lib"
import ext "muninn:ext"
import server "huginn:server"

review_validate :: proc(data_json: string) -> string {
	if !strings.contains(data_json, "\"scores\"") do return "review module requires scores"
	return ""
}

review_render :: proc(ctx: ^ext.Render_Context, data_json: string) -> ext.Render_Result {
	b := strings.builder_make()
	strings.write_string(&b, `<aside class="review-radar" data-review-ext="1" data-module-id="`)
	strings.write_string(&b, ctx.module_id)
	strings.write_string(&b, `" data-placement="`)
	strings.write_string(&b, ctx.placement)
	strings.write_string(&b, `"><pre class="review-radar-data">`)
	strings.write_string(&b, data_json)
	strings.write_string(&b, `</pre></aside>`)
	return ext.Render_Result{html = strings.to_string(b)}
}

content_note_render :: proc(ctx: ^ext.Render_Context, data_json: string) -> ext.Render_Result {
	b := strings.builder_make()
	strings.write_string(&b, `<div class="content-note" data-content-ext="1" data-module-id="`)
	strings.write_string(&b, ctx.module_id)
	strings.write_string(&b, `">`)
	strings.write_string(&b, data_json)
	strings.write_string(&b, `</div>`)
	return ext.Render_Result{html = strings.to_string(b)}
}

ext_after_session :: proc(ctx: ^ext.Middleware_Context) -> ext.Middleware_Action {
	if ctx.req.path == "/ext-guard" && ctx.user_id == 0 {
		server.respond_redirect(ctx.res, "/login")
		return .Handled
	}
	server.set_local(ctx.req, "ext_after_session", "1")
	return .Continue
}

ext_after_response :: proc(ctx: ^ext.Middleware_Context) -> ext.Middleware_Action {
	server.set_header(ctx.res, "X-Ext-After", "yes")
	return .Continue
}

ext_route_hello :: proc(ctx: ^ext.Middleware_Context, params: []ext.Route_Param) {
	name := ""
	for p in params {
		if p.name == "name" do name = p.value
	}
	server.respond_text(ctx.res, 200, fmt.tprintf("hello %s uid=%d", name, ctx.user_id))
}

ext_route_guard :: proc(ctx: ^ext.Middleware_Context, params: []ext.Route_Param) {
	_ = params
	server.respond_text(ctx.res, 200, fmt.tprintf("guarded uid=%d marker=%s", ctx.user_id, server.get_local(ctx.req, "ext_after_session")))
}

ext_path_resolve :: proc(ctx: ^ext.Middleware_Context) -> ext.Path_Resolution {
	p := ctx.req.path
	if strings.has_prefix(p, "/articles/") {
		rest := p[len("/articles/"):]
		if len(rest) > 0 && strings.index_any(rest, "/?") < 0 {
			return ext.Path_Resolution{kind = .Rewrite, target = strings.concatenate([]string{"/story/", rest}, context.allocator)}
		}
	}
	if strings.has_prefix(p, "/pages/") {
		rest := p[len("/pages/"):]
		if len(rest) > 0 && strings.index_any(rest, "/?") < 0 {
			return ext.Path_Resolution{kind = .Rewrite, target = strings.concatenate([]string{"/p/", rest}, context.allocator)}
		}
	}
	if strings.has_prefix(p, "/old-article/") {
		rest := p[len("/old-article/"):]
		if len(rest) > 0 && strings.index_any(rest, "/?") < 0 {
			return ext.Path_Resolution{kind = .Redirect, status = 301, target = strings.concatenate([]string{"/articles/", rest}, context.allocator)}
		}
	}
	return ext.Path_Resolution{kind = .Pass}
}

ext_permalink :: proc(ctx: ^ext.Link_Context) -> string {
	if ctx.target_type == "story" && ctx.target_id > 0 {
		return fmt.tprintf("/articles/%d", ctx.target_id)
	}
	if ctx.target_type == "page" && len(ctx.slug) > 0 {
		return strings.concatenate([]string{"/pages/", ctx.slug}, context.allocator)
	}
	return ""
}

test_legacy_verify :: proc(payload, password: string) -> bool {
	return payload == "magic" && password == "legacypass"
}

test_oauth_authorize :: proc(state, redirect_uri: string) -> (string, string) {
	return fmt.tprintf("https://oauth.example/authorize?state=%s&redirect_uri=%s", state, redirect_uri), ""
}

test_oauth_exchange :: proc(code, redirect_uri, state: string) -> (ext.OAuth_Identity, string) {
	_ = redirect_uri
	_ = state
	return ext.OAuth_Identity{subject = code, nickname = "OAuth User"}, ""
}

test_sms_send :: proc(mobile, code, kind: string) -> (bool, string) {
	_ = mobile
	_ = code
	_ = kind
	return true, ""
}

ext_route_identity_login :: proc(ctx: ^ext.Middleware_Context, params: []ext.Route_Param) {
	_ = params
	id, err := app.create_identity_user("test.oauth", "subj-xyz", "Ext User")
	if len(err) > 0 {
		server.respond_text(ctx.res, 500, err)
		return
	}
	app.login_user_session(ctx.req, ctx.res, id, "oauth_login")
	server.respond_redirect(ctx.res, "/", 303)
}

ext_route_auth_contract :: proc(ctx: ^ext.Middleware_Context, params: []ext.Route_Param) {
	_ = params
	ok, err := ext.send_sms("13800000000", "123456", "signin")
	providers := len(ext.list_oauth_providers())
	_, found := ext.find_oauth_provider("test.oauth_provider")
	server.respond_text(ctx.res, 200, fmt.tprintf("sms=%v err=%s providers=%d found=%v", ok, err, providers, found))
}

DEMO_THEME_MANIFEST :: #load("../themes/demo/theme.toml")
DEMO_THEME_TEMPLATE :: #load("../themes/demo/theme.hg")

locked_note_validate :: proc(data_json: string) -> string {
	if !strings.contains(data_json, "\"text\"") do return "locked note requires text"
	return ""
}

locked_note_render :: proc(ctx: ^ext.Content_Block_Context, data_json: string) -> ext.Render_Result {
	b := strings.builder_make()
	strings.write_string(&b, `<div class="locked-note" data-locked-note="1" data-block-id="`)
	strings.write_string(&b, ctx.block_id)
	strings.write_string(&b, `">`)
	strings.write_string(&b, data_json)
	strings.write_string(&b, `</div>`)
	return ext.Render_Result{html = strings.to_string(b)}
}

register :: proc() {
	_ = app.register_embedded_theme(string(DEMO_THEME_MANIFEST), string(DEMO_THEME_TEMPLATE))
	ext.register_content_block(ext.Content_Block_Def{
		id = "test.locked_note",
		label = "Locked note",
		read_only = true,
		locks_document = true,
		max_data_bytes = 1024 * 1024,
		validate = locked_note_validate,
		render = locked_note_render,
	})
	ext.register_password_verifier(ext.Password_Verifier_Def{id = "test_legacy", order = 10, verify = test_legacy_verify})
	ext.register_oauth_provider(ext.OAuth_Provider_Def{id = "test.oauth_provider", label = "Test OAuth", authorize = test_oauth_authorize, exchange = test_oauth_exchange})
	ext.register_sms_sender(ext.SMS_Sender_Def{id = "test.sms", order = 10, send = test_sms_send})
	ext.register_route(ext.Route_Def{id = "test.route.identity_login", method = .GET, pattern = "/ext-test/identity-login", order = 10, run = ext_route_identity_login})
	ext.register_route(ext.Route_Def{id = "test.route.auth_contract", method = .GET, pattern = "/ext-test/auth-contract", order = 10, run = ext_route_auth_contract})
	ext.register_middleware(ext.Middleware_Def{
		id = "test.after_session",
		phase = .After_Session,
		order = 10,
		run = ext_after_session,
	})
	ext.register_middleware(ext.Middleware_Def{
		id = "test.after_response",
		phase = .After_Response,
		order = 10,
		run = ext_after_response,
	})
	ext.register_route(ext.Route_Def{id = "test.route.hello", method = .GET, pattern = "/ext-test/hello/:name", order = 10, run = ext_route_hello})
	ext.register_route(ext.Route_Def{id = "test.route.guard", method = .GET, pattern = "/ext-guard", order = 10, run = ext_route_guard})
	ext.register_path_resolver(ext.Path_Resolver_Def{id = "test.permalink_paths", order = 10, run = ext_path_resolve})
	ext.register_permalink(ext.Permalink_Def{id = "test.permalink", order = 10, run = ext_permalink})
	ext.register_module(ext.Module_Def{
		id = "test.review_radar",
		name = "Review radar",
		schema_version = 1,
		hosts = []ext.Module_Host{.Attachment},
		cardinality = .Single,
		placements = []string{ext.Placement_Sidebar},
		validate = review_validate,
		render = review_render,
	})
	ext.register_module(ext.Module_Def{
		id = "test.content_note",
		name = "Content note",
		schema_version = 1,
		hosts = []ext.Module_Host{.Content},
		cardinality = .Multi,
		placements = []string{ext.Placement_Content},
		render = content_note_render,
	})
}
