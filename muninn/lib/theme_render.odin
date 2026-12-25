#+build !js
package app

import "core:fmt"
import "core:strings"
import andvari "andvari:andvari"
import telemetry "huginn:telemetry"
import "core:time"
import server "huginn:server"

PAGE_SIZE :: 8

theme_url_decode :: proc(s: string) -> string {
	b := strings.builder_make()
	i := 0
	for i < len(s) {
		if s[i] == '+' {
			strings.write_byte(&b, ' ')
			i += 1
		} else if s[i] == '%' && i + 2 < len(s) {
			hi := hex_val(s[i + 1])
			lo := hex_val(s[i + 2])
			if hi >= 0 && lo >= 0 {
				strings.write_byte(&b, byte((hi << 4) | lo))
				i += 3
			} else {
				strings.write_byte(&b, s[i])
				i += 1
			}
		} else {
			strings.write_byte(&b, s[i])
			i += 1
		}
	}
	return strings.to_string(b)
}

hex_val :: proc(ch: byte) -> int {
	if ch >= '0' && ch <= '9' do return int(ch - '0')
	if ch >= 'a' && ch <= 'f' do return int(ch - 'a') + 10
	if ch >= 'A' && ch <= 'F' do return int(ch - 'A') + 10
	return -1
}

theme_query_param :: proc(query, key: string) -> string {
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

theme_tag_list_contains :: proc(items: []string, value: string) -> bool {
	for item in items {
		if item == value do return true
	}
	return false
}

theme_tag_list_csv :: proc(items: []string) -> string {
	b := strings.builder_make()
	for item, i in items {
		if i > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, item)
	}
	return strings.to_string(b)
}

theme_tag_list_toggle :: proc(items: []string, slug: string) -> []string {
	out := make([dynamic]string, 0, len(items) + 1)
	found := false
	for item in items {
		if item == slug {
			found = true
			continue
		}
		append(&out, item)
	}
	if !found do append(&out, slug)
	return out[:]
}

theme_parse_home_tags :: proc(query: string) -> []string {
	out := make([dynamic]string, 0, 4)
	add :: proc(out: ^[dynamic]string, raw: string) {
		slug := strings.trim_space(raw)
		if len(slug) == 0 do return
		for existing in out^ {
			if existing == slug do return
		}
		append(out, slug)
	}
	raw_tags := theme_query_param(query, "tags")
	if len(raw_tags) > 0 {
		for piece in strings.split(raw_tags, ",", context.allocator) {
			add(&out, piece)
		}
	}
	legacy := theme_query_param(query, "tag")
	if len(legacy) > 0 do add(&out, legacy)
	return out[:]
}

theme_card_values :: proc(s: Story) -> Value {
	title := s.title
	if len(title) == 0 do title = "Untitled"
	ex := s.subtitle
	if len(ex) == 0 do ex = excerpt(s.body, 170)
	tb := strings.builder_make()
	for t, ti in s.tags {
		if ti > 0 do strings.write_string(&tb, " · ")
		strings.write_byte(&tb, '#')
		strings.write_string(&tb, t.name)
	}
	tag_vals := make([]Value, len(s.tags))
	for t, ti in s.tags {
		tag_vals[ti] = v_obj(
			Pair{"name", v_str(t.name)},
			Pair{"slug", v_str(t.slug)},
			Pair{"href", v_str(fmt.tprintf("/tag/%s", t.slug))},
		)
	}
	tag_join_b := strings.builder_make()
	for t, ti in s.tags {
		if ti > 0 do strings.write_byte(&tag_join_b, ',')
		strings.write_string(&tag_join_b, t.name)
	}
	primary_tag := len(s.tags) > 0 ? s.tags[0].name : ""
	meta := fmt.tprintf("%s · %d min read", format_date(s.published_at), reading_time(s.body))
	panel_meta := meta
	if len(primary_tag) > 0 do panel_meta = fmt.tprintf("%s · %s", primary_tag, meta)
	return v_obj(
		Pair{"id", v_int(s.id)},
		Pair{"id_raw", v_str(fmt.tprintf("%d", s.id))},
		Pair{"title", v_str(title)},
		Pair{"title_html", v_str(len(s.title_html) > 0 ? s.title_html : html_escape_text(title))},
		Pair{"excerpt", v_str(ex)},
		Pair{"excerpt_html", v_str(len(s.excerpt_html) > 0 ? s.excerpt_html : html_escape_text(ex))},
		Pair{"href", v_str(story_path(s.id))},
		Pair{"author_name", v_str(s.author_name)},
		Pair{"author_username", v_str(s.author_username)},
		Pair{"author_href", v_str(fmt.tprintf("/u/%s", s.author_username))},
		Pair{"date", v_str(format_date(s.published_at))},
		Pair{"read_time", v_str(fmt.tprintf("%d min read", reading_time(s.body)))},
		Pair{"tags_text", v_str(strings.to_string(tb))},
		Pair{"tags", v_list(tag_vals)},
		Pair{"tags_join", v_str(strings.to_string(tag_join_b))},
		Pair{"primary_tag", v_str(primary_tag)},
		Pair{"meta", v_str(meta)},
		Pair{"panel_meta", v_str(panel_meta)},
		Pair{"cover_image", v_str(s.cover_image)},
		Pair{"pinned", v_bool(s.pinned_at > 0)},
	)
}

theme_attach_poster :: proc(card: ^Value, s: Story, profile: string) {
	title := s.title
	if len(title) == 0 do title = "Untitled"
	poster := proggen_poster(s.id, title, s.body, profile)
	obj_put(card, "poster_svg", v_str(poster.svg))
	obj_put(card, "poster_palette_class", v_str(poster.palette_class))
	obj_put(card, "poster_plate_class", v_str(poster.plate_class))
	obj_put(card, "poster_profile_class", v_str(fmt.tprintf("pg-profile-%s", poster.profile)))
	obj_put(card, "poster_wrapper_class", v_str(fmt.tprintf("pg-poster pg-profile-%s %s %s", poster.profile, poster.palette_class, poster.plate_class)))
	obj_put(card, "poster_family", v_str(poster.family))
	obj_put(card, "poster_family_label", v_str(poster.family_label))
	obj_put(card, "poster_reason", v_str(poster.reason))
	obj_put(card, "poster_pattern", v_str(poster.pattern))
	obj_put(card, "poster_variant", v_int(i64(poster.variant)))
}

theme_user_value :: proc(uid: i64) -> Value {
	role := ""
	display_name := ""
	username := ""
	unread := 0
	if uid > 0 {
		if u, ok := find_user_by_id(uid); ok {
			role = u.role
			display_name = u.display_name
			username = u.username
			unread = unread_notification_count(uid)
		}
	}
	logged := uid > 0
	initial := display_name != "" ? initial_of(display_name) : ""
	nav := make([dynamic]Value)
	append(&nav, v_obj(Pair{"label", v_str("Home")}, Pair{"href", v_str("/")}, Pair{"key", v_str("home")}))
	if logged {
		append(&nav, v_obj(Pair{"label", v_str("Write")}, Pair{"href", v_str("/write")}, Pair{"key", v_str("write")}))
		append(&nav, v_obj(Pair{"label", v_str("Library")}, Pair{"href", v_str("/workspace/stories")}, Pair{"key", v_str("library")}))
		append(&nav, v_obj(Pair{"label", v_str("Workspace")}, Pair{"href", v_str("/workspace")}, Pair{"key", v_str("workspace")}))
		if is_admin_role(role) {
			append(&nav, v_obj(Pair{"label", v_str("Settings")}, Pair{"href", v_str("/workspace/settings")}, Pair{"key", v_str("settings")}))
		}
	} else {
		append(&nav, v_obj(Pair{"label", v_str("Sign in")}, Pair{"href", v_str("/login")}, Pair{"key", v_str("login")}))
		if registration_mode() != "closed" {
			label := registration_mode() == "invite" ? "Join with invite" : "Get started"
			append(&nav, v_obj(Pair{"label", v_str(label)}, Pair{"href", v_str("/register")}, Pair{"key", v_str("register")}))
		}
	}
	nav_list := make([]Value, len(nav))
	copy(nav_list, nav[:])
	return v_obj(
		Pair{"logged_in", v_bool(logged)},
		Pair{"id", v_int(uid)},
		Pair{"display_name", v_str(display_name)},
		Pair{"username", v_str(username)},
		Pair{"initial", v_str(initial)},
		Pair{"role", v_str(role)},
		Pair{"is_staff", v_bool(is_staff_role(role))},
		Pair{"is_admin", v_bool(is_admin_role(role))},
		Pair{"unread", v_int(i64(unread))},
		Pair{"inbox_label", v_str(unread > 0 ? fmt.tprintf("Inbox (%d)", unread) : "Inbox")},
		Pair{"can_register", v_bool(registration_mode() != "closed")},
		Pair{"signup_label", v_str(registration_mode() == "invite" ? "Join with invite" : "Get started")},
		Pair{"signup_class", v_str(button_classes_by_name("default", "sm", ""))},
		Pair{"nav", v_list(nav_list)},
	)
}

theme_site_value :: proc() -> Value {
	year := time.year(time.now())
	return v_obj(
		Pair{"name", v_str(site_name())},
		Pair{"tagline", v_str(site_tagline())},
		Pair{"description", v_str(site_description())},
		Pair{"url", v_str(base_url())},
		Pair{"year", v_int(i64(year))},
		Pair{"prefetch", v_str(prefetch_enabled() ? "on" : "off")},
	)
}

theme_tags_value :: proc() -> Value {
	tags := list_tags_with_counts()
	vals := make([]Value, len(tags))
	for t, i in tags {
		vals[i] = v_obj(
			Pair{"name", v_str(t.name)},
			Pair{"slug", v_str(t.slug)},
			Pair{"href", v_str(tag_href(t.slug))},
			Pair{"count", v_int(i64(t.count))},
		)
	}
	return v_list(vals)
}

theme_base_root :: proc(uid: i64) -> Value {
	root := v_obj()
	obj_put(&root, "site", theme_site_value())
	obj_put(&root, "user", theme_user_value(uid))
	return root
}

theme_prepare_root :: proc(root: ^Value, slug: string) {
	obj_put(root, "theme", v_obj(
		Pair{"slug", v_str(slug)},
		Pair{"class", v_str(fmt.tprintf("site theme-%s", slug))},
	))
	obj_put(root, "assets", v_obj(
		Pair{"icons", v_str(asset_url("/icons.svg"))},
		Pair{"runes", v_str(asset_url("/runes.css"))},
		Pair{"andvari", v_str(asset_url("/andvari.js"))},
		Pair{"bootstrap", v_str(asset_url("/bootstrap.js"))},
		Pair{"huginn", v_str(asset_url("/huginn.js"))},
		Pair{"wasm", v_str(asset_url("/app.wasm"))},
		Pair{"interactions", v_str(asset_url("/interactions.js"))},
		Pair{"theme", v_str(asset_url("/theme.js"))},
		Pair{"analytics", v_str(analytics_enabled() ? asset_url("/analytics.js") : "")},
	))
	obj_put(root, "andvari", v_obj(
		Pair{"search_input_home", v_str(andvari.search_input_class("home-search-group"))},
		Pair{"search_field_home", v_str(andvari.search_input_field_class("search-input"))},
		Pair{"search_button_home", v_str(andvari.search_input_button_class("search-btn"))},
		Pair{"empty", v_str(andvari.empty_state_class(""))},
		Pair{"empty_title", v_str("andvari-empty-title m-0 font-serif text-[26px] leading-[1.25] tracking-[-0.02em] text-foreground")},
		Pair{"empty_desc", v_str("andvari-empty-description mx-auto mt-2 max-w-[480px] text-muted-foreground text-sm leading-[1.55]")},
		Pair{"empty_actions", v_str("andvari-empty-actions flex justify-center gap-2 flex-wrap mt-[18px]")},
		Pair{"button_sm", v_str(button_classes_by_name("default", "sm", ""))},
		Pair{"button_ghost", v_str(button_classes_by_name("ghost", "default", ""))},
		Pair{"avatar_xl", v_str(andvari.avatar_class("xl"))},
		Pair{"avatar_fallback", v_str(andvari.avatar_fallback_class())},
	))
}

theme_attach_header :: proc(root: ^Value, active_key, query: string, title, desc, canonical: string) {
	obj_put(root, "nav", v_obj(
		Pair{"active", v_str(active_key)},
		Pair{"search_query", v_str(query)},
	))
	obj_put(root, "page", v_obj(
		Pair{"title", v_str(title)},
		Pair{"description", v_str(desc)},
		Pair{"canonical", v_str(canonical)},
	))
}

theme_page_link_active :: proc(key, active: string) -> string {
	return key == active ? "is-active" : ""
}

theme_query_href :: proc(base_path, q, tags_csv, tag_mode, author, sort: string, page: int) -> string {
	b := strings.builder_make()
	strings.write_string(&b, base_path)
	sep := false
	add :: proc(b: ^strings.Builder, sep: ^bool, key, value: string) {
		if sep^ do strings.write_byte(b, '&')
		else do strings.write_byte(b, '?')
		strings.write_string(b, key)
		strings.write_string(b, url_encode(value))
		sep^ = true
	}
	if len(q) > 0 do add(&b, &sep, "q=", q)
	if len(tags_csv) > 0 {
		add(&b, &sep, "tags=", tags_csv)
		if tag_mode == "and" do add(&b, &sep, "tag_mode=", "and")
	}
	if len(author) > 0 do add(&b, &sep, "author=", author)
	if len(sort) > 0 do add(&b, &sep, "sort=", sort)
	if page > 1 do add(&b, &sep, "page=", fmt.tprintf("%d", page))
	return strings.to_string(b)
}

theme_home_filter_href :: proc(q, tags_csv, tag_mode, author, sort: string, page: int) -> string {
	return strings.concatenate([]string{theme_query_href("/", q, tags_csv, tag_mode, author, sort, page), "#latest"}, context.allocator)
}

theme_active_poster_profile :: proc() -> string {
	return proggen_normalize_profile(theme_runtime_get(public_theme()).manifest.poster)
}

theme_manifest_value :: proc(meta_text: string) -> (Value, bool) {
	mp, mok := get_page_by_slug("manifest", true)
	if !mok do return v_obj(), false
	m_title := len(mp.title) > 0 ? mp.title : "Manifesto"
	m_desc := strings.trim_space(mp.excerpt)
	if len(m_desc) == 0 do m_desc = excerpt(mp.body, 170)
	manifest_val := v_obj(
		Pair{"title", v_str(m_title)},
		Pair{"excerpt", v_str(m_desc)},
		Pair{"body_html", v_str(enhance_img_srcset(story_html(mp.body), "(min-width: 760px) 720px, 100vw"))},
		Pair{"href", v_str(page_public_href("manifest"))},
		Pair{"updated", v_str(format_date(mp.published_at > 0 ? mp.published_at : mp.updated_at))},
		Pair{"meta", v_str(meta_text)},
	)
	return manifest_val, true
}

theme_stats_text :: proc() -> string {
	tags := list_tags_with_counts()
	_, total, _ := feed_query(1, 1, "", "", "", "")
	return fmt.tprintf("%02d 篇文章 · %02d 个标签", total, len(tags))
}

@(private = "file")
theme_html_text :: proc(raw: string) -> string {
	b := strings.builder_make()
	in_tag := false
	i := 0
	for i < len(raw) {
		ch := raw[i]
		if ch == '<' {
			in_tag = true
			i += 1
			continue
		}
		if in_tag {
			if ch == '>' do in_tag = false
			i += 1
			continue
		}
		if ch == '&' {
			if strings.has_prefix(raw[i:], "&amp;") {
				strings.write_byte(&b, '&'); i += 5; continue
			} else if strings.has_prefix(raw[i:], "&lt;") {
				strings.write_byte(&b, '<'); i += 4; continue
			} else if strings.has_prefix(raw[i:], "&gt;") {
				strings.write_byte(&b, '>'); i += 4; continue
			} else if strings.has_prefix(raw[i:], "&quot;") {
				strings.write_byte(&b, '"'); i += 6; continue
			} else if strings.has_prefix(raw[i:], "&#39;") {
				strings.write_byte(&b, '\''); i += 5; continue
			} else if strings.has_prefix(raw[i:], "&nbsp;") {
				strings.write_byte(&b, ' '); i += 6; continue
			}
		}
		if ch == '\n' || ch == '\r' || ch == '\t' {
			strings.write_byte(&b, ' ')
		} else {
			strings.write_byte(&b, ch)
		}
		i += 1
	}
	// collapse whitespace
	out := strings.builder_make()
	last_space := false
	for ch in strings.trim_space(strings.to_string(b)) {
		if ch == ' ' {
			if !last_space do strings.write_rune(&out, ch)
			last_space = true
		} else {
			strings.write_rune(&out, ch)
			last_space = false
		}
	}
	return strings.to_string(out)
}

@(private = "file")
theme_heading_slug :: proc(text: string) -> string {
	b := strings.builder_make()
	last_dash := false
	for ch in text {
		c := ch
		if c >= 'A' && c <= 'Z' do c += 32
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') {
			if len(strings.to_string(b)) >= 56 do break
			strings.write_rune(&b, c)
			last_dash = false
		} else if !last_dash && len(strings.to_string(b)) > 0 {
			strings.write_byte(&b, '-')
			last_dash = true
		}
	}
	return strings.trim_right(strings.to_string(b), "-")
}

@(private = "file")
theme_index_ci :: proc(haystack, needle: string) -> int {
	if len(needle) == 0 do return 0
	if len(haystack) < len(needle) do return -1
	for i in 0..=len(haystack) - len(needle) {
		ok := true
		for j in 0..<len(needle) {
			a := haystack[i + j]
			b := needle[j]
			if a >= 'A' && a <= 'Z' do a += 32
			if b >= 'A' && b <= 'Z' do b += 32
			if a != b { ok = false; break }
		}
		if ok do return i
	}
	return -1
}

theme_toc_prepare :: proc(raw_body: string, pre_sanitized := false) -> (string, []Value, bool) {
	html := enhance_img_srcset(pre_sanitized ? raw_body : story_html(raw_body), "(min-width: 760px) 720px, 100vw")
	out := strings.builder_make()
	toc_dyn := make([dynamic]Value)
	used := make(map[string]int)
	i := 0
	consumed := 0
	for i < len(html) {
		tag := ""
		if i + 3 < len(html) && html[i] == '<' {
			c1 := html[i + 1]
			c2 := html[i + 2]
			if (c1 == 'h' || c1 == 'H') && c2 >= '2' && c2 <= '3' {
				after := html[i + 3]
				if after == '>' || after == ' ' || after == '\t' || after == '\n' || after == '\r' {
					tag = c2 == '2' ? "h2" : "h3"
				}
			}
		}
		if len(tag) == 0 {
			i += 1
			continue
		}
		open_end := strings.index_byte(html[i:], '>')
		if open_end < 0 do break
		open_end += i
		close_tag := tag == "h2" ? "</h2>" : "</h3>"
		close_rel := theme_index_ci(html[open_end + 1:], close_tag)
		if close_rel < 0 do break
		close_start := open_end + 1 + close_rel
		content := html[open_end + 1:close_start]
		text := theme_html_text(content)
		if len(text) > 0 {
			strings.write_string(&out, html[consumed:i])
			open_tag := html[i:open_end]
			strings.write_string(&out, open_tag)
			base := theme_heading_slug(text)
			if len(base) == 0 do base = fmt.tprintf("section-%d", len(toc_dyn) + 1)
			id := base
			n := used[base]
			if n > 0 {
				id = fmt.tprintf("%s-%d", base, n + 1)
			}
			used[base] = n + 1
			for used[id] > 0 && id != base {
				n += 1
				id = fmt.tprintf("%s-%d", base, n + 1)
				used[base] = n + 1
			}
			strings.write_string(&out, ` id="`)
			strings.write_string(&out, id)
			strings.write_string(&out, `"`)
			strings.write_byte(&out, '>')
			strings.write_string(&out, html[open_end + 1:close_start])
			strings.write_string(&out, html[close_start:close_start + len(close_tag)])
			consumed = close_start + len(close_tag)
			append(&toc_dyn, v_obj(
				Pair{"id", v_str(id)},
				Pair{"href", v_str(fmt.tprintf("#%s", id))},
				Pair{"text", v_str(text)},
				Pair{"level", v_int(tag == "h3" ? 3 : 2)},
				Pair{"item_class", v_str(tag == "h3" ? "story-toc-item story-toc-h3" : "story-toc-item story-toc-h2")},
			))
			i = consumed
			continue
		}
		i = open_end + 1
	}
	strings.write_string(&out, html[consumed:])
	return strings.to_string(out), toc_dyn[:], len(toc_dyn) > 0
}

@(private = "file")
theme_related_add :: proc(items: []Story, seen: ^map[i64]bool, profile: string, out: ^[dynamic]Value) {
	for s in items {
		if len(out^) >= 3 do break
		if seen^[s.id] do continue
		seen^[s.id] = true
		card := theme_card_values(s)
		if len(s.cover_image) == 0 do theme_attach_poster(&card, s, profile)
		obj_put(&card, "related_index", v_int(i64(len(out^)) + 1))
		append(out, card)
	}
}

theme_related_cards :: proc(st: Story, profile: string) -> []Value {
	related_dyn := make([dynamic]Value)
	seen := make(map[i64]bool)
	seen[st.id] = true
	if len(st.tags) > 0 {
		same, _, _ := feed_query(1, 6, st.tags[0].slug, "", "", "")
		theme_related_add(same, &seen, profile, &related_dyn)
	}
	if len(related_dyn) < 3 {
		latest, _, _ := feed_query(1, 8, "", "", "", "")
		theme_related_add(latest, &seen, profile, &related_dyn)
	}
	return related_dyn[:]
}

theme_featured_card :: proc(s: Story, index: int, profile: string) -> Value {
	card := theme_card_values(s)
	if len(s.cover_image) == 0 do theme_attach_poster(&card, s, profile)
	obj_put(&card, "panel_index", v_int(i64(index)))
	panel_class := index == 0 ? "panel panel-1 is-on" : fmt.tprintf("panel panel-%d", index + 1)
	obj_put(&card, "panel_class", v_str(panel_class))
	obj_put(&card, "panel_selected", v_str(index == 0 ? "true" : "false"))
	return card
}

theme_home_root :: proc(req: ^server.Request, uid: i64) -> Value {
	root := theme_base_root(uid)
	q := strings.trim_space(theme_query_param(req.query, "q"))
	legacy_tag := strings.trim_space(theme_query_param(req.query, "tag"))
	author := strings.trim_space(theme_query_param(req.query, "author"))
	sort := strings.to_lower(strings.trim_space(theme_query_param(req.query, "sort")), context.allocator)
	if sort != "popular" do sort = ""
	tag_mode := strings.to_lower(strings.trim_space(theme_query_param(req.query, "tag_mode")), context.allocator)
	if tag_mode != "and" do tag_mode = "or"
	page := int(parse_i64_or_zero(theme_query_param(req.query, "page")))
	if page < 1 do page = 1
	selected_tags := theme_parse_home_tags(req.query)
	tags_csv := theme_tag_list_csv(selected_tags)
	selected_count := len(selected_tags)
	stories, total, cur_page := feed_query(page, PAGE_SIZE, "", q, author, sort, selected_tags, tag_mode)
	cards := make([]Value, len(stories))
	for s, i in stories {
		card := theme_card_values(s)
		obj_put(&card, "row_style", v_str(fmt.tprintf("--i:%d", i)))
		cards[i] = card
	}
	pinned := list_pinned_stories(5)
	pinned_cards := make([]Value, len(pinned))
	for s, i in pinned do pinned_cards[i] = theme_card_values(s)
	poster_profile := theme_active_poster_profile()
	featured_dyn := make([dynamic]Value)
	unfiltered := len(q) == 0 && selected_count == 0 && len(author) == 0 && sort == "" && page == 1
	if unfiltered && total > 0 {
		seen_ids := make(map[i64]bool)
		for s in pinned {
			if len(featured_dyn) >= 5 do break
			if seen_ids[s.id] do continue
			seen_ids[s.id] = true
			append(&featured_dyn, theme_featured_card(s, len(featured_dyn), poster_profile))
		}
		for s in stories {
			if len(featured_dyn) >= 5 do break
			if seen_ids[s.id] do continue
			seen_ids[s.id] = true
			append(&featured_dyn, theme_featured_card(s, len(featured_dyn), poster_profile))
		}
	}
	featured := featured_dyn[:]
	tags := list_public_tags()
	top_count := len(tags) < 5 ? len(tags) : 5
	tag_label_b := strings.builder_make()
	tag_heading_b := strings.builder_make()
	for slug, si in selected_tags {
		label := slug
		for t in tags {
			if t.slug == slug {
				label = t.name
				break
			}
		}
		if si > 0 {
			strings.write_string(&tag_label_b, " + ")
			strings.write_string(&tag_heading_b, " + ")
		}
		strings.write_string(&tag_label_b, label)
		strings.write_byte(&tag_heading_b, '#')
		strings.write_string(&tag_heading_b, label)
	}
	tag_label := strings.to_string(tag_label_b)
	tag_heading := strings.to_string(tag_heading_b)
	tag_vals_dyn := make([dynamic]Value, 0, len(tags) + len(selected_tags))
	extra_dyn := make([dynamic]Value)
	for t, i in tags {
		selected := theme_tag_list_contains(selected_tags, t.slug)
		toggled := theme_tag_list_toggle(selected_tags, t.slug)
		toggled_csv := theme_tag_list_csv(toggled)
		toggled_mode := len(toggled) >= 2 ? tag_mode : "or"
		filter_href := theme_home_filter_href(q, toggled_csv, toggled_mode, author, sort, 1)
		button_class := "tag-btn"
		if selected do button_class = "tag-btn is-active"
		if selected && i >= top_count {
			button_class = "tag-btn is-active is-extra"
		}
		val := v_obj(
			Pair{"name", v_str(t.name)},
			Pair{"slug", v_str(t.slug)},
			Pair{"href", v_str(tag_href(t.slug))},
			Pair{"filter_href", v_str(filter_href)},
			Pair{"count", v_int(i64(t.count))},
			Pair{"count_label", v_str(fmt.tprintf("%02d", t.count))},
			Pair{"selected", v_bool(selected)},
			Pair{"pressed", v_str(selected ? "true" : "false")},
			Pair{"button_class", v_str(button_class)},
		)
		append(&tag_vals_dyn, val)
		if selected && i >= top_count {
			append(&extra_dyn, val)
		}
	}
	for slug in selected_tags {
		found := false
		for t in tags {
			if t.slug == slug {
				found = true
				break
			}
		}
		if found do continue
		toggled := theme_tag_list_toggle(selected_tags, slug)
		toggled_csv := theme_tag_list_csv(toggled)
		toggled_mode := len(toggled) >= 2 ? tag_mode : "or"
		filter_href := theme_home_filter_href(q, toggled_csv, toggled_mode, author, sort, 1)
		val := v_obj(
			Pair{"name", v_str(slug)},
			Pair{"slug", v_str(slug)},
			Pair{"href", v_str(tag_href(slug))},
			Pair{"filter_href", v_str(filter_href)},
			Pair{"count", v_int(0)},
			Pair{"count_label", v_str("00")},
			Pair{"selected", v_bool(true)},
			Pair{"pressed", v_str("true")},
			Pair{"button_class", v_str("tag-btn is-active is-extra")},
		)
		append(&tag_vals_dyn, val)
		append(&extra_dyn, val)
	}
	tag_vals := tag_vals_dyn[:]
	top_tags := tag_vals[:top_count]
	extra_tags := extra_dyn[:]
	ticker_dyn := make([dynamic]Value)
	ticker_tags_b := strings.builder_make()
	tagline := strings.trim_space(site_tagline())
	if len(tagline) > 0 do append(&ticker_dyn, v_obj(Pair{"text", v_str(tagline)}))
	for t, ti in tags {
		if ti >= 5 do break
		if ti > 0 do strings.write_byte(&ticker_tags_b, ',')
		strings.write_string(&ticker_tags_b, t.name)
		append(&ticker_dyn, v_obj(Pair{"text", v_str(fmt.tprintf("# %s", t.name))}))
	}
	ticker_site := strings.trim_space(site_name())
	if len(ticker_site) == 0 do ticker_site = "MUNINN"
	append(&ticker_dyn, v_obj(Pair{"text", v_str(ticker_site)}))
	ticker_items := ticker_dyn[:]
	ticker_tags := strings.to_string(ticker_tags_b)
	stats_text := fmt.tprintf("%02d 篇文章 · %02d 个标签", total, len(tag_vals))
	pages := (total + PAGE_SIZE - 1) / PAGE_SIZE
	if pages < 1 do pages = 1
	heading := "Latest stories"
	if len(q) > 0 {
		heading = fmt.tprintf("Search results for “%s”", q)
	} else if selected_count > 0 {
		heading = fmt.tprintf("#%s", tag_heading)
	} else if len(author) > 0 {
		heading = fmt.tprintf("Stories by @%s", author)
	} else if sort == "popular" {
		heading = "Popular stories"
	}
	desc := strings.trim_space(site_description())
	if len(desc) == 0 do desc = "A quiet place for thoughtful stories, written by people like you."
	head_title := site_name()
	if len(q) > 0 {
		head_title = fmt.tprintf("Search: %s — %s", q, site_name())
	} else if selected_count > 0 {
		head_title = fmt.tprintf("%s — %s", tag_heading, site_name())
	}
	base_path := "/"
	has_filter := len(q) > 0 || selected_count > 0 || len(author) > 0
	has_selected := selected_count > 0
	selected_tag_val := len(selected_tags) == 1 ? selected_tags[0] : legacy_tag
	tag_all_href := theme_home_filter_href(q, "", "", author, sort, 1)
	latest_href := theme_query_href(base_path, q, tags_csv, tag_mode, author, "", 1)
	popular_href := theme_query_href(base_path, q, tags_csv, tag_mode, author, "popular", 1)
	prev_href := theme_query_href(base_path, q, tags_csv, tag_mode, author, sort, cur_page - 1)
	next_href := theme_query_href(base_path, q, tags_csv, tag_mode, author, sort, cur_page + 1)
	mode_or_href := theme_home_filter_href(q, tags_csv, "or", author, sort, 1)
	mode_and_href := theme_home_filter_href(q, tags_csv, "and", author, sort, 1)
	mode_toggle_href := theme_home_filter_href(q, tags_csv, tag_mode == "and" ? "or" : "and", author, sort, 1)
	manifest_val, has_manifest := theme_manifest_value(stats_text)
	obj_put(&root, "home", v_obj(
		Pair{"heading", v_str(heading)},
		Pair{"stories", v_list(cards)},
		Pair{"featured", v_list(featured)},
		Pair{"has_featured", v_bool(len(featured) > 0)},
		Pair{"featured_count", v_int(i64(len(featured)))},
		Pair{"ticker_items", v_list(ticker_items)},
		Pair{"ticker_tags", v_str(ticker_tags)},
		Pair{"stats_text", v_str(stats_text)},
		Pair{"count_label", v_str(fmt.tprintf("%02d", len(stories)))},
		Pair{"poster_profile", v_str(poster_profile)},
		Pair{"pinned_stories", v_list(pinned_cards)},
		Pair{"has_pinned", v_bool(len(pinned_cards) > 0)},
		Pair{"pinned_count", v_int(i64(len(pinned_cards)))},
		Pair{"manifest", manifest_val},
		Pair{"has_manifest", v_bool(has_manifest)},
		Pair{"count", v_int(i64(total))},
		Pair{"tags", v_list(tag_vals)},
		Pair{"top_tags", v_list(top_tags)},
		Pair{"extra_tags", v_list(extra_tags)},
		Pair{"has_tags", v_bool(len(tag_vals) > 0)},
		Pair{"tags_param", v_str(tags_csv)},
		Pair{"tags_selected_count", v_int(i64(selected_count))},
		Pair{"has_selected_tags", v_bool(has_selected)},
		Pair{"tag_mode", v_str(tag_mode)},
		Pair{"tag_mode_label", v_str(tag_mode == "and" ? "AND" : "OR")},
		Pair{"tag_mode_title", v_str(tag_mode == "and" ? "全部匹配 (AND)" : "任一匹配 (OR)")},
		Pair{"show_tag_mode_toggle", v_bool(selected_count >= 2)},
		Pair{"tag_mode_or_pressed", v_str(tag_mode == "or" ? "true" : "false")},
		Pair{"tag_mode_and_pressed", v_str(tag_mode == "and" ? "true" : "false")},
		Pair{"tag_mode_toggle_href", v_str(mode_toggle_href)},
		Pair{"tag_mode_or_href", v_str(mode_or_href)},
		Pair{"tag_mode_and_href", v_str(mode_and_href)},
		Pair{"tag_all_href", v_str(tag_all_href)},
		Pair{"tag_all_class", v_str(selected_count == 0 ? "tag-btn tag-all is-active" : "tag-btn tag-all")},
		Pair{"tag_all_pressed", v_str(selected_count == 0 ? "true" : "false")},
		Pair{"tag_selected_text", v_str(selected_count > 0 ? fmt.tprintf("已选 %d 个", selected_count) : "未选标签")},
		Pair{"all_tag_count_label", v_str(fmt.tprintf("%02d", len(tag_vals)))},
		Pair{"empty", v_bool(total == 0)},
		Pair{"query", v_str(q)},
		Pair{"tag", v_str(selected_tag_val)},
		Pair{"tag_label", v_str(tag_label)},
		Pair{"author", v_str(author)},
		Pair{"sort", v_str(sort)},
		Pair{"has_filter", v_bool(has_filter)},
		Pair{"show_heading", v_bool(has_filter || sort == "popular")},
		Pair{"searching", v_bool(len(q) > 0)},
		Pair{"latest_href", v_str(latest_href)},
		Pair{"popular_href", v_str(popular_href)},
		Pair{"latest_class", v_str(sort == "" ? "sort-link is-active" : "sort-link")},
		Pair{"popular_class", v_str(sort == "popular" ? "sort-link is-active" : "sort-link")},
		Pair{"has_author", v_bool(len(author) > 0)},
		Pair{"author_label", v_str(len(author) > 0 ? fmt.tprintf("Filtered to @%s", author) : "")},
		Pair{"empty_title", v_str(has_filter ? "No matching stories." : "Nothing published yet.")},
		Pair{"empty_text", v_str(has_filter ? "Try a different search or topic." : "Be the first to put something thoughtful into the world.")},
		Pair{"has_prev", v_bool(cur_page > 1)},
		Pair{"has_next", v_bool(cur_page < pages)},
		Pair{"prev_href", v_str(prev_href)},
		Pair{"next_href", v_str(next_href)},
		Pair{"page_label", v_str(fmt.tprintf("Page %d of %d", cur_page, pages))},
	))
	theme_attach_header(&root, "home", q, head_title, desc, "/")
	return root
}

theme_page_root :: proc(uid: i64, p: Page) -> Value {
	root := theme_base_root(uid)
	title := len(p.title) > 0 ? p.title : "Page"
	desc := strings.trim_space(p.excerpt)
	if len(desc) == 0 do desc = excerpt(p.body, 170)
	body_html := enhance_img_srcset(story_html(p.body), "(min-width: 760px) 720px, 100vw")
	obj_put(&root, "page_data", v_obj(
		Pair{"title", v_str(title)},
		Pair{"slug", v_str(p.slug)},
		Pair{"excerpt", v_str(desc)},
		Pair{"body_html", v_str(body_html)},
		Pair{"href", v_str(page_public_href(p.slug))},
		Pair{"author_name", v_str(p.author_name)},
		Pair{"updated", v_str(format_date(p.published_at > 0 ? p.published_at : p.updated_at))},
	))
	theme_attach_header(&root, "page", "", fmt.tprintf("%s — %s", title, site_name()), desc, page_public_href(p.slug))
	return root
}

theme_story_slots :: proc(st: Story, uid: i64, can_comment, can_clap, can_bookmark, bookmarked: bool, clap_total, mine_count: int, comments_html: string) -> (clap_html, bookmark_html, comments_slot: string) {
	if can_clap {
		b := strings.builder_make()
		strings.write_string(&b, `<div class="clap-controls" data-clap-controls="1">`)
		strings.write_string(&b, `<button class="clap-btn`)
		if mine_count > 0 do strings.write_string(&b, " is-clapped")
		if mine_count >= 50 do strings.write_string(&b, " is-maxed")
		strings.write_string(&b, `" type="button" data-clap-button="1" data-story-id="`)
		strings.write_string(&b, fmt.tprintf("%d", st.id))
		strings.write_string(&b, `" data-clap-count="`)
		strings.write_string(&b, fmt.tprintf("%d", clap_total))
		strings.write_string(&b, `" data-clap-mine="`)
		strings.write_string(&b, fmt.tprintf("%d", mine_count))
		strings.write_string(&b, `" data-clap-max="50" aria-label="Clap for this story" aria-pressed="`)
		strings.write_string(&b, mine_count > 0 ? "true" : "false")
		strings.write_string(&b, `"><svg class="icon" aria-hidden="true"><use href="`)
		strings.write_string(&b, asset_url("/icons.svg"))
		strings.write_string(&b, `#clap"></use></svg><span class="clap-label">Clap</span></button>`)
		strings.write_string(&b, `<span class="clap-count" data-clap-total="1">`)
		strings.write_string(&b, fmt.tprintf("%d", clap_total))
		strings.write_string(&b, `</span><span class="clap-hint">up to 50 claps</span></div>`)
		clap_html = strings.to_string(b)
	}
	if can_bookmark {
		b := strings.builder_make()
		strings.write_string(&b, `<form class="bookmark-form" method="POST" data-ui-id="story.bookmark" action="/story/`)
		strings.write_string(&b, fmt.tprintf("%d", st.id))
		strings.write_string(&b, `">`)
		strings.write_string(&b, `<input type="hidden" name="story_id" value="`)
		strings.write_string(&b, fmt.tprintf("%d", st.id))
		strings.write_string(&b, `" /><input type="hidden" name="intent" value="bookmark" /><button class="bookmark-btn`)
		if bookmarked do strings.write_string(&b, " is-bookmarked")
		strings.write_string(&b, `" type="submit">`)
		strings.write_string(&b, bookmarked ? "Saved" : "Bookmark")
		strings.write_string(&b, `</button></form>`)
		bookmark_html = strings.to_string(b)
	}
	comments_slot = comments_html
	return
}

theme_render_comment_thread :: proc(out: ^strings.Builder, comments: []Comment, parent: i64, depth: int, story_id: i64, uid: i64, is_staff, can_comment: bool) {
	for c in comments {
		if c.parent_id != parent do continue
		cls := depth > 0 ? "comment-item is-reply" : "comment-item"
		strings.write_string(out, `<article class="`)
		strings.write_string(out, cls)
		strings.write_string(out, `" id="`)
		strings.write_string(out, fmt.tprintf("%d", c.id))
		strings.write_string(out, `" style="--comment-depth: `)
		strings.write_string(out, fmt.tprintf("%d", depth))
		strings.write_string(out, `">`)
		strings.write_string(out, `<div class="comment-meta"><a class="comment-author" href="/u/`)
		strings.write_string(out, html_escape_text(c.author_username))
		strings.write_string(out, `">`)
		strings.write_string(out, html_escape_text(c.author_name))
		strings.write_string(out, `</a><span class="meta-dot">·</span><span class="comment-date">`)
		strings.write_string(out, html_escape_text(format_date(c.created_at)))
		strings.write_string(out, `</span>`)
		if uid > 0 && (uid == c.author_id || is_staff) {
			strings.write_string(out, `<form class="comment-hide-form" method="POST" action="/story/`)
			strings.write_string(out, fmt.tprintf("%d", story_id))
			strings.write_string(out, `"><input type="hidden" name="story_id" value="`)
			strings.write_string(out, fmt.tprintf("%d", story_id))
			strings.write_string(out, `" /><input type="hidden" name="comment_id" value="`)
			strings.write_string(out, fmt.tprintf("%d", c.id))
			strings.write_string(out, `" /><input type="hidden" name="intent" value="hide" /><button class="comment-hide" type="submit">Hide</button></form>`)
		}
		strings.write_string(out, `</div><p class="comment-body">`)
		strings.write_string(out, html_escape_text(c.body))
		strings.write_string(out, `</p>`)
		if uid > 0 && uid != c.author_id {
			strings.write_string(out, `<details class="comment-report"><summary class="comment-report-toggle">Report</summary><form class="comment-report-form" method="POST" action="/story/`)
			strings.write_string(out, fmt.tprintf("%d", story_id))
			strings.write_string(out, `"><input type="hidden" name="story_id" value="`)
			strings.write_string(out, fmt.tprintf("%d", story_id))
			strings.write_string(out, `" /><input type="hidden" name="comment_id" value="`)
			strings.write_string(out, fmt.tprintf("%d", c.id))
			strings.write_string(out, `" /><input type="hidden" name="intent" value="report" /><div class="comment-report-field"><div class="andvari-input-group flex items-center gap-1.5 w-full h-9 p-[3px] pl-2.5 border border-input rounded-md bg-background"><input class="andvari-input-group-field comment-report-reason" name="reason" maxlength="500" placeholder="What's wrong with this response?" aria-label="Report reason" /><button class="andvari-input-group-button comment-report-submit" type="submit">Submit report</button></div></div></form></details>`)
		}
		if can_comment {
			strings.write_string(out, `<details class="comment-reply"><summary class="comment-reply-toggle">Reply</summary><form class="comment-form is-reply" method="POST" data-ui-id="comment.reply" action="/story/`)
			strings.write_string(out, fmt.tprintf("%d", story_id))
			strings.write_string(out, `"><input type="hidden" name="story_id" value="`)
			strings.write_string(out, fmt.tprintf("%d", story_id))
			strings.write_string(out, `" /><input type="hidden" name="parent_id" value="`)
			strings.write_string(out, fmt.tprintf("%d", c.id))
			strings.write_string(out, `" /><textarea class="comment-input" name="body" rows="2" placeholder="Write a reply…" required="required"></textarea><div class="comment-actions"><button class="comment-submit" type="submit">Reply</button></div></form></details>`)
		}
		strings.write_string(out, `</article>`)
		theme_render_comment_thread(out, comments, c.id, depth + 1, story_id, uid, is_staff, can_comment)
	}
}

theme_story_root :: proc(req: ^server.Request, uid: i64) -> (Value, string, string, string, bool) {
	id_raw := ""
	if strings.has_prefix(req.path, "/story/") {
		id_raw = strings.trim_right(req.path[len("/story/"):], "/")
	}
	id, ok := parse_i64(id_raw)
	if !ok do return {}, "", "", "", false
	st, found := get_story(id)
	if !found do return {}, "", "", "", false
	if _, _, deleted, mok := story_meta(id); !mok || deleted do return {}, "", "", "", false
	if st.status != "published" {
		role := server.get_local(req, "role")
		is_author := uid > 0 && uid == st.author_id
		is_preview := false
		if !is_author {
			ptoken := theme_query_param(req.query, "preview")
			if len(ptoken) > 0 && len(st.preview_token) > 0 && ptoken == st.preview_token do is_preview = true
		}
		if !is_author && !is_preview do return {}, "", "", "", false
	}
	root := theme_base_root(uid)
	role := server.get_local(req, "role")
	is_staff := is_staff_role(role)
	title := st.title
	if len(title) == 0 do title = "Untitled"
	tags := make([]Value, len(st.tags))
	for t, i in st.tags {
		tags[i] = v_obj(Pair{"name", v_str(t.name)}, Pair{"href", v_str(tag_href(t.slug))})
	}
	comments_raw := list_comments(id)
	comment_vals := make([]Value, len(comments_raw))
	for c, i in comments_raw {
		comment_vals[i] = v_obj(
			Pair{"id", v_int(c.id)},
			Pair{"id_raw", v_str(fmt.tprintf("%d", c.id))},
			Pair{"author_name", v_str(c.author_name)},
			Pair{"author_href", v_str(fmt.tprintf("/u/%s", c.author_username))},
			Pair{"body", v_str(c.body)},
			Pair{"date", v_str(format_date(c.created_at))},
			Pair{"can_hide", v_bool(uid > 0 && (uid == c.author_id || is_staff))},
			Pair{"can_report", v_bool(uid > 0 && uid != c.author_id)},
		)
	}
	coauthors := list_story_collaborators(id)
	coauthor_text := ""
	if len(coauthors) > 0 {
		cb := strings.builder_make()
		strings.write_string(&cb, "with ")
		for c, ci in coauthors {
			if ci > 0 do strings.write_string(&cb, ", ")
			strings.write_string(&cb, c.display_name)
		}
		coauthor_text = strings.to_string(cb)
	}
	total_claps := clap_total(id)
	mine_count := clap_mine(id, uid)
	bookmarked := uid > 0 && is_bookmarked(uid, id)
	draft := st.status != "published"
	is_author := uid > 0 && uid == st.author_id
	draft_banner := "Draft preview — only you can see this."
	if draft && !is_author do draft_banner = "Shared draft preview — not published yet."
	can_comment := uid > 0 && !draft
	can_clap := uid > 0 && !draft && claps_enabled()
	can_bookmark := uid > 0 && !draft
	comments_enabled := comments_enabled()
	// Build comments slot markup.
	cb := strings.builder_make()
	if comments_enabled {
		strings.write_string(&cb, `<section class="comments" id="comments">`)
		strings.write_string(&cb, `<h2 class="comments-heading">Responses (`)
		strings.write_string(&cb, fmt.tprintf("%d", len(comments_raw)))
		strings.write_string(&cb, `)</h2>`)
		if can_comment {
			strings.write_string(&cb, `<form class="comment-form" method="POST" data-ui-id="comment.create" action="/story/`)
			strings.write_string(&cb, fmt.tprintf("%d", id))
			strings.write_string(&cb, `"><input type="hidden" name="story_id" value="`)
			strings.write_string(&cb, fmt.tprintf("%d", id))
			strings.write_string(&cb, `" /><input type="hidden" name="parent_id" value="0" /><textarea class="comment-input" name="body" rows="3" placeholder="Write a response…" required="required"></textarea><div class="comment-actions"><button class="comment-submit" type="submit">Respond</button></div></form>`)
		} else {
			strings.write_string(&cb, `<p class="comment-signin"><a href="/login">Sign in</a> to respond.</p>`)
		}
		if len(comments_raw) == 0 {
			strings.write_string(&cb, `<p class="comment-empty">No responses yet. Start the conversation.</p>`)
		} else {
			strings.write_string(&cb, `<div class="comment-list">`)
			theme_render_comment_thread(&cb, comments_raw, 0, 0, id, uid, is_staff, can_comment)
			strings.write_string(&cb, `</div>`)
		}
		strings.write_string(&cb, `</section>`)
	}
	comments_html := strings.to_string(cb)
	clap_html, bookmark_html, comments_slot := theme_story_slots(st, uid, can_comment, can_clap, can_bookmark, bookmarked, total_claps, mine_count, comments_html)
	content_html := story_content_html(st)
	body_html, toc_items, has_toc := theme_toc_prepare(content_html, true)
	aside_modules_html := render_story_attachment_modules(id, "sidebar", title)
	has_aside_modules := len(aside_modules_html) > 0
	has_aside := has_toc || has_aside_modules
	poster_profile := theme_active_poster_profile()
	related_cards := theme_related_cards(st, poster_profile)
	manifest_val, has_manifest := theme_manifest_value(theme_stats_text())
	obj_put(&root, "story", v_obj(
		Pair{"found", v_bool(true)},
		Pair{"id", v_int(st.id)},
		Pair{"story_id", v_int(st.id)},
		Pair{"story_id_raw", v_str(fmt.tprintf("%d", id))},
		Pair{"title", v_str(title)},
		Pair{"subtitle", v_str(st.subtitle)},
		Pair{"tags", v_list(tags)},
		Pair{"body_html", v_str(body_html)},
		Pair{"toc", v_list(toc_items)},
		Pair{"has_toc", v_bool(has_toc)},
		Pair{"aside_modules", v_str(aside_modules_html)},
		Pair{"has_aside_modules", v_bool(has_aside_modules)},
		Pair{"has_aside", v_bool(has_aside)},
		Pair{"layout_class", v_str(has_aside ? "story-layout has-toc has-aside" : "story-layout no-toc")},
		Pair{"related", v_list(related_cards)},
		Pair{"has_related", v_bool(len(related_cards) > 0)},
		Pair{"manifest", manifest_val},
		Pair{"has_manifest", v_bool(has_manifest)},
		Pair{"error", v_str("")},
		Pair{"author_name", v_str(st.author_name)},
		Pair{"author_username", v_str(st.author_username)},
		Pair{"author_href", v_str(fmt.tprintf("/u/%s", st.author_username))},
		Pair{"coauthor_text", v_str(coauthor_text)},
		Pair{"date", v_str(format_date(st.published_at > 0 ? st.published_at : st.updated_at))},
		Pair{"read_time", v_str(fmt.tprintf("%d min read", reading_time(st.body)))},
		Pair{"cover_image", v_str(st.cover_image)},
		Pair{"cover_srcset", v_str(image_srcset(st.cover_image))},
		Pair{"draft", v_bool(draft)},
		Pair{"is_author", v_bool(is_author)},
		Pair{"edit_href", v_str(write_path(st.id))},
		Pair{"can_comment", v_bool(can_comment)},
		Pair{"can_clap", v_bool(can_clap)},
		Pair{"can_bookmark", v_bool(can_bookmark)},
		Pair{"can_react", v_bool(can_clap || can_bookmark)},
		Pair{"bookmarked", v_bool(bookmarked)},
		Pair{"bookmark_label", v_str(bookmarked ? "Saved" : "Bookmark")},
		Pair{"clap_total", v_int(i64(total_claps))},
		Pair{"clap_total_text", v_str(fmt.tprintf("%d", total_claps))},
		Pair{"clap_mine", v_int(i64(mine_count))},
		Pair{"clap_mine_text", v_str(fmt.tprintf("%d", mine_count))},
		Pair{"comments_enabled", v_bool(comments_enabled)},
		Pair{"can_comment_visible", v_bool(can_comment)},
		Pair{"comments", v_list(comment_vals)},
		Pair{"comments_empty", v_bool(len(comment_vals) == 0)},
		Pair{"comments_heading", v_str(fmt.tprintf("Responses (%d)", len(comment_vals)))},
		Pair{"comment_action", v_str(fmt.tprintf("/story/%d", id))},
		Pair{"draft_banner", v_str(draft ? draft_banner : "")},
		Pair{"is_staff", v_bool(is_staff)},
		Pair{"slots", v_obj(
			Pair{"clap", v_str(clap_html)},
			Pair{"bookmark", v_str(bookmark_html)},
			Pair{"comments", v_str(comments_slot)},
		)},
	))
	head_title := fmt.tprintf("%s — %s", title, site_name())
	desc := len(st.subtitle) > 0 ? st.subtitle : excerpt(st.body, 160)
	canonical := story_path(st.id)
	theme_attach_header(&root, "story", "", head_title, desc, canonical)
	return root, clap_html, bookmark_html, comments_slot, true
}

theme_profile_root :: proc(req: ^server.Request, uid: i64) -> (Value, string, string, bool) {
	username := ""
	if strings.has_prefix(req.path, "/u/") do username = theme_url_decode(strings.trim_right(req.path[len("/u/"):], "/"))
	user, ok := find_user_by_username(username)
	if !ok do return {}, "", "", false
	root := theme_base_root(uid)
	stories := list_published_by_author(user.id)
	cards := make([]Value, len(stories))
	for s, i in stories do cards[i] = theme_card_values(s)
	obj_put(&root, "profile", v_obj(
		Pair{"found", v_bool(true)},
		Pair{"display_name", v_str(user.display_name)},
		Pair{"username", v_str(user.username)},
		Pair{"handle_text", v_str(fmt.tprintf("@%s", user.username))},
		Pair{"bio", v_str(user.bio)},
		Pair{"avatar", v_str(user.avatar)},
		Pair{"has_avatar", v_bool(len(user.avatar) > 0)},
		Pair{"initial", v_str(initial_of(user.display_name))},
		Pair{"joined", v_str(format_date(user.created_at))},
		Pair{"joined_text", v_str(fmt.tprintf("Joined %s", format_date(user.created_at)))},
		Pair{"stories", v_list(cards)},
		Pair{"empty", v_bool(len(cards) == 0)},
		Pair{"not_found_msg", v_str(fmt.tprintf("There is no Muninn profile for %s.", username))},
	))
	head_title := fmt.tprintf("%s — %s", user.display_name, site_name())
	desc := len(user.bio) > 0 ? user.bio : fmt.tprintf("Stories by %s on %s.", user.display_name, site_name())
	theme_attach_header(&root, "profile", "", head_title, desc, fmt.tprintf("/u/%s", user.username))
	return root, head_title, desc, true
}

theme_tag_root :: proc(req: ^server.Request, uid: i64) -> (Value, string, string, bool) {
	slug := ""
	if strings.has_prefix(req.path, "/tag/") do slug = theme_url_decode(strings.trim_right(req.path[len("/tag/"):], "/"))
	tag, ok := tag_by_slug(slug)
	if !ok do return {}, "", "", false
	sort := strings.to_lower(strings.trim_space(theme_query_param(req.query, "sort")), context.allocator)
	if sort != "popular" do sort = ""
	page := int(parse_i64_or_zero(theme_query_param(req.query, "page")))
	if page < 1 do page = 1
	stories, total, cur_page := feed_query(page, PAGE_SIZE, tag.slug, "", "", sort)
	cards := make([]Value, len(stories))
	for s, i in stories do cards[i] = theme_card_values(s)
	pages := (total + PAGE_SIZE - 1) / PAGE_SIZE
	if pages < 1 do pages = 1
	desc := strings.trim_space(tag.description)
	if len(desc) == 0 do desc = fmt.tprintf("Stories tagged #%s on %s.", tag.name, site_name())
	root := theme_base_root(uid)
	obj_put(&root, "tag", v_obj(
		Pair{"found", v_bool(true)},
		Pair{"name", v_str(tag.name)},
		Pair{"slug", v_str(tag.slug)},
		Pair{"description", v_str(desc)},
		Pair{"count", v_int(i64(total))},
		Pair{"count_text", v_str(fmt.tprintf("%d published %s", total, total == 1 ? "story" : "stories"))},
		Pair{"stories", v_list(cards)},
		Pair{"empty", v_bool(total == 0)},
		Pair{"sort", v_str(sort)},
		Pair{"latest_href", v_str(tag_href(tag.slug, 1, ""))},
		Pair{"popular_href", v_str(tag_href(tag.slug, 1, "popular"))},
		Pair{"latest_class", v_str(sort == "" ? "tag-sort-link is-active" : "tag-sort-link")},
		Pair{"popular_class", v_str(sort == "popular" ? "tag-sort-link is-active" : "tag-sort-link")},
		Pair{"has_prev", v_bool(cur_page > 1)},
		Pair{"has_next", v_bool(cur_page < pages)},
		Pair{"prev_href", v_str(tag_href(tag.slug, cur_page - 1, sort))},
		Pair{"next_href", v_str(tag_href(tag.slug, cur_page + 1, sort))},
		Pair{"page_label", v_str(fmt.tprintf("Page %d of %d", cur_page, pages))},
	))
	head_title := fmt.tprintf("#%s — %s", tag.name, site_name())
	theme_attach_header(&root, "tag", "", head_title, desc, fmt.tprintf("/tag/%s", tag.slug))
	return root, head_title, desc, true
}

// Collect fragment names (layout, page and recursive includes) for scoped styles.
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
	paths := [?]string{"/admin-stories.js", "/analytics-ui.js", "/analytics.js", "/andvari.js", "/bootstrap.js", "/editor.js", "/icons.svg", "/interactions.js", "/media.js", "/presence-list.js", "/presence.js", "/setup.js", "/theme.js"}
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

theme_tooltip_content_class :: proc(bottom: bool) -> string {
	base := "andvari-tooltip-content pointer-events-none absolute left-1/2 -translate-x-1/2 bottom-full mb-1.5 z-80 whitespace-nowrap rounded-md bg-primary text-primary-foreground px-2 py-1 text-[12px] leading-[1.2] font-medium opacity-0 invisible transition-opacity duration-100 group-hover:opacity-100 group-hover:visible group-focus-within:opacity-100 group-focus-within:visible"
	if bottom do return strings.concatenate([]string{base, " is-bottom bottom-auto top-full mt-1.5 mb-0"}, context.allocator)
	return base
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
	strings.write_string(&hb, `"><button class="nav-command-trigger" type="button" data-dialog-open="search-dialog" aria-label="Search stories"><svg class="icon icon-sm" aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="11" cy="11" r="8"></circle><path d="m21 21-4.3-4.3"></path></svg><span class="nav-command-label">Search</span><kbd class="nav-command-kbd">⌘K</kbd></button><span class="`)
	strings.write_string(&hb, theme_tooltip_content_class(true))
	strings.write_string(&hb, `" role="tooltip">Search stories (⌘K)</span></span></div><nav class="nav">`)
	strings.write_string(&hb, `<a class="nav-link`)
	strings.write_string(&hb, home_active)
	strings.write_string(&hb, `" href="/" data-ui-id="nav.home">Home</a>`)
	if logged_in {
		strings.write_string(&hb, `<a class="nav-link" href="/workspace/write" data-ui-id="nav.write">Write</a><a class="nav-link" href="/workspace" data-ui-id="nav.workspace">Workspace</a><a class="nav-link" href="/workspace/notifications" data-ui-id="nav.notifications">`)
		strings.write_string(&hb, html_escape_text(inbox_label))
		strings.write_string(&hb, `</a><a class="nav-link" href="/workspace/bookmarks" data-ui-id="nav.bookmarks">Saved</a>`)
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
		strings.write_string(&hb, `#settings"></use></svg><span>Settings</span></a><form method="POST" action="/api/logout" class="inline-form m-0" data-huginn-native="1"><button class="nav-btn w-full rounded-md px-2 py-1.5 text-left text-sm" type="submit">Sign out</button></form></div></details>`)
	} else {
		strings.write_string(&hb, `<a class="nav-link" href="/login" data-ui-id="nav.signin">Sign in</a>`)
		if can_register {
			strings.write_string(&hb, `<a class="`)
			strings.write_string(&hb, signup_class)
			strings.write_string(&hb, `" href="/register">`)
			strings.write_string(&hb, html_escape_text(signup_label))
			strings.write_string(&hb, `</a>`)
		}
	}
	strings.write_string(&hb, `</nav><button class="icon-btn theme-toggle" type="button" data-theme-toggle="1" aria-label="Toggle colour theme" title="Toggle colour theme"><svg class="icon-sun" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="square"><circle cx="12" cy="12" r="4"></circle><path d="M12 1.5v3M12 19.5v3M1.5 12h3M19.5 12h3M4.6 4.6l2.1 2.1M17.3 17.3l2.1 2.1M19.4 4.6l-2.1 2.1M6.7 17.3l-2.1 2.1"></path></svg><svg class="icon-moon" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="square"><path d="M20 15.2A8.5 8.5 0 0 1 8.8 4 8.5 8.5 0 1 0 20 15.2Z"></path></svg></button><span class="`)
	strings.write_string(&hb, andvari.tooltip_class("mobile-nav-tooltip"))
	strings.write_string(&hb, `"><button class="mobile-nav-trigger" type="button" data-dialog-open="mobile-nav" aria-label="Open navigation"><svg class="icon" aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 6h16M4 12h16M4 18h16"></path></svg></button><span class="`)
	strings.write_string(&hb, theme_tooltip_content_class(true))
	strings.write_string(&hb, `" role="tooltip">Menu</span></span></div></header>`)
	slots["header"] = strings.to_string(hb)

	// Search dialog
	sb := strings.builder_make()
	strings.write_string(&sb, `<dialog id="search-dialog" class="m-auto w-[min(460px,92vw)] max-w-none border-0 bg-transparent p-0 [color:inherit]" data-andvari-dialog="1"><div class="`)
	strings.write_string(&sb, andvari.dialog_panel_class(""))
	strings.write_string(&sb, `"><div class="andvari-dialog-head flex flex-col gap-1.5 text-left pr-6"><h2 class="andvari-dialog-title m-0 text-lg font-semibold leading-none tracking-tight">Search stories</h2></div><button class="andvari-dialog-close absolute right-4 top-4 inline-flex h-6 w-6 items-center justify-center rounded-sm border-0 bg-transparent text-inherit cursor-pointer text-[20px] leading-none opacity-70 transition-opacity hover:opacity-100" type="button" data-dialog-close="1" aria-label="Close search"><svg class="icon icon-sm" aria-hidden="true" focusable="false"><use href="`)
	strings.write_string(&sb, icons)
	strings.write_string(&sb, `#x"></use></svg></button><div class="andvari-dialog-body mt-3 text-muted-foreground text-sm leading-[1.55]"><form class="site-search-dialog-form" method="GET" action="/" data-ui-id="search.submit"><label class="sr-only" for="site-search-q">Search stories</label><div class="site-search-dialog-row"><input id="site-search-q" name="q" type="search" placeholder="Search stories, topics…" autocomplete="off" data-site-search-input="1" /><button type="submit">Search</button></div></form><p class="site-search-dialog-hint">Press Enter to search the archive · Esc to close</p></div><div class="andvari-dialog-footer mt-6 flex flex-col-reverse gap-2 sm:flex-row sm:justify-end"></div></div></dialog>`)
	slots["search-dialog"] = strings.to_string(sb)

	// Mobile navigation sheet
	mb := strings.builder_make()
	strings.write_string(&mb, `<dialog id="mobile-nav" class="andvari-sheet m-0 ml-auto h-screen max-h-screen max-w-none w-[min(420px,100vw)] border-0 bg-transparent p-0 [color:inherit]" data-andvari-dialog="1" data-andvari-sheet="1"><div class="`)
	strings.write_string(&mb, andvari.sheet_panel_class(""))
	strings.write_string(&mb, `"><div class="flex items-center justify-between gap-4"><h2 class="text-lg font-semibold leading-none tracking-tight">Menu</h2><button class="andvari-sheet-close inline-flex h-6 w-6 items-center justify-center rounded-sm border-0 bg-transparent text-inherit cursor-pointer text-[20px] leading-none opacity-70 transition-opacity hover:opacity-100" type="button" data-dialog-close="1" aria-label="Close navigation"><svg class="icon icon-sm" aria-hidden="true" focusable="false"><use href="`)
	strings.write_string(&mb, icons)
	strings.write_string(&mb, `#x"></use></svg></button></div><div class="text-sm text-muted-foreground"><nav class="mobile-nav-list" aria-label="Mobile navigation">`)
	if logged_in {
		strings.write_string(&mb, `<a class="mobile-nav-link" href="/workspace/write" data-ui-id="nav.write">Write</a><a class="mobile-nav-link" href="/workspace" data-ui-id="nav.workspace">Workspace</a><a class="mobile-nav-link" href="/workspace/notifications" data-ui-id="nav.notifications">`)
		strings.write_string(&mb, html_escape_text(inbox_label))
		strings.write_string(&mb, `</a><a class="mobile-nav-link" href="/workspace/bookmarks" data-ui-id="nav.bookmarks">Saved</a><a class="mobile-nav-link" href="/workspace/account" data-ui-id="nav.account">Account settings</a><form method="POST" action="/api/logout" class="mobile-nav-form" data-huginn-native="1"><button class="nav-btn mobile-nav-signout" type="submit">Sign out</button></form>`)
	} else {
		strings.write_string(&mb, `<a class="mobile-nav-link" href="/login" data-ui-id="nav.signin">Sign in</a>`)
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
	strings.write_string(&fb, `</div><div class="footer-links"><a class="link-btn" href="#top">回到顶部 ↑</a><span class="footer-dot" aria-hidden="true">●</span><a class="nav-link" href="/feed.xml">RSS</a></div></footer>`)
	slots["footer"] = strings.to_string(fb)

	slots["toast"] = `<div class="fixed bottom-4 right-4 z-50 flex flex-col items-end gap-2 pointer-events-none" data-andvari-toast-region="1" aria-live="polite"></div>`

	// Scripts (built-in template runtime)
	scripts := strings.builder_make()
	strings.write_string(&scripts, `<script src="`)
	strings.write_string(&scripts, value_to_string(obj_field(assets, "andvari")))
	strings.write_string(&scripts, `"></script><script src="`)
	strings.write_string(&scripts, value_to_string(obj_field(assets, "bootstrap")))
	strings.write_string(&scripts, `"></script><script src="`)
	strings.write_string(&scripts, value_to_string(obj_field(assets, "huginn")))
	strings.write_string(&scripts, `"></script><script>Huginn.load("`)
	strings.write_string(&scripts, value_to_string(obj_field(assets, "wasm")))
	strings.write_string(&scripts, `",{interactive:[]});</script>`)
	analytics_src := value_to_string(obj_field(assets, "analytics"))
	if len(analytics_src) > 0 {
		strings.write_string(&scripts, `<script src="`)
		strings.write_string(&scripts, analytics_src)
		strings.write_string(&scripts, `" defer></script>`)
	}
	slots["scripts"] = strings.to_string(scripts)
	return slots
}

theme_render_html :: proc(req: ^server.Request, res: ^server.Response, slug, page_frag: string, root: Value, title, desc, canonical: string, extra_slots: map[string]string, extra_fragments: string) -> bool {
	span := telemetry.begin_child_named("theme.render")
	defer telemetry.span_end(span)
	cache := theme_runtime_get(slug)
	if len(cache.err) > 0 || !cache.template.ok do return false
	tpl := cache.template
	if !(page_frag in tpl.fragments) do return false
	root_val := root
	theme_prepare_root(&root_val, slug)
	rc := Render_Context{root = root_val, fragments = tpl.fragments}
	page_out := strings.builder_make()
	if !tmpl_render_fragment(page_frag, &rc, nil, &page_out, nil) do return false
	// Route island with empty props; interactive list is empty so it stays static.
	route_island := strings.builder_make()
	server.render_route_island(&route_island, "ThemeRoute", nil, strings.to_string(page_out))
	// Slots for the layout template.
	layout_slots := theme_shell_slots(root_val)
	layout_slots["content"] = strings.to_string(route_island)
	for k, v in extra_slots do layout_slots[k] = v
	layout_out := strings.builder_make()
	if !tmpl_render_fragment("layout", &rc, layout_slots, &layout_out, nil) do return false
	layout_island := strings.builder_make()
	server.render_layout_island(&layout_island, "ThemeLayout", nil, strings.to_string(layout_out))
	if len(rc.errors) > 0 do return false
	// Fragment set for scoped styles.
	seen := make(map[string]bool)
	used := make([dynamic]string)
	theme_collect_fragments(&rc, "layout", &seen, &used)
	theme_collect_fragments(&rc, page_frag, &seen, &used)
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
	theme_css_asset := fmt.aprintf("/themes/%s/%s/theme.css", slug, cache.hash)
	if builtin {
		pkg_path := fmt.aprintf("/theme-packages/%s.css", slug)
		if _, registered := server.asset_version(pkg_path); registered {
			theme_css_asset = asset_url(pkg_path)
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
		strings.write_string(&b, "<meta name=\"huginn-fragment-layouts\" content=\"ThemeLayout\" />")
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
	strings.write_string(&b, "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\" /><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\" /><title>")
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
	strings.write_string(&b, theme_asset_map_js())
	strings.write_string(&b, "</head>")
	if builtin {
		strings.write_string(&b, "<body>")
		strings.write_string(&b, strings.to_string(layout_island))
		strings.write_string(&b, "</body></html>")
	} else {
		strings.write_string(&b, "<body class=\"site theme-")
		strings.write_string(&b, slug)
		strings.write_string(&b, "\" data-theme-fragments=\"")
		strings.write_string(&b, html_escape_text(fragments_attr))
		strings.write_string(&b, "\">")
		strings.write_string(&b, strings.to_string(layout_island))
		strings.write_string(&b, "<script src=\"")
		strings.write_string(&b, asset_url("/huginn.js"))
		strings.write_string(&b, "\"></script><script>Huginn.load(\"")
		strings.write_string(&b, asset_url("/app.wasm"))
		strings.write_string(&b, "\",{interactive:[]});</script>")
		strings.write_string(&b, "<script src=\"")
		strings.write_string(&b, asset_url("/bootstrap.js"))
		strings.write_string(&b, "\"></script>")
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
// (DB-installed, non-built-in) themes for home, story, profile and tag routes.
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
	if strings.has_prefix(path, "/workspace") || strings.has_prefix(path, "/setup") || strings.has_prefix(path, "/api/") || strings.has_prefix(path, "/fragments/") || strings.has_prefix(path, "/uploads/") || strings.equal_fold(path, "/healthz") || strings.equal_fold(path, "/feed.xml") || strings.equal_fold(path, "/sitemap.xml") || strings.equal_fold(path, "/runes.css") || strings.equal_fold(path, "/huginn.js") || strings.equal_fold(path, "/app.wasm") || strings.equal_fold(path, "/icons.svg") || strings.equal_fold(path, "/andvari.js") || strings.equal_fold(path, "/bootstrap.js") || strings.equal_fold(path, "/interactions.js") || strings.equal_fold(path, "/theme.js") || strings.equal_fold(path, "/analytics.js") || strings.equal_fold(path, "/analytics-ui.js") {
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
		return theme_render_html(req, res, theme_slug, "story", root, title, desc, canonical, slots, extra)
	}
	if strings.has_prefix(path, "/u/") && strings.count(path, "/") == 2 {
		root, title, desc, ok := theme_profile_root(req, uid)
		if !ok do return false
		page := get_value_path(root, "page")
		canonical := value_to_string(obj_field(page, "canonical"))
		return theme_render_html(req, res, theme_slug, "profile", root, title, desc, canonical, nil, "")
	}
	if strings.has_prefix(path, "/tag/") && strings.count(path, "/") == 2 {
		root, title, desc, ok := theme_tag_root(req, uid)
		if !ok do return false
		page := get_value_path(root, "page")
		canonical := value_to_string(obj_field(page, "canonical"))
		return theme_render_html(req, res, theme_slug, "tag", root, title, desc, canonical, nil, "")
	}
	if strings.has_prefix(path, "/p/") && strings.count(path, "/") == 2 {
		slug := theme_url_decode(path[3:])
		doc, ok := get_page_by_slug(slug, true)
		if !ok do return false
		root := theme_page_root(uid, doc)
		title_text := len(doc.title) > 0 ? doc.title : "Page"
		desc := strings.trim_space(doc.excerpt)
		if len(desc) == 0 do desc = excerpt(doc.body, 170)
		title := fmt.tprintf("%s — %s", title_text, site_name())
		canonical := page_public_href(doc.slug)
		return theme_render_html(req, res, theme_slug, "page", root, title, desc, canonical, nil, "")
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
