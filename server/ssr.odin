// Server-side rendering helpers for Huginn islands.
//
// The server owns the static HTML (海洋); each interactive island is emitted as
// `<huginn-island name="..." data-props="base64(binary props)">inner</huginn-island>`
// so the Wasm loader can find it, hand props to the component and hydrate the
// existing DOM nodes without recreating them.
package server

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

// Render one island wrapper. `inner_html` is trusted server-rendered markup;
// `props` are opaque bytes encoded as base64 in `data-props`.
render_island :: proc(sb: ^strings.Builder, name: string, props: []u8, inner_html: string) {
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

	strings.write_string(sb, ">")
	strings.write_string(sb, inner_html)
	strings.write_string(sb, "</huginn-island>")
}
