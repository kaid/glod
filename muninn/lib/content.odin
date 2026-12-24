// Structured story content model.
//
// A story stores canonical blocks in `stories.content_json` alongside the
// rendered/sanitized HTML in `stories.body` (kept for editor compatibility,
// excerpts and FTS). The document is a small JSON tree:
//
//   {"version":1,"blocks":[
//     {"id":"b...","type":"paragraph","html":"..."},
//     {"id":"b...","type":"heading","level":2,"html":"..."},
//     {"id":"b...","type":"list","ordered":false,"items":["..."],"html":"..."},
//     {"id":"b...","type":"image","src":"/uploads/x.png","alt":"","caption":""},
//     {"id":"b...","type":"module","module_id":"...","module_type":"acme.radar_review"}
//   ]}
//
// Extension blocks live in `story_modules` (host = content) and are referenced
// by id; their data/renderer always comes from the extension registry. Inline
// rich HTML inside a block stays sanitized HTML for now, while the block list
// itself is structured and extensible.
#+build !js
package app

import "core:fmt"
import "core:strings"
import "core:encoding/json"
import ext "../ext"

CONTENT_VERSION :: 1
CONTENT_BLOCK_HTML_MAX :: 256 * 1024

Content_Block :: struct {
	id:          string,
	type:        string,
	html:        string,
	src:         string,
	alt:         string,
	caption:     string,
	module_id:   string,
	module_type: string,
	level:       int,
	ordered:     bool,
	items:       []string,
}

@(private = "file")
content_fnv :: proc(h: u64, data: string) -> u64 {
	x := h
	for i in 0..<len(data) {
		x ~= u64(data[i])
		x *= 1099511628211
	}
	return x
}

@(private = "file")
content_block_id :: proc(index: int, typ, body: string) -> string {
	h := u64(1469598103934665603)
	h = content_fnv(h, typ)
	h = content_fnv(h, body)
	h = content_fnv(h, fmt.tprintf(":%d", index))
	return fmt.tprintf("b%04x%012x", index + 1, h & 0xffffffffffff)
}

@(private = "file")
content_find_tag_end :: proc(html: string, start: int) -> int {
	i := start + 1
	quote: u8 = 0
	for i < len(html) {
		ch := html[i]
		if quote != 0 {
			if ch == quote do quote = 0
		} else if ch == '"' || ch == '\'' {
			quote = ch
		} else if ch == '>' {
			return i
		}
		i += 1
	}
	return -1
}

@(private = "file")
content_is_block_tag :: proc(name: string) -> bool {
	switch name {
	case "p", "h2", "h3", "blockquote", "pre", "ul", "ol", "figure":
		return true
	}
	return false
}

@(private = "file")
content_find_block_end :: proc(html: string, inner_start: int, tag: string) -> (inner_end, after: int, ok: bool) {
	i := inner_start
	for i < len(html) {
		lt := strings.index_byte(html[i:], '<')
		if lt < 0 do return 0, 0, false
		start := i + lt
		end := content_find_tag_end(html, start)
		if end < 0 do return 0, 0, false
		raw := html[start + 1:end]
		name, closing := html_tag_name(raw)
		// html_tag_name lowercases and maps div/b/i; only compare exact tag names.
		raw_trim := strings.trim_space(raw)
		exact := raw_trim
		if strings.has_prefix(exact, "/") do exact = strings.trim_space(exact[1:])
		semi := strings.index_any(exact, " \t\r\n/")
		if semi >= 0 do exact = exact[:semi]
		exact = strings.to_lower(exact, context.temp_allocator)
		_ = name
		_ = closing
		if exact == tag {
			is_close := len(raw_trim) > 0 && raw_trim[0] == '/'
			if is_close {
				return start, end + 1, true
			}
			// Nested same-tag block: skip to its matching close by recursion.
			_, nested_after, nested_ok := content_find_block_end(html, end + 1, tag)
			if !nested_ok do return 0, 0, false
			i = nested_after
			continue
		}
		i = end + 1
	}
	return 0, 0, false
}

@(private = "file")
content_parse_items :: proc(inner: string) -> []string {
	items := make([dynamic]string)
	i := 0
	for i < len(inner) {
		lt := strings.index(inner[i:], "<li")
		if lt < 0 do break
		start := i + lt
		end := content_find_tag_end(inner, start)
		if end < 0 do break
		raw := inner[start + 1:end]
		name, _ := html_tag_name(raw)
		if name != "li" {
			i = end + 1
			continue
		}
		inner_start := end + 1
		close_start, after, ok := content_find_block_end(inner, inner_start, "li")
		if !ok do break
		items_text := strings.trim_space(inner[inner_start:close_start])
		append(&items, sanitize_html(items_text))
		i = after
	}
	return items[:]
}

@(private = "file")
content_parse_image_figure :: proc(inner: string) -> (src, alt, caption: string, ok: bool) {
	img_pos := strings.index(inner, "<img")
	if img_pos < 0 do return "", "", "", false
	end := content_find_tag_end(inner, img_pos)
	if end < 0 do return "", "", "", false
	raw := inner[img_pos + 1:end]
	if v, vok := html_find_attr(raw, "src"); vok do src = strings.trim_space(v)
	if v, vok := html_find_attr(raw, "alt"); vok do alt = v
	if len(src) == 0 || !html_safe_image_url(src) do return "", "", "", false
	cap_pos := strings.index(inner, "<figcaption")
	if cap_pos >= 0 {
		cap_end := content_find_tag_end(inner, cap_pos)
		if cap_end >= 0 {
			close_start, _, cok := content_find_block_end(inner, cap_end + 1, "figcaption")
			if cok do caption = strings.trim_space(inner[cap_end + 1:close_start])
		}
	}
	return src, alt, sanitize_html(caption), true
}

// Parse already-sanitized HTML into the block list. This intentionally handles
// the subset the WYSIWYG editor can produce; unknown top-level markup is kept
// as an HTML paragraph block so no content is lost.
content_parse_blocks :: proc(clean_html: string) -> []Content_Block {
	blocks := make([dynamic]Content_Block)
	inline := strings.builder_make()
	flush_inline :: proc(blocks: ^[dynamic]Content_Block, inline: ^strings.Builder) {
		text := strings.trim_space(strings.to_string(inline^))
		if len(text) > 0 {
			append(blocks, Content_Block{
				id = content_block_id(len(blocks^), "paragraph", text),
				type = "paragraph",
				html = text,
			})
		}
		strings.builder_reset(inline)
	}
	i := 0
	for i < len(clean_html) {
		if clean_html[i] != '<' {
			next := strings.index_byte(clean_html[i:], '<')
			if next < 0 {
				strings.write_string(&inline, clean_html[i:])
				break
			}
			strings.write_string(&inline, clean_html[i:i + next])
			i += next
			continue
		}
		end := content_find_tag_end(clean_html, i)
		if end < 0 {
			strings.write_string(&inline, clean_html[i:])
			break
		}
		raw := clean_html[i + 1:end]
		trim_raw := strings.trim_space(raw)
		is_close := len(trim_raw) > 0 && trim_raw[0] == '/'
		tag := ""
		if !is_close {
			exact := trim_raw
			if semi := strings.index_any(exact, " \t\r\n/"); semi >= 0 do exact = exact[:semi]
			tag = strings.to_lower(exact, context.temp_allocator)
		}
		if is_close || len(tag) == 0 {
			// Stray close or inline tag.
			if len(tag) > 0 && !content_is_block_tag(tag) {
				strings.write_string(&inline, clean_html[i:end + 1])
			} else if len(tag) > 0 {
				// closing block tags should have been consumed with their block
			}
			i = end + 1
			continue
		}
		if tag == "hr" {
			flush_inline(&blocks, &inline)
			append(&blocks, Content_Block{id = content_block_id(len(blocks), "divider", ""), type = "divider"})
			i = end + 1
			continue
		}
		if tag == "img" {
			flush_inline(&blocks, &inline)
			src := ""
			alt := ""
			if v, ok := html_find_attr(raw, "src"); ok do src = strings.trim_space(v)
			if v, ok := html_find_attr(raw, "alt"); ok do alt = v
			if len(src) > 0 && html_safe_image_url(src) {
				append(&blocks, Content_Block{id = content_block_id(len(blocks), "image", src), type = "image", src = src, alt = alt})
			}
			i = end + 1
			continue
		}
		if !content_is_block_tag(tag) {
			strings.write_string(&inline, clean_html[i:end + 1])
			i = end + 1
			continue
		}
		flush_inline(&blocks, &inline)
		inner_start := end + 1
		close_start, after, ok := content_find_block_end(clean_html, inner_start, tag)
		if !ok {
			i = end + 1
			continue
		}
		inner := clean_html[inner_start:close_start]
		switch tag {
		case "p":
			append(&blocks, Content_Block{id = content_block_id(len(blocks), "paragraph", inner), type = "paragraph", html = inner})
		case "h2", "h3":
			append(&blocks, Content_Block{id = content_block_id(len(blocks), "heading", inner), type = "heading", level = tag == "h2" ? 2 : 3, html = inner})
		case "blockquote":
			append(&blocks, Content_Block{id = content_block_id(len(blocks), "quote", inner), type = "quote", html = inner})
		case "pre":
			append(&blocks, Content_Block{id = content_block_id(len(blocks), "code", inner), type = "code", html = inner})
		case "ul", "ol":
			items := content_parse_items(inner)
			append(&blocks, Content_Block{
				id = content_block_id(len(blocks), "list", inner),
				type = "list",
				ordered = tag == "ol",
				items = items,
				html = inner,
			})
		case "figure":
			src, alt, caption, img_ok := content_parse_image_figure(inner)
			if img_ok {
				append(&blocks, Content_Block{id = content_block_id(len(blocks), "image", src), type = "image", src = src, alt = alt, caption = caption})
			} else {
				append(&blocks, Content_Block{id = content_block_id(len(blocks), "paragraph", inner), type = "paragraph", html = inner})
			}
		}
		i = after
	}
	flush_inline(&blocks, &inline)
	return blocks[:]
}

@(private = "file")
content_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	strings.write_string(b, json_escape(s))
	strings.write_byte(b, '"')
}

@(private = "file")
content_write_blocks_json :: proc(blocks: []Content_Block) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"version":`)
	fmt.sbprintf(&b, "%d", CONTENT_VERSION)
	strings.write_string(&b, `,"blocks":[`)
	for blk, i in blocks {
		if i > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, `{"id":`)
		content_json_string(&b, blk.id)
		strings.write_string(&b, `,"type":`)
		content_json_string(&b, blk.type)
		switch blk.type {
		case "paragraph", "quote", "code":
			strings.write_string(&b, `,"html":`)
			content_json_string(&b, blk.html)
		case "heading":
			strings.write_string(&b, `,"level":`)
			fmt.sbprintf(&b, "%d", blk.level)
			strings.write_string(&b, `,"html":`)
			content_json_string(&b, blk.html)
		case "list":
			strings.write_string(&b, `,"ordered":`)
			strings.write_string(&b, blk.ordered ? "true" : "false")
			strings.write_string(&b, `,"items":[`)
			for it, j in blk.items {
				if j > 0 do strings.write_byte(&b, ',')
				content_json_string(&b, it)
			}
			strings.write_string(&b, `]`)
		case "image":
			strings.write_string(&b, `,"src":`)
			content_json_string(&b, blk.src)
			strings.write_string(&b, `,"alt":`)
			content_json_string(&b, blk.alt)
			strings.write_string(&b, `,"caption":`)
			content_json_string(&b, blk.caption)
		case "module":
			strings.write_string(&b, `,"module_id":`)
			content_json_string(&b, blk.module_id)
			strings.write_string(&b, `,"module_type":`)
			content_json_string(&b, blk.module_type)
		}
		strings.write_byte(&b, '}')
	}
	strings.write_string(&b, `]}`)
	return strings.to_string(b)
}

content_document_from_html :: proc(html: string) -> string {
	clean := sanitize_html(html)
	blocks := content_parse_blocks(clean)
	return content_write_blocks_json(blocks)
}

content_document_from_editor_html :: proc(body: string) -> string {
	return content_document_from_html(story_html(body))
}

@(private = "file")
content_obj_string :: proc(o: json.Object, key: string, fallback := "") -> string {
	v, ok := o[key]
	if !ok do return fallback
	#partial switch x in v {
	case json.String: return string(x)
	case json.Integer: return fmt.tprintf("%d", i64(x))
	case json.Float: return fmt.tprintf("%v", f64(x))
	case json.Boolean: return bool(x) ? "true" : "false"
	}
	return fallback
}

@(private = "file")
content_obj_int :: proc(o: json.Object, key: string, fallback := 0) -> int {
	v, ok := o[key]
	if !ok do return fallback
	#partial switch x in v {
	case json.Integer: return int(x)
	case json.Float:   return int(x)
	case json.String:
		if n, nok := parse_i64(string(x)); nok do return int(n)
	}
	return fallback
}

@(private = "file")
content_obj_bool :: proc(o: json.Object, key: string, fallback := false) -> bool {
	v, ok := o[key]
	if !ok do return fallback
	#partial switch x in v {
	case json.Boolean: return bool(x)
	case json.Integer: return x != 0
	}
	return fallback
}

@(private = "file")
content_obj_items :: proc(o: json.Object, key: string) -> []string {
	out := make([dynamic]string)
	v, ok := o[key]
	if !ok do return out[:]
	arr, aok := v.(json.Array)
	if !aok do return out[:]
	for item in arr {
		if s, sok := item.(json.String); sok do append(&out, sanitize_html(string(s)))
	}
	return out[:]
}

@(private = "file")
content_module_html :: proc(story_id: i64, module_id, module_type: string) -> string {
	inst, ok := story_module_find(story_id, module_id, ext.Module_Host_Content)
	if !ok && len(module_type) > 0 {
		inst, ok = story_module_find_by_type(story_id, module_type, ext.Module_Host_Content)
	}
	if !ok do return ""
	return story_module_render_html(inst)
}

// Render a content document to HTML. When `story_id` is set, module blocks are
// resolved from `story_modules` (host = content) and rendered by their
// registered extension.
content_document_to_html :: proc(content_json: string, story_id: i64 = 0) -> (string, bool) {
	if len(strings.trim_space(content_json)) == 0 do return "", false
	v, err := json.parse_string(content_json, .JSON, true, context.temp_allocator)
	if err != nil do return "", false
	root, ok := v.(json.Object)
	if !ok do return "", false
	blocks_val, bok := root["blocks"]
	if !bok do return "", false
	blocks, aok := blocks_val.(json.Array)
	if !aok do return "", false
	out := strings.builder_make()
	for block_val in blocks {
		obj, oobj := block_val.(json.Object)
		if !oobj do continue
		typ := content_obj_string(obj, "type")
		switch typ {
		case "paragraph":
			strings.write_string(&out, "<p>")
			strings.write_string(&out, sanitize_html(content_obj_string(obj, "html")))
			strings.write_string(&out, "</p>")
		case "heading":
			level := content_obj_int(obj, "level", 2)
			if level < 2 do level = 2
			if level > 6 do level = 6
			strings.write_string(&out, fmt.tprintf("<h%d>", level))
			strings.write_string(&out, sanitize_html(content_obj_string(obj, "html")))
			strings.write_string(&out, fmt.tprintf("</h%d>", level))
		case "quote":
			strings.write_string(&out, "<blockquote>")
			strings.write_string(&out, sanitize_html(content_obj_string(obj, "html")))
			strings.write_string(&out, "</blockquote>")
		case "code":
			strings.write_string(&out, "<pre>")
			strings.write_string(&out, sanitize_html(content_obj_string(obj, "html")))
			strings.write_string(&out, "</pre>")
		case "divider":
			strings.write_string(&out, "<hr>")
		case "list":
			items := content_obj_items(obj, "items")
			if len(items) == 0 {
				html := sanitize_html(content_obj_string(obj, "html"))
				if len(html) > 0 {
					strings.write_string(&out, content_obj_bool(obj, "ordered", false) ? "<ol>" : "<ul>")
					strings.write_string(&out, html)
					strings.write_string(&out, content_obj_bool(obj, "ordered", false) ? "</ol>" : "</ul>")
				}
				continue
			}
			ordered := content_obj_bool(obj, "ordered", false)
			strings.write_string(&out, ordered ? "<ol>" : "<ul>")
			for it in items {
				strings.write_string(&out, "<li>")
				strings.write_string(&out, it)
				strings.write_string(&out, "</li>")
			}
			strings.write_string(&out, ordered ? "</ol>" : "</ul>")
		case "image":
			src := strings.trim_space(content_obj_string(obj, "src"))
			if len(src) == 0 || !html_safe_image_url(src) do continue
			alt := content_obj_string(obj, "alt")
			caption := sanitize_html(content_obj_string(obj, "caption"))
			strings.write_string(&out, "<figure><img src=\"")
			html_escape_attr(&out, src)
			strings.write_string(&out, "\" alt=\"")
			html_escape_attr(&out, alt)
			strings.write_string(&out, "\">")
			if len(caption) > 0 {
				strings.write_string(&out, "<figcaption>")
				strings.write_string(&out, caption)
				strings.write_string(&out, "</figcaption>")
			}
			strings.write_string(&out, "</figure>")
		case "module":
			module_id := content_obj_string(obj, "module_id")
			module_type := content_obj_string(obj, "module_type")
			html := content_module_html(story_id, module_id, module_type)
			if len(html) > 0 do strings.write_string(&out, html)
		}
	}
	return strings.to_string(out), true
}

// Rendered HTML for a story body: prefers the structured content document and
// falls back to sanitized legacy body HTML when no document is stored.
story_content_html :: proc(st: Story) -> string {
	if len(strings.trim_space(st.content_json)) > 0 {
		if html, ok := content_document_to_html(st.content_json, st.id); ok {
			return html
		}
	}
	return story_html(st.body)
}
