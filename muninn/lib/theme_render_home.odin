#+build !js
package app

import "core:fmt"
import "core:strings"
import server "huginn:server"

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
	stats_text := fmt.tprintf(theme_tr("%02d stories · %02d tags"), total, len(tag_vals))
	pages := (total + PAGE_SIZE - 1) / PAGE_SIZE
	if pages < 1 do pages = 1
	heading := theme_tr("Latest stories")
	if len(q) > 0 {
		heading = fmt.tprintf(theme_tr("Search results for “%s”"), q)
	} else if selected_count > 0 {
		heading = fmt.tprintf("#%s", tag_heading)
	} else if len(author) > 0 {
		heading = fmt.tprintf(theme_tr("Stories by @%s"), author)
	} else if sort == "popular" {
		heading = theme_tr("Popular stories")
	}
	desc := strings.trim_space(site_description())
	if len(desc) == 0 do desc = theme_tr("A quiet place for thoughtful stories, written by people like you.")
	head_title := site_name()
	if len(q) > 0 {
		head_title = fmt.tprintf(theme_tr("Search: %s — %s"), q, site_name())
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
		Pair{"tag_mode_title", v_str(theme_tr(tag_mode == "and" ? "Match all tags (AND)" : "Match any tags (OR)"))},
		Pair{"show_tag_mode_toggle", v_bool(selected_count >= 2)},
		Pair{"tag_mode_or_pressed", v_str(tag_mode == "or" ? "true" : "false")},
		Pair{"tag_mode_and_pressed", v_str(tag_mode == "and" ? "true" : "false")},
		Pair{"tag_mode_toggle_href", v_str(mode_toggle_href)},
		Pair{"tag_mode_or_href", v_str(mode_or_href)},
		Pair{"tag_mode_and_href", v_str(mode_and_href)},
		Pair{"tag_all_href", v_str(tag_all_href)},
		Pair{"tag_all_class", v_str(selected_count == 0 ? "tag-btn tag-all is-active" : "tag-btn tag-all")},
		Pair{"tag_all_pressed", v_str(selected_count == 0 ? "true" : "false")},
		Pair{"tag_selected_text", v_str(selected_count > 0 ? fmt.tprintf(theme_tr("%d selected"), selected_count) : theme_tr("No tags selected"))},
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
		Pair{"author_label", v_str(len(author) > 0 ? fmt.tprintf(theme_tr("Filtered to @%s"), author) : "")},
		Pair{"empty_title", v_str(theme_tr(has_filter ? "No matching stories." : "Nothing published yet."))},
		Pair{"empty_text", v_str(theme_tr(has_filter ? "Try a different search or topic." : "Be the first to put something thoughtful into the world."))},
		Pair{"has_prev", v_bool(cur_page > 1)},
		Pair{"has_next", v_bool(cur_page < pages)},
		Pair{"prev_href", v_str(prev_href)},
		Pair{"next_href", v_str(next_href)},
		Pair{"page_label", v_str(fmt.tprintf(theme_tr("Page %d of %d"), cur_page, pages))},
	))
	theme_attach_header(&root, "home", q, head_title, desc, "/")
	return root
}
