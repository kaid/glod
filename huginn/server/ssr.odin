// Server-side rendering helpers for Huginn islands.
//
// The server owns the static HTML (海洋); each interactive island is emitted as
// `<huginn-island name="..." data-props="base64(binary props)">inner</huginn-island>`
// so the Wasm loader can find it, hand props to the component and hydrate the
// existing DOM nodes without recreating them.
package server

import "core:fmt"
import base64 "core:encoding/base64"
import "core:strings"

write_attr_escaped :: proc(sb: ^strings.Builder, s: string) {
	for i in 0..<len(s) {
		c := s[i]
		switch c {
		case '&': strings.write_string(sb, "&amp;")
		case '"': strings.write_string(sb, "&quot;")
		case '<': strings.write_string(sb, "&lt;")
		case '>': strings.write_string(sb, "&gt;")
		case:     strings.write_byte(sb, c)
		}
	}
}

@(private = "file")
_render_island_marker :: proc(sb: ^strings.Builder, name: string, props: []u8, inner_html: string, marker: string) {
	strings.write_string(sb, `<huginn-island name="`)
	write_attr_escaped(sb, name)
	strings.write_string(sb, `"`)

	if len(props) > 0 {
		encoded, err := base64.encode(props, allocator = context.allocator)
		if err == nil {
			defer delete(encoded)
			strings.write_string(sb, ` data-props="`)
			strings.write_string(sb, encoded)
			strings.write_string(sb, `"`)
		}
	}
	if len(marker) > 0 {
		strings.write_string(sb, " ")
		strings.write_string(sb, marker)
	}

	strings.write_string(sb, ">")
	strings.write_string(sb, inner_html)
	strings.write_string(sb, "</huginn-island>")
}

// Render one island wrapper. `inner_html` is trusted server-rendered markup;
// `props` are opaque bytes encoded as base64 in `data-props`.
render_island :: proc(sb: ^strings.Builder, name: string, props: []u8, inner_html: string) {
	_render_island_marker(sb, name, props, inner_html, "")
}

// Layout islands are marked so client navigation can preserve their DOM/scope.
render_layout_island :: proc(sb: ^strings.Builder, name: string, props: []u8, inner_html: string) {
	_render_island_marker(sb, name, props, inner_html, `data-huginn-layout="1"`)
}

// Route/error islands are the replaceable content inside preserved layouts.
render_route_island :: proc(sb: ^strings.Builder, name: string, props: []u8, inner_html: string) {
	_render_island_marker(sb, name, props, inner_html, `data-huginn-route="1"`)
}

// Base64 helper used by streaming SSR patch scripts.
encode_base64 :: proc(data: []u8) -> string {
	encoded, err := base64.encode(data, allocator = context.allocator)
	if err != nil do return ""
	return encoded
}

// Build an inline script that applies an island patch chunk. The island name and
// HTML are base64-encoded so arbitrary markup/quotes cannot break the script.
island_patch_script :: proc(name: string, island_html: string, index := 0) -> string {
	name_enc := encode_base64(transmute([]u8)name)
	html_enc := encode_base64(transmute([]u8)island_html)
	index_buf := strings.builder_make()
	fmt.sbprintf(&index_buf, "%d", index)
	b := strings.builder_make()
	strings.write_string(&b, "<script>(function(){var n=atob('")
	strings.write_string(&b, name_enc)
	strings.write_string(&b, "'),h=atob('")
	strings.write_string(&b, html_enc)
	strings.write_string(&b, "');if(window.Huginn&&Huginn.patchIsland){Huginn.patchIsland(n,h,")
	strings.write_string(&b, strings.to_string(index_buf))
	strings.write_string(&b, ")}else{var el=document.querySelector('huginn-island[data-huginn-route]');if(el)el.outerHTML=h}})();</script>")
	return strings.to_string(b)
}


// Chunked island patch protocol: start -> chunks -> finish. Each message is a
// standalone <script> tag so responses can stream chunks without waiting for the
// entire island HTML to be serialized first. The client buffers chunks under
// (name, index) and applies them atomically in finishIslandPatch.
island_patch_start_script :: proc(name: string, index := 0) -> string {
	name_enc := encode_base64(transmute([]u8)name)
	index_buf := strings.builder_make()
	fmt.sbprintf(&index_buf, "%d", index)
	b := strings.builder_make()
	strings.write_string(&b, "<script>(function(){var n=atob('")
	strings.write_string(&b, name_enc)
	strings.write_string(&b, "');if(window.Huginn&&Huginn.beginIslandPatch){Huginn.beginIslandPatch(n,")
	strings.write_string(&b, strings.to_string(index_buf))
	strings.write_string(&b, ")}})();</script>")
	return strings.to_string(b)
}

island_patch_chunk_script :: proc(name, chunk_html: string, index := 0) -> string {
	name_enc := encode_base64(transmute([]u8)name)
	chunk_enc := encode_base64(transmute([]u8)chunk_html)
	index_buf := strings.builder_make()
	fmt.sbprintf(&index_buf, "%d", index)
	b := strings.builder_make()
	strings.write_string(&b, "<script>(function(){var n=atob('")
	strings.write_string(&b, name_enc)
	strings.write_string(&b, "');if(window.Huginn&&Huginn.islandPatchChunk){Huginn.islandPatchChunk(n,atob('")
	strings.write_string(&b, chunk_enc)
	strings.write_string(&b, "'),")
	strings.write_string(&b, strings.to_string(index_buf))
	strings.write_string(&b, ")}})();</script>")
	return strings.to_string(b)
}

island_patch_end_script :: proc(name: string, index := 0) -> string {
	name_enc := encode_base64(transmute([]u8)name)
	index_buf := strings.builder_make()
	fmt.sbprintf(&index_buf, "%d", index)
	b := strings.builder_make()
	strings.write_string(&b, "<script>(function(){var n=atob('")
	strings.write_string(&b, name_enc)
	strings.write_string(&b, "');if(window.Huginn&&Huginn.finishIslandPatch){Huginn.finishIslandPatch(n,")
	strings.write_string(&b, strings.to_string(index_buf))
	strings.write_string(&b, ")}})();</script>")
	return strings.to_string(b)
}

island_patch_chunked_script :: proc(name, island_html: string, index := 0, chunk_size := 8192) -> string {
	cs := chunk_size
	if cs <= 0 do cs = 8192
	b := strings.builder_make()
	strings.write_string(&b, island_patch_start_script(name, index))
	data := transmute([]u8)island_html
	pos := 0
	for pos < len(data) {
		end := pos + cs
		if end > len(data) do end = len(data)
		strings.write_string(&b, island_patch_chunk_script(name, string(data[pos:end]), index))
		pos = end
	}
	strings.write_string(&b, island_patch_end_script(name, index))
	return strings.to_string(b)
}

// Error-boundary patch: replaces a route/island with a safe role="alert" box
// and fires huginn:patch-error + huginn:patched on the replacement element.
island_patch_error_script :: proc(name, message: string, index := 0) -> string {
	name_enc := encode_base64(transmute([]u8)name)
	msg_enc := encode_base64(transmute([]u8)message)
	index_buf := strings.builder_make()
	fmt.sbprintf(&index_buf, "%d", index)
	b := strings.builder_make()
	strings.write_string(&b, "<script>(function(){var n=atob('")
	strings.write_string(&b, name_enc)
	strings.write_string(&b, "'),m=atob('")
	strings.write_string(&b, msg_enc)
	strings.write_string(&b, "');if(window.Huginn&&Huginn.patchIslandError){Huginn.patchIslandError(n,m,")
	strings.write_string(&b, strings.to_string(index_buf))
	strings.write_string(&b, ")}else{var el=document.querySelector('huginn-island[data-huginn-route]');if(el){el.innerHTML='';var d=document.createElement('div');d.setAttribute('role','alert');d.textContent=m;el.appendChild(d)}}})();</script>")
	return strings.to_string(b)
}
