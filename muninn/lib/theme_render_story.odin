#+build !js
package app

import "core:fmt"
import "core:strings"
import andvari "andvari:andvari"
import server "huginn:server"

theme_page_root :: proc(uid: i64, p: Page) -> Value {
	root := theme_base_root(uid)
	title := len(p.title) > 0 ? p.title : theme_tr("Page")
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
		strings.write_string(&b, `" type="button" data-clap-button="1" data-story-id="`)
		strings.write_string(&b, fmt.tprintf("%d", st.id))
		strings.write_string(&b, `" data-clap-count="`)
		strings.write_string(&b, fmt.tprintf("%d", clap_total))
		strings.write_string(&b, `" data-clap-mine="`)
		strings.write_string(&b, fmt.tprintf("%d", mine_count))
		strings.write_string(&b, `" aria-label="`)
		strings.write_string(&b, html_escape_text(theme_tr("Clap for this story")))
		strings.write_string(&b, `" aria-pressed="`)
		strings.write_string(&b, mine_count > 0 ? "true" : "false")
		strings.write_string(&b, `"><svg class="icon" aria-hidden="true"><use href="`)
		strings.write_string(&b, asset_url("/icons.svg"))
		strings.write_string(&b, `#clap"></use></svg><span class="clap-label">`)
		strings.write_string(&b, html_escape_text(theme_tr("Clap")))
		strings.write_string(&b, `</span></button>`)
		strings.write_string(&b, `<span class="clap-count" data-clap-total="1">`)
		strings.write_string(&b, fmt.tprintf("%d", clap_total))
		strings.write_string(&b, `</span><span class="clap-hint">`)
		strings.write_string(&b, html_escape_text(theme_tr("One clap per reader")))
		strings.write_string(&b, `</span></div>`)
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
		strings.write_string(&b, html_escape_text(theme_tr(bookmarked ? "Saved" : "Bookmark")))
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
			strings.write_string(out, `" /><input type="hidden" name="intent" value="hide" /><button class="comment-hide" type="submit">`)
			strings.write_string(out, html_escape_text(theme_tr("Hide")))
			strings.write_string(out, `</button></form>`)
		}
		strings.write_string(out, `</div><p class="comment-body">`)
		strings.write_string(out, html_escape_text(c.body))
		strings.write_string(out, `</p>`)
		if uid > 0 && uid != c.author_id {
			strings.write_string(out, `<details class="comment-report"><summary class="comment-report-toggle">`)
			strings.write_string(out, html_escape_text(theme_tr("Report")))
			strings.write_string(out, `</summary><form class="comment-report-form" method="POST" action="/story/`)
			strings.write_string(out, fmt.tprintf("%d", story_id))
			strings.write_string(out, `"><input type="hidden" name="story_id" value="`)
			strings.write_string(out, fmt.tprintf("%d", story_id))
			strings.write_string(out, `" /><input type="hidden" name="comment_id" value="`)
			strings.write_string(out, fmt.tprintf("%d", c.id))
			strings.write_string(out, `" /><input type="hidden" name="intent" value="report" /><div class="comment-report-field"><div class="andvari-input-group flex items-center gap-1.5 w-full h-9 p-[3px] pl-2.5 border border-input rounded-md bg-background"><input class="andvari-input-group-field comment-report-reason" name="reason" maxlength="500" placeholder="`)
			strings.write_string(out, html_escape_text(theme_tr("What's wrong with this response?")))
			strings.write_string(out, `" aria-label="`)
			strings.write_string(out, html_escape_text(theme_tr("Report reason")))
			strings.write_string(out, `" /><button class="andvari-input-group-button comment-report-submit" type="submit">`)
			strings.write_string(out, html_escape_text(theme_tr("Submit report")))
			strings.write_string(out, `</button></div></div></form></details>`)
		}
		if can_comment {
			strings.write_string(out, `<details class="comment-reply"><summary class="comment-reply-toggle">`)
			strings.write_string(out, html_escape_text(theme_tr("Reply")))
			strings.write_string(out, `</summary><form class="comment-form is-reply" method="POST" data-ui-id="comment.reply" action="/story/`)
			strings.write_string(out, fmt.tprintf("%d", story_id))
			strings.write_string(out, `"><input type="hidden" name="story_id" value="`)
			strings.write_string(out, fmt.tprintf("%d", story_id))
			strings.write_string(out, `" /><input type="hidden" name="parent_id" value="`)
			strings.write_string(out, fmt.tprintf("%d", c.id))
			strings.write_string(out, `" /><textarea class="comment-input" name="body" rows="2" placeholder="`)
			strings.write_string(out, html_escape_text(theme_tr("Write a reply…")))
			strings.write_string(out, `" required="required"></textarea><div class="comment-actions"><button class="comment-submit" type="submit">`)
			strings.write_string(out, html_escape_text(theme_tr("Reply")))
			strings.write_string(out, `</button></div></form></details>`)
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
	if len(title) == 0 do title = theme_tr("Untitled")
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
		strings.write_string(&cb, theme_tr("with"))
		strings.write_byte(&cb, ' ')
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
	draft_banner := theme_tr("Draft preview — only you can see this.")
	if draft && !is_author do draft_banner = theme_tr("Shared draft preview — not published yet.")
	can_comment := uid > 0 && !draft
	can_clap := uid > 0 && !draft && claps_enabled()
	can_bookmark := uid > 0 && !draft
	comments_enabled := comments_enabled()
	// Build comments slot markup.
	cb := strings.builder_make()
	if comments_enabled {
		strings.write_string(&cb, `<section class="comments" id="comments">`)
		strings.write_string(&cb, `<h2 class="comments-heading">`)
		strings.write_string(&cb, html_escape_text(fmt.tprintf(theme_tr("Responses (%d)"), len(comments_raw))))
		strings.write_string(&cb, `</h2>`)
		if can_comment {
			strings.write_string(&cb, `<form class="comment-form" method="POST" data-ui-id="comment.create" action="/story/`)
			strings.write_string(&cb, fmt.tprintf("%d", id))
			strings.write_string(&cb, `"><input type="hidden" name="story_id" value="`)
			strings.write_string(&cb, fmt.tprintf("%d", id))
			strings.write_string(&cb, `" /><input type="hidden" name="parent_id" value="0" /><textarea class="comment-input" name="body" rows="3" placeholder="`)
			strings.write_string(&cb, html_escape_text(theme_tr("Write a response…")))
			strings.write_string(&cb, `" required="required"></textarea><div class="comment-actions"><button class="comment-submit" type="submit">`)
			strings.write_string(&cb, html_escape_text(theme_tr("Respond")))
			strings.write_string(&cb, `</button></div></form>`)
		} else if draft {
			strings.write_string(&cb, `<p class="comment-signin">`)
			strings.write_string(&cb, html_escape_text(theme_tr("Publish this story to enable responses.")))
			strings.write_string(&cb, `</p>`)
		} else {
			strings.write_string(&cb, `<p class="comment-signin"><a href="/login">`)
			strings.write_string(&cb, html_escape_text(theme_tr("Sign in")))
			strings.write_string(&cb, `</a> `)
			strings.write_string(&cb, html_escape_text(theme_tr("to respond.")))
			strings.write_string(&cb, `</p>`)
		}
		if len(comments_raw) == 0 {
			strings.write_string(&cb, `<p class="comment-empty">`)
			strings.write_string(&cb, html_escape_text(theme_tr("No responses yet. Start the conversation.")))
			strings.write_string(&cb, `</p>`)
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
		Pair{"read_time", v_str(fmt.tprintf(theme_tr("%d min read"), reading_time(st.body)))},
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
		Pair{"bookmark_label", v_str(theme_tr(bookmarked ? "Saved" : "Bookmark"))},
		Pair{"clap_total", v_int(i64(total_claps))},
		Pair{"clap_total_text", v_str(fmt.tprintf("%d", total_claps))},
		Pair{"clap_mine", v_int(i64(mine_count))},
		Pair{"clap_mine_text", v_str(fmt.tprintf("%d", mine_count))},
		Pair{"comments_enabled", v_bool(comments_enabled)},
		Pair{"can_comment_visible", v_bool(can_comment)},
		Pair{"comments", v_list(comment_vals)},
		Pair{"comments_empty", v_bool(len(comment_vals) == 0)},
		Pair{"comments_heading", v_str(fmt.tprintf(theme_tr("Responses (%d)"), len(comment_vals)))},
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
	if len(desc) == 0 do desc = fmt.tprintf(theme_tr("Stories tagged #%s on %s."), tag.name, site_name())
	root := theme_base_root(uid)
	obj_put(&root, "tag", v_obj(
		Pair{"found", v_bool(true)},
		Pair{"name", v_str(tag.name)},
		Pair{"slug", v_str(tag.slug)},
		Pair{"description", v_str(desc)},
		Pair{"count", v_int(i64(total))},
		Pair{"count_text", v_str(fmt.tprintf(theme_tr(total == 1 ? "%d published story" : "%d published stories"), total))},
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
		Pair{"page_label", v_str(fmt.tprintf(theme_tr("Page %d of %d"), cur_page, pages))},
	))
	head_title := fmt.tprintf("#%s — %s", tag.name, site_name())
	theme_attach_header(&root, "tag", "", head_title, desc, fmt.tprintf("/tag/%s", tag.slug))
	return root, head_title, desc, true
}

// Collect fragment names (layout, page and recursive includes) for scoped styles.
