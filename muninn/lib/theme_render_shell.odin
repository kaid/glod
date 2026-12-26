#+build !js
package app

import "core:fmt"
import "core:strings"
import andvari "andvari:andvari"
import telemetry "huginn:telemetry"
import "core:time"
import server "huginn:server"
import hg "huginn:core"
import ext "../ext"
theme_collect_fragments :: proc(rc: ^Render_Context, name: string, seen: ^map[string]bool, out: ^[dynamic]string) {
	if seen^[name] do return
	seen^[name] = true
	append(out, name)
	body, ok := rc.fragments[name]
	if !ok do return
	pos := 0
	for {
		idx := strings.index(body[pos:], "{#include ")
		if idx < 0 do break
		at := pos + idx + len("{#include ")
		end := strings.index_byte(body[at:], '}')
		if end < 0 do break
		inc := strings.trim(strings.trim_space(body[at:at + end]), "\"'")
		theme_collect_fragments(rc, inc, seen, out)
		pos = at + end + 1
	}
}

theme_asset_map_js :: proc() -> string {
	b := strings.builder_make()
	strings.write_string(&b, "<script>window.__HUGINN_ASSETS={")
	paths := [?]string{"/admin-stories.js", "/analytics-ui.js", "/analytics.js", "/andvari.js", "/bootstrap.js", "/editor.js", "/icons.svg", "/interactions.js", "/media.js", "/presence-list.js", "/presence.js", "/setup.js"}
	for p, i in paths {
		if i > 0 do strings.write_byte(&b, ',')
		strings.write_byte(&b, '"')
		strings.write_string(&b, p)
		strings.write_string(&b, "\":\"")
		strings.write_string(&b, asset_url(p))
		strings.write_byte(&b, '"')
	}
	strings.write_string(&b, "};</script>")
	return strings.to_string(b)
}

theme_component_lookup_effective :: proc(slug, page: string) -> (server.Theme_Component_Def, bool) {
	current := slug
	for depth in 0..<8 {
		if def, ok := server.theme_component_lookup(current, page); ok do return def, true
		cache := theme_runtime_get(current)
		parent := strings.trim_space(cache.manifest.extends)
		if len(parent) == 0 || parent == current do break
		current = parent
	}
	return {}, false
}

theme_tooltip_content_class :: proc(bottom: bool) -> string {
	base := "andvari-tooltip-content pointer-events-none absolute left-1/2 -translate-x-1/2 bottom-full mb-1.5 z-80 whitespace-nowrap rounded-md bg-primary text-primary-foreground px-2 py-1 text-[12px] leading-[1.2] font-medium opacity-0 invisible transition-opacity duration-100 group-hover:opacity-100 group-hover:visible group-focus-within:opacity-100 group-focus-within:visible"
	if bottom do return strings.concatenate([]string{base, " is-bottom bottom-auto top-full mt-1.5 mb-0"}, context.allocator)
	return base
}

theme_write_tr :: proc(b: ^strings.Builder, key: string) {
	strings.write_string(b, html_escape_text(theme_tr(key)))
}

theme_shell_slots :: proc(root: Value) -> map[string]string {
	slots := make(map[string]string)
	user := obj_field(root, "user")
	nav_value := obj_field(root, "nav")
	active_key := value_to_string(obj_field(nav_value, "active"))
	home_active := active_key == "home" ? " is-active" : ""
	assets := obj_field(root, "assets")
	icons := value_to_string(obj_field(assets, "icons"))
	site := obj_field(root, "site")
	brand := value_to_string(obj_field(site, "name"))
	tagline := value_to_string(obj_field(site, "tagline"))
	logged_in := value_truthy(obj_field(user, "logged_in"))
	display_name := value_to_string(obj_field(user, "display_name"))
	inbox_label := value_to_string(obj_field(user, "inbox_label"))
	can_register := value_truthy(obj_field(user, "can_register"))
	signup_label := value_to_string(obj_field(user, "signup_label"))
	signup_class := value_to_string(obj_field(user, "signup_class"))

	// Header
	hb := strings.builder_make()
	strings.write_string(&hb, `<header class="site-header" data-topbar="1"><div class="header-inner flex items-center gap-2"><div class="header-left flex items-center gap-3">`)
	strings.write_string(&hb, `<a class="logo select-none" href="/">`)
	strings.write_string(&hb, html_escape_text(brand))
	strings.write_string(&hb, `</a>`)
	if len(strings.trim_space(tagline)) > 0 {
		strings.write_string(&hb, `<span class="brand-tag">`)
		strings.write_string(&hb, html_escape_text(strings.trim_space(tagline)))
		strings.write_string(&hb, `</span>`)
	}
	strings.write_string(&hb, `<span class="`)
	strings.write_string(&hb, andvari.tooltip_class(""))
	strings.write_string(&hb, `"><button class="nav-command-trigger" type="button" data-dialog-open="search-dialog" aria-label="`)
	theme_write_tr(&hb, "Search stories")
	strings.write_string(&hb, `"><svg class="icon icon-sm" aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="11" cy="11" r="8"></circle><path d="m21 21-4.3-4.3"></path></svg><span class="nav-command-label">`)
	theme_write_tr(&hb, "Search")
	strings.write_string(&hb, `</span><kbd class="nav-command-kbd">⌘K</kbd></button><span class="`)
	strings.write_string(&hb, theme_tooltip_content_class(true))
	strings.write_string(&hb, `" role="tooltip">`)
	theme_write_tr(&hb, "Search stories (⌘K)")
	strings.write_string(&hb, `</span></span></div><nav class="nav">`)
	strings.write_string(&hb, `<a class="nav-link`)
	strings.write_string(&hb, home_active)
	strings.write_string(&hb, `" href="/" data-ui-id="nav.home">`)
	theme_write_tr(&hb, "Home")
	strings.write_string(&hb, `</a>`)
	if logged_in {
		strings.write_string(&hb, `<a class="nav-link" href="/workspace/write" data-ui-id="nav.write">`)
		theme_write_tr(&hb, "Write")
		strings.write_string(&hb, `</a><a class="nav-link" href="/workspace" data-ui-id="nav.workspace">`)
		theme_write_tr(&hb, "Workspace")
		strings.write_string(&hb, `</a><a class="nav-link" href="/workspace/notifications" data-ui-id="nav.notifications">`)
		strings.write_string(&hb, html_escape_text(inbox_label))
		strings.write_string(&hb, `</a><a class="nav-link" href="/workspace/bookmarks" data-ui-id="nav.bookmarks">`)
		theme_write_tr(&hb, "Saved")
		strings.write_string(&hb, `</a>`)
		strings.write_string(&hb, `<details class="`)
		strings.write_string(&hb, andvari.dropdown_class("account-dropdown"))
		strings.write_string(&hb, `" data-andvari-dropdown="1"><summary class="`)
		strings.write_string(&hb, andvari.dropdown_trigger_class("nav-link"))
		strings.write_string(&hb, `"><span>`)
		strings.write_string(&hb, html_escape_text(display_name))
		strings.write_string(&hb, `</span><svg class="icon icon-sm opacity-60" aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m6 9 6 6 6-6"></path></svg></summary><div class="`)
		strings.write_string(&hb, andvari.dropdown_menu_class("account-menu"))
		strings.write_string(&hb, `"><a class="nav-link icon-button flex items-center gap-2 rounded-md px-2 py-1.5 text-sm" href="/workspace/account"><svg class="icon icon-sm" aria-hidden="true" focusable="false"><use href="`)
		strings.write_string(&hb, icons)
		strings.write_string(&hb, `#settings"></use></svg><span>`)
		theme_write_tr(&hb, "Settings")
		strings.write_string(&hb, `</span></a><form method="POST" action="/api/logout" class="inline-form m-0" data-huginn-native="1"><button class="nav-btn w-full rounded-md px-2 py-1.5 text-left text-sm" type="submit">`)
		theme_write_tr(&hb, "Sign out")
		strings.write_string(&hb, `</button></form></div></details>`)
	} else {
		strings.write_string(&hb, `<a class="nav-link" href="/login" data-ui-id="nav.signin">`)
		theme_write_tr(&hb, "Sign in")
		strings.write_string(&hb, `</a>`)
		if can_register {
			strings.write_string(&hb, `<a class="`)
			strings.write_string(&hb, signup_class)
			strings.write_string(&hb, `" href="/register">`)
			strings.write_string(&hb, html_escape_text(signup_label))
			strings.write_string(&hb, `</a>`)
		}
	}
	strings.write_string(&hb, `</nav><button class="icon-btn theme-toggle" type="button" data-theme-toggle="1" aria-label="`)
	theme_write_tr(&hb, "Toggle colour theme")
	strings.write_string(&hb, `" title="`)
	theme_write_tr(&hb, "Toggle colour theme")
	strings.write_string(&hb, `"><svg class="icon-sun" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="square"><circle cx="12" cy="12" r="4"></circle><path d="M12 1.5v3M12 19.5v3M1.5 12h3M19.5 12h3M4.6 4.6l2.1 2.1M17.3 17.3l2.1 2.1M19.4 4.6l-2.1 2.1M6.7 17.3l-2.1 2.1"></path></svg><svg class="icon-moon" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="square"><path d="M20 15.2A8.5 8.5 0 0 1 8.8 4 8.5 8.5 0 1 0 20 15.2Z"></path></svg></button><span class="`)
	strings.write_string(&hb, andvari.tooltip_class("mobile-nav-tooltip"))
	strings.write_string(&hb, `"><button class="mobile-nav-trigger" type="button" data-dialog-open="mobile-nav" aria-label="`)
	theme_write_tr(&hb, "Open navigation")
	strings.write_string(&hb, `"><svg class="icon" aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 6h16M4 12h16M4 18h16"></path></svg></button><span class="`)
	strings.write_string(&hb, theme_tooltip_content_class(true))
	strings.write_string(&hb, `" role="tooltip">`)
	theme_write_tr(&hb, "Menu")
	strings.write_string(&hb, `</span></span></div></header>`)
	slots["header"] = strings.to_string(hb)

	// Search dialog
	sb := strings.builder_make()
	strings.write_string(&sb, `<dialog id="search-dialog" class="m-auto w-[min(460px,92vw)] max-w-none border-0 bg-transparent p-0 [color:inherit]" data-andvari-dialog="1"><div class="`)
	strings.write_string(&sb, andvari.dialog_panel_class(""))
	strings.write_string(&sb, `"><div class="andvari-dialog-head flex flex-col gap-1.5 text-left pr-6"><h2 class="andvari-dialog-title m-0 text-lg font-semibold leading-none tracking-tight">`)
	theme_write_tr(&sb, "Search stories")
	strings.write_string(&sb, `</h2></div><button class="andvari-dialog-close absolute right-4 top-4 inline-flex h-6 w-6 items-center justify-center rounded-sm border-0 bg-transparent text-inherit cursor-pointer text-[20px] leading-none opacity-70 transition-opacity hover:opacity-100" type="button" data-dialog-close="1" aria-label="`)
	theme_write_tr(&sb, "Close search")
	strings.write_string(&sb, `"><svg class="icon icon-sm" aria-hidden="true" focusable="false"><use href="`)
	strings.write_string(&sb, icons)
	strings.write_string(&sb, `#x"></use></svg></button><div class="andvari-dialog-body mt-3 text-muted-foreground text-sm leading-[1.55]"><form class="site-search-dialog-form" method="GET" action="/" data-ui-id="search.submit"><label class="sr-only" for="site-search-q">`)
	theme_write_tr(&sb, "Search stories")
	strings.write_string(&sb, `</label><div class="site-search-dialog-row"><input id="site-search-q" name="q" type="search" placeholder="`)
	theme_write_tr(&sb, "Search stories, topics…")
	strings.write_string(&sb, `" autocomplete="off" data-site-search-input="1" /><button type="submit">`)
	theme_write_tr(&sb, "Search")
	strings.write_string(&sb, `</button></div></form><p class="site-search-dialog-hint">`)
	theme_write_tr(&sb, "Press Enter to search the archive · Esc to close")
	strings.write_string(&sb, `</p></div><div class="andvari-dialog-footer mt-6 flex flex-col-reverse gap-2 sm:flex-row sm:justify-end"></div></div></dialog>`)
	slots["search-dialog"] = strings.to_string(sb)

	// Mobile navigation sheet
	mb := strings.builder_make()
	strings.write_string(&mb, `<dialog id="mobile-nav" class="andvari-sheet m-0 ml-auto h-screen max-h-screen max-w-none w-[min(420px,100vw)] border-0 bg-transparent p-0 [color:inherit]" data-andvari-dialog="1" data-andvari-sheet="1"><div class="`)
	strings.write_string(&mb, andvari.sheet_panel_class(""))
	strings.write_string(&mb, `"><div class="flex items-center justify-between gap-4"><h2 class="text-lg font-semibold leading-none tracking-tight">`)
	theme_write_tr(&mb, "Menu")
	strings.write_string(&mb, `</h2><button class="andvari-sheet-close inline-flex h-6 w-6 items-center justify-center rounded-sm border-0 bg-transparent text-inherit cursor-pointer text-[20px] leading-none opacity-70 transition-opacity hover:opacity-100" type="button" data-dialog-close="1" aria-label="`)
	theme_write_tr(&mb, "Close navigation")
	strings.write_string(&mb, `"><svg class="icon icon-sm" aria-hidden="true" focusable="false"><use href="`)
	strings.write_string(&mb, icons)
	strings.write_string(&mb, `#x"></use></svg></button></div><div class="text-sm text-muted-foreground"><nav class="mobile-nav-list" aria-label="`)
	theme_write_tr(&mb, "Mobile navigation")
	strings.write_string(&mb, `">`)
	if logged_in {
		strings.write_string(&mb, `<a class="mobile-nav-link" href="/workspace/write" data-ui-id="nav.write">`)
		theme_write_tr(&mb, "Write")
		strings.write_string(&mb, `</a><a class="mobile-nav-link" href="/workspace" data-ui-id="nav.workspace">`)
		theme_write_tr(&mb, "Workspace")
		strings.write_string(&mb, `</a><a class="mobile-nav-link" href="/workspace/notifications" data-ui-id="nav.notifications">`)
		strings.write_string(&mb, html_escape_text(inbox_label))
		strings.write_string(&mb, `</a><a class="mobile-nav-link" href="/workspace/bookmarks" data-ui-id="nav.bookmarks">`)
		theme_write_tr(&mb, "Saved")
		strings.write_string(&mb, `</a><a class="mobile-nav-link" href="/workspace/account" data-ui-id="nav.account">`)
		theme_write_tr(&mb, "Account settings")
		strings.write_string(&mb, `</a><form method="POST" action="/api/logout" class="mobile-nav-form" data-huginn-native="1"><button class="nav-btn mobile-nav-signout" type="submit">`)
		theme_write_tr(&mb, "Sign out")
		strings.write_string(&mb, `</button></form>`)
	} else {
		strings.write_string(&mb, `<a class="mobile-nav-link" href="/login" data-ui-id="nav.signin">`)
		theme_write_tr(&mb, "Sign in")
		strings.write_string(&mb, `</a>`)
		if can_register {
			strings.write_string(&mb, `<a class="mobile-nav-link" href="/register">`)
			strings.write_string(&mb, html_escape_text(signup_label))
			strings.write_string(&mb, `</a>`)
		}
	}
	strings.write_string(&mb, `</nav></div><div class="mt-auto flex flex-col-reverse gap-2 sm:flex-row sm:justify-end"></div></div></dialog>`)
	slots["mobile-nav"] = strings.to_string(mb)

	// Footer
	fb := strings.builder_make()
	footer_year := time.year(time.now())
	strings.write_string(&fb, `<footer class="site-footer footer" data-brand="`)
	html_escape_attr(&fb, brand)
	strings.write_string(&fb, `"><div class="footer-brand">`)
	strings.write_string(&fb, html_escape_text(brand))
	strings.write_string(&fb, `</div><div class="footer-meta">`)
	if len(strings.trim_space(tagline)) > 0 {
		strings.write_string(&fb, html_escape_text(strings.trim_space(tagline)))
		strings.write_string(&fb, ` <span>—</span> `)
	}
	strings.write_string(&fb, `EST. `)
	fmt.sbprintf(&fb, `%d`, footer_year)
	strings.write_string(&fb, `</div><div class="footer-links"><a class="link-btn" href="#top">`)
	theme_write_tr(&fb, "Back to top ↑")
	strings.write_string(&fb, `</a><span class="footer-dot" aria-hidden="true">●</span><a class="nav-link" href="/feed.xml">RSS</a></div></footer>`)
	slots["footer"] = strings.to_string(fb)

	slots["toast"] = `<div class="fixed bottom-4 right-4 z-50 flex flex-col items-end gap-2 pointer-events-none" data-andvari-toast-region="1" aria-live="polite"></div>`

	slots["scripts"] = theme_script_tags(root)
	return slots
}

theme_script_tags :: proc(root: Value) -> string {
	assets := obj_field(root, "assets")
	theme_slug_for_scripts := value_to_string(obj_field(obj_field(root, "theme"), "slug"))
	scripts := strings.builder_make()
	strings.write_string(&scripts, `<script src="`)
	strings.write_string(&scripts, value_to_string(obj_field(assets, "andvari")))
	strings.write_string(&scripts, `"></script><script src="`)
	strings.write_string(&scripts, value_to_string(obj_field(assets, "bootstrap")))
	strings.write_string(&scripts, `"></script><script src="`)
	strings.write_string(&scripts, value_to_string(obj_field(assets, "huginn")))
	strings.write_string(&scripts, `"></script><script>Huginn.load("`)
	strings.write_string(&scripts, value_to_string(obj_field(assets, "wasm")))
	strings.write_string(&scripts, `",{interactive:`)
	strings.write_string(&scripts, server.theme_component_interactive_json(theme_slug_for_scripts))
	strings.write_string(&scripts, `});</script>`)
	analytics_src := value_to_string(obj_field(assets, "analytics"))
	if len(analytics_src) > 0 {
		strings.write_string(&scripts, `<script src="`)
		strings.write_string(&scripts, analytics_src)
		strings.write_string(&scripts, `" defer></script>`)
	}
	theme_slug := theme_slug_for_scripts
	if tscript := theme_script_url(theme_slug); len(tscript) > 0 {
		strings.write_string(&scripts, `<script src="`)
		strings.write_string(&scripts, html_escape_text(tscript))
		strings.write_string(&scripts, `" defer></script>`)
	}
	for def in ext.list_theme_scripts() {
		src := asset_url(def.src)
		if len(src) == 0 do continue
		strings.write_string(&scripts, `<script src="`)
		strings.write_string(&scripts, html_escape_text(src))
		strings.write_string(&scripts, `"></script>`)
	}
	return strings.to_string(scripts)
}

theme_render_html :: proc(req: ^server.Request, res: ^server.Response, slug, page_frag: string, root: Value, title_arg, desc_arg, canonical_arg: string, extra_slots: map[string]string, extra_fragments: string, params: []hg.Param = nil) -> bool {
	title := title_arg
	desc := desc_arg
	canonical := canonical_arg
	span := telemetry.begin_child_named("theme.render")
	defer telemetry.span_end(span)
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 || !cache.template.ok do return false
	tpl := cache.template
	sfc_def, has_sfc_page := theme_component_lookup_effective(slug, page_frag)
	if !has_sfc_page && !(page_frag in tpl.fragments) do return false
	root_val := root
	theme_prepare_root(&root_val, slug)
	// Generic extension theme slots: each registered slot name is rendered once
	// per page and exposed as `ctx.slots.<name>` to the active theme template.
	slot_ctx := ext.Theme_Slot_Context{
		req = req,
		path = req.path,
		page_kind = page_frag,
		user_id = parse_i64_or_zero(server.get_local(req, "uid")),
		role = server.get_local(req, "role"),
		theme_slug = slug,
	}
	if page_frag == "story" {
		sv := get_value_path(root_val, "story")
		if sv.kind == .Object {
			idv := obj_field(sv, "id")
			if idv.kind == .Int do slot_ctx.story_id = idv.i
		}
	}
	slots_val := v_obj()
	for slot_name in ext.list_theme_slot_names() {
		obj_put(&slots_val, slot_name, v_str(ext.render_theme_slot(slot_name, &slot_ctx)))
	}
	obj_put(&root_val, "slots", slots_val)
	rc := Render_Context{root = root_val, fragments = tpl.fragments}
	// A compile-time theme SFC component can replace a named page fragment.
	// The legacy template layout still wraps it until the layout itself moves
	// to SFC components.
	sfc_style := ""
	route_island := strings.builder_make()
	if has_sfc_page {
		sfc_res, sfc_ok := sfc_def.render(req, params, &route_island)
		if !sfc_ok do return false
		if len(sfc_res.title) > 0 do title = sfc_res.title
		if len(sfc_res.description) > 0 do desc = sfc_res.description
		if len(sfc_res.canonical) > 0 do canonical = sfc_res.canonical
		sfc_style = server.theme_component_style(sfc_def)
	} else {
		page_out := strings.builder_make()
		if !tmpl_render_fragment(page_frag, &rc, nil, &page_out, nil) do return false
		// Route island with empty props; interactive list is empty so it stays static.
		server.render_route_island(&route_island, "ThemeRoute", nil, strings.to_string(page_out))
	}
	layout_slots := theme_shell_slots(root_val)
	layout_island := strings.builder_make()
	layout_name := "ThemeLayout"
	has_sfc_layout := false
	if ldef, lok := theme_component_lookup_effective(slug, "layout"); lok && ldef.is_layout && ldef.render_layout != nil {
		has_sfc_layout = true
		layout_name = ldef.name
		lres, lresok := ldef.render_layout(req, params, strings.to_string(route_island), &layout_island)
		if !lresok do return false
		if len(lres.title) > 0 && len(title_arg) == 0 do title = lres.title
		if len(lres.description) > 0 && len(desc_arg) == 0 do desc = lres.description
		if len(lres.canonical) > 0 && len(canonical_arg) == 0 do canonical = lres.canonical
		if lstyle := server.theme_component_style(ldef); len(lstyle) > 0 {
			sfc_style = strings.concatenate([]string{lstyle, sfc_style}, context.allocator)
		}
	} else {
		layout_slots["content"] = strings.to_string(route_island)
		for k, v in extra_slots do layout_slots[k] = v
		layout_out := strings.builder_make()
		if !tmpl_render_fragment("layout", &rc, layout_slots, &layout_out, nil) do return false
		server.render_layout_island(&layout_island, layout_name, nil, strings.to_string(layout_out))
	}
	if len(rc.errors) > 0 do return false
	// Fragment set for scoped styles.
	seen := make(map[string]bool)
	used := make([dynamic]string)
	theme_collect_fragments(&rc, "layout", &seen, &used)
	if !has_sfc_page do theme_collect_fragments(&rc, page_frag, &seen, &used)
	for name in strings.split(extra_fragments, " ", context.allocator) {
		n := strings.trim_space(name)
		if len(n) > 0 && !seen[n] {
			seen[n] = true
			append(&used, n)
		}
	}
	frag_b := strings.builder_make()
	for name, i in used {
		if i > 0 do strings.write_byte(&frag_b, ' ')
		strings.write_string(&frag_b, name)
	}
	fragments_attr := strings.to_string(frag_b)
	builtin := cache.record.builtin
	css_url := builtin ? asset_url("/runes.css") : fmt.aprintf("/themes/%s/%s/theme.css", slug, cache.hash)
	theme_css_asset := theme_public_asset_url(fmt.aprintf("/themes/%s/%s/theme.css", slug, cache.hash))
	if builtin {
		pkg_path := fmt.aprintf("/theme-packages/%s.css", slug)
		if version, registered := server.asset_version(pkg_path); registered {
			theme_css_asset = theme_public_asset_url(pkg_path, version)
		}
	}
	xml_title := html_escape_text(title)
	xml_desc := html_escape_text(desc)
	xml_canonical := html_escape_text(canonical)
	is_fragment := false
	if frag, ok := server.header_get(req.headers, "X-Huginn-Fragment"); ok && frag == "1" do is_fragment = true
	if is_fragment {
		b := strings.builder_make()
		strings.write_string(&b, "<template data-huginn-head><title>")
		strings.write_string(&b, xml_title)
		strings.write_string(&b, "</title>")
		if len(desc) > 0 {
			strings.write_string(&b, "<meta data-huginn-head=\"description\" name=\"description\" content=\"")
			strings.write_string(&b, xml_desc)
			strings.write_string(&b, "\" />")
		}
		if len(canonical) > 0 {
			strings.write_string(&b, "<link data-huginn-head=\"canonical\" rel=\"canonical\" href=\"")
			strings.write_string(&b, xml_canonical)
			strings.write_string(&b, "\" />")
		}
		strings.write_string(&b, "<meta data-huginn-head=\"og:title\" property=\"og:title\" content=\"")
		strings.write_string(&b, xml_title)
		strings.write_string(&b, "\" />")
		if len(desc) > 0 {
			strings.write_string(&b, "<meta data-huginn-head=\"og:description\" property=\"og:description\" content=\"")
			strings.write_string(&b, xml_desc)
			strings.write_string(&b, "\" />")
		}
		if !builtin {
			strings.write_string(&b, "<link rel=\"stylesheet\" href=\"")
			strings.write_string(&b, theme_css_asset)
			strings.write_string(&b, "\" data-huginn-head=\"theme-css\" />")
		}
		if len(sfc_style) > 0 {
			strings.write_string(&b, "<style data-huginn-head=\"theme-component-style\">")
			strings.write_string(&b, sfc_style)
			strings.write_string(&b, "</style>")
		}
		strings.write_string(&b, "<meta name=\"huginn-fragment-layouts\" content=\"")
		strings.write_string(&b, html_escape_text(layout_name))
		strings.write_string(&b, "\" />")
		strings.write_string(&b, "<meta name=\"huginn-theme-fragments\" content=\"")
		strings.write_string(&b, html_escape_text(fragments_attr))
		strings.write_string(&b, "\" /></template>")
		strings.write_string(&b, strings.to_string(route_island))
		server.set_header(res, "Content-Type", "text/html; charset=utf-8")
		server.set_header(res, "X-Huginn-Fragment", "1")
		server.set_header(res, "Vary", "X-Huginn-Fragment")
		server.set_header(res, "Cache-Control", "no-cache")
		res.status = 200
		res.body = transmute([]u8)strings.to_string(b)
		return true
	}
	b := strings.builder_make()
	strings.write_string(&b, "<!doctype html><html lang=\"")
	strings.write_string(&b, site_locale())
	strings.write_string(&b, "\"><head><meta charset=\"utf-8\" /><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\" /><title>")
	strings.write_string(&b, xml_title)
	strings.write_string(&b, "</title>")
	if len(desc) > 0 {
		strings.write_string(&b, "<meta name=\"description\" content=\"")
		strings.write_string(&b, xml_desc)
		strings.write_string(&b, "\" />")
	}
	if len(canonical) > 0 {
		strings.write_string(&b, "<link rel=\"canonical\" href=\"")
		strings.write_string(&b, xml_canonical)
		strings.write_string(&b, "\" />")
	}
	strings.write_string(&b, "<meta property=\"og:title\" content=\"")
	strings.write_string(&b, xml_title)
	strings.write_string(&b, "\" />")
	if len(desc) > 0 {
		strings.write_string(&b, "<meta property=\"og:description\" content=\"")
		strings.write_string(&b, xml_desc)
		strings.write_string(&b, "\" />")
	}
	if builtin {
		strings.write_string(&b, "<link rel=\"stylesheet\" href=\"")
		strings.write_string(&b, theme_css_asset)
		strings.write_string(&b, "\" />")
		strings.write_string(&b, "<link rel=\"stylesheet\" href=\"")
		strings.write_string(&b, css_url)
		strings.write_string(&b, "\" />")
	} else {
		strings.write_string(&b, "<link rel=\"stylesheet\" href=\"")
		strings.write_string(&b, theme_css_asset)
		strings.write_string(&b, "\" data-huginn-head=\"theme-css\" />")
	}
	if len(sfc_style) > 0 {
		strings.write_string(&b, "<style data-huginn-head=\"theme-component-style\">")
		strings.write_string(&b, sfc_style)
		strings.write_string(&b, "</style>")
	}
	strings.write_string(&b, theme_asset_map_js())
	strings.write_string(&b, "</head>")
	if builtin {
		strings.write_string(&b, "<body>")
		strings.write_string(&b, strings.to_string(layout_island))
		if has_sfc_layout {
			strings.write_string(&b, layout_slots["scripts"])
		}
		strings.write_string(&b, "</body></html>")
	} else {
		strings.write_string(&b, "<body class=\"site theme-")
		strings.write_string(&b, slug)
		strings.write_string(&b, "\" data-theme-fragments=\"")
		strings.write_string(&b, html_escape_text(fragments_attr))
		strings.write_string(&b, "\">")
		strings.write_string(&b, strings.to_string(layout_island))
		if has_sfc_layout {
			strings.write_string(&b, layout_slots["scripts"])
		} else {
			strings.write_string(&b, "<script src=\"")
			strings.write_string(&b, asset_url("/huginn.js"))
			strings.write_string(&b, "\"></script><script>Huginn.load(\"")
			strings.write_string(&b, asset_url("/app.wasm"))
			strings.write_string(&b, "\",{interactive:")
			strings.write_string(&b, server.theme_component_interactive_json(slug))
			strings.write_string(&b, "});</script>")
			strings.write_string(&b, "<script src=\"")
			strings.write_string(&b, asset_url("/bootstrap.js"))
			strings.write_string(&b, "\"></script>")
		}
		strings.write_string(&b, "</body></html>")
	}
	server.set_header(res, "Content-Type", "text/html; charset=utf-8")
	server.set_header(res, "Cache-Control", "no-cache")
	res.status = 200
	res.body = transmute([]u8)strings.to_string(b)
	return true
}

theme_serve_asset :: proc(req: ^server.Request, res: ^server.Response, slug, hash, rest: string) -> bool {
	if req.method != .GET && req.method != .HEAD {
		server.respond_text(res, 405, "method not allowed")
		return true
	}
	if rest == "theme.css" {
		css, ok := theme_theme_css_response(slug, hash)
		if !ok {
			server.respond_text(res, 404, "theme stylesheet not found")
			return true
		}
		etag := fmt.aprintf("\"%s\"", hash)
		server.set_header(res, "Content-Type", "text/css; charset=utf-8")
		server.set_header(res, "Cache-Control", "public, max-age=31536000, immutable")
		server.set_header(res, "ETag", etag)
		server.set_header(res, "Vary", "Accept-Encoding")
		if inm, iok := server.header_get(req.headers, "If-None-Match"); iok && (inm == etag || inm == "*") {
			res.status = 304
			res.body = nil
			return true
		}
		res.status = 200
		res.body = transmute([]u8)css
		return true
	}
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 || cache.hash != hash {
		server.respond_text(res, 404, "theme asset not found")
		return true
	}
	content, ct, found := theme_asset_get(slug, rest)
	if !found {
		server.respond_text(res, 404, "theme asset not found")
		return true
	}
	server.set_header(res, "Content-Type", ct)
	server.set_header(res, "Cache-Control", "public, max-age=31536000, immutable")
	res.status = 200
	res.body = content
	return true
}

// Entry point called from middleware. Serves theme assets and renders custom
// embedded compile-time themes for home, story, profile and tag routes.
theme_handle_request :: proc(req: ^server.Request, res: ^server.Response) -> bool {
	path := req.path
	if strings.has_prefix(path, "/themes/") {
		rest := path[len("/themes/"):]
		slash1 := strings.index_byte(rest, '/')
		if slash1 <= 0 do return false
		slug := rest[:slash1]
		after := rest[slash1 + 1:]
		slash2 := strings.index_byte(after, '/')
		if slash2 <= 0 do return false
		hash := after[:slash2]
		asset_path := after[slash2 + 1:]
		if len(asset_path) == 0 do return false
		return theme_serve_asset(req, res, slug, hash, asset_path)
	}
	if req.method != .GET && req.method != .HEAD do return false
	if strings.has_prefix(path, "/workspace") || strings.has_prefix(path, "/setup") || strings.has_prefix(path, "/api/") || strings.has_prefix(path, "/fragments/") || strings.has_prefix(path, "/uploads/") || strings.equal_fold(path, "/healthz") || strings.equal_fold(path, "/feed.xml") || strings.equal_fold(path, "/sitemap.xml") || strings.equal_fold(path, "/runes.css") || strings.equal_fold(path, "/huginn.js") || strings.equal_fold(path, "/app.wasm") || strings.equal_fold(path, "/icons.svg") || strings.equal_fold(path, "/andvari.js") || strings.equal_fold(path, "/bootstrap.js") || strings.equal_fold(path, "/interactions.js") || strings.equal_fold(path, "/analytics.js") || strings.equal_fold(path, "/analytics-ui.js") {
		return false
	}
	theme_slug := public_theme()
	if !theme_exists(theme_slug) do return false
	uid, _ := parse_i64(server.get_local(req, "uid"))
	// Only intercept the routes custom themes define.
	if path == "/" || path == "" {
		root := theme_home_root(req, uid)
		page := get_value_path(root, "page")
		title := value_to_string(obj_field(page, "title"))
		desc := value_to_string(obj_field(page, "description"))
		canonical := site_name()
		_ = canonical
		return theme_render_html(req, res, theme_slug, "home", root, title, desc, "/", nil, "")
	}
	if strings.has_prefix(path, "/story/") && strings.count(path, "/") == 2 {
		params := [1]hg.Param{hg.Param{name = "id", value = path[len("/story/"):]}}
		root, clap_html, bookmark_html, comments_html, ok := theme_story_root(req, uid)
		if !ok do return false
		page := get_value_path(root, "page")
		title := value_to_string(obj_field(page, "title"))
		desc := value_to_string(obj_field(page, "description"))
		canonical := value_to_string(obj_field(page, "canonical"))
		slots := make(map[string]string)
		slots["clap"] = clap_html
		slots["bookmark"] = bookmark_html
		slots["comments"] = comments_html
		extra := "slot:clap slot:bookmark slot:comments slot:comments-form"
		return theme_render_html(req, res, theme_slug, "story", root, title, desc, canonical, slots, extra, params[:])
	}
	if strings.has_prefix(path, "/tag/") && strings.count(path, "/") == 2 {
		params := [1]hg.Param{hg.Param{name = "slug", value = theme_url_decode(path[len("/tag/"):])}}
		root, title, desc, ok := theme_tag_root(req, uid)
		if !ok do return false
		page := get_value_path(root, "page")
		canonical := value_to_string(obj_field(page, "canonical"))
		return theme_render_html(req, res, theme_slug, "tag", root, title, desc, canonical, nil, "", params[:])
	}
	if strings.has_prefix(path, "/p/") && strings.count(path, "/") == 2 {
		slug := theme_url_decode(path[3:])
		params := [1]hg.Param{hg.Param{name = "slug", value = slug}}
		doc, ok := get_page_by_slug(slug, true)
		if !ok do return false
		root := theme_page_root(uid, doc)
		title_text := len(doc.title) > 0 ? doc.title : theme_tr("Page")
		desc := strings.trim_space(doc.excerpt)
		if len(desc) == 0 do desc = excerpt(doc.body, 170)
		title := fmt.tprintf("%s — %s", title_text, site_name())
		canonical := page_public_href(doc.slug)
		return theme_render_html(req, res, theme_slug, "page", root, title, desc, canonical, nil, "", params[:])
	}
	return false
}

// Small helpers for nested Value lookup (only used by the renderer itself).
get_value_path :: proc(root: Value, key: string) -> Value {
	if root.kind != .Object do return v_null()
	if v, ok := root.obj[key]; ok do return v
	return v_null()
}

obj_field :: proc(obj: Value, key: string) -> Value {
	if obj.kind != .Object do return v_null()
	if v, ok := obj.obj[key]; ok do return v
	return v_null()
}
