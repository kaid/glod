#+build !js
package app

import "core:fmt"
import "core:strings"
import andvari "andvari:andvari"
import "core:time"

PAGE_SIZE :: 8

theme_tr :: proc(key: string) -> string {
	return tr(site_locale(), key)
}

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
	if len(title) == 0 do title = theme_tr("Untitled")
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
	read_time := fmt.tprintf(theme_tr("%d min read"), reading_time(s.body))
	meta := fmt.tprintf("%s · %s", format_date(s.published_at), read_time)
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
		Pair{"read_time", v_str(read_time)},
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
	if len(title) == 0 do title = theme_tr("Untitled")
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
	append(&nav, v_obj(Pair{"label", v_str(theme_tr("Home"))}, Pair{"href", v_str("/")}, Pair{"key", v_str("home")}))
	if logged {
		append(&nav, v_obj(Pair{"label", v_str(theme_tr("Write"))}, Pair{"href", v_str("/write")}, Pair{"key", v_str("write")}))
		append(&nav, v_obj(Pair{"label", v_str(theme_tr("Library"))}, Pair{"href", v_str("/workspace/stories")}, Pair{"key", v_str("library")}))
		append(&nav, v_obj(Pair{"label", v_str(theme_tr("Workspace"))}, Pair{"href", v_str("/workspace")}, Pair{"key", v_str("workspace")}))
		if is_admin_role(role) {
			append(&nav, v_obj(Pair{"label", v_str(theme_tr("Settings"))}, Pair{"href", v_str("/workspace/settings")}, Pair{"key", v_str("settings")}))
		}
	} else {
		append(&nav, v_obj(Pair{"label", v_str(theme_tr("Sign in"))}, Pair{"href", v_str("/login")}, Pair{"key", v_str("login")}))
		if registration_mode() != "closed" {
			label := theme_tr(registration_mode() == "invite" ? "Join with invite" : "Get started")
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
		Pair{"inbox_label", v_str(unread > 0 ? fmt.tprintf(theme_tr("Inbox (%d)"), unread) : theme_tr("Inbox"))},
		Pair{"can_register", v_bool(registration_mode() != "closed")},
		Pair{"signup_label", v_str(theme_tr(registration_mode() == "invite" ? "Join with invite" : "Get started"))},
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
	m_title := len(mp.title) > 0 ? mp.title : theme_tr("Manifesto")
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
	return fmt.tprintf(theme_tr("%02d stories · %02d tags"), total, len(tags))
}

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
