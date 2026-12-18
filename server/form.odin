package server

import "core:strings"
import hg "../core"

// Parse a request body as application/x-www-form-urlencoded or
// multipart/form-data (when Content-Type starts with multipart/form-data).
// Multipart file parts are available via hg.form_file / fd.files.
parse_form :: proc(req: ^Request, allocator := context.allocator) -> hg.Form_Data {
	if req == nil do return hg.parse_form(nil, allocator)
	content_type := ""
	for h in req.headers {
		if strings.equal_fold(h.name, "Content-Type") {
			content_type = h.value
			break
		}
	}
	return hg.parse_form_content_type(req.body, content_type, allocator)
}
