// Sans-io HTTP/1.1 connection core.
//
// No sockets, no threads, no clock reads, no callbacks into the network layer.
// A host adapter feeds received bytes into `conn_feed`, drains
// `conn_pending_output` / `conn_consume_output`, and closes the transport when
// `conn_finished` is true. The same core can be driven by native nbio, a
// browser/test transport, or deterministic simulation.
package server


Parsed_Head :: struct {
	ok:            bool,
	err_status:    int,
	method:        Method,
	target:        string,
	path:          string,
	query:         string,
	minor_version: int,
	body_len:      int,
	keep_alive:    bool,
	head_total:    int,
	has_chunked:   bool,
}

ascii_lower :: proc(c: u8) -> u8 {
	return c >= 'A' && c <= 'Z' ? c + 32 : c
}

eq_ignore_case :: proc(a, b: string) -> bool {
	if len(a) != len(b) do return false
	for i in 0..<len(a) {
		if ascii_lower(a[i]) != ascii_lower(b[i]) do return false
	}
	return true
}

header_get :: proc(headers: []Header, name: string) -> (string, bool) {
	for h in headers {
		if eq_ignore_case(h.name, name) do return h.value, true
	}
	return "", false
}

trim_ows :: proc(data: []u8) -> []u8 {
	lo := 0
	hi := len(data)
	for lo < hi && (data[lo] == ' ' || data[lo] == '\t') do lo += 1
	for hi > lo && (data[hi - 1] == ' ' || data[hi - 1] == '\t') do hi -= 1
	return data[lo:hi]
}

find_crlf :: proc(data: []u8, start: int) -> int {
	for i := start; i + 1 < len(data); i += 1 {
		if data[i] == '\r' && data[i + 1] == '\n' do return i
	}
	return -1
}

find_head_end :: proc(data: []u8) -> int {
	if len(data) < 4 do return -1
	for i := 0; i + 3 < len(data); i += 1 {
		if data[i] == '\r' && data[i + 1] == '\n' && data[i + 2] == '\r' && data[i + 3] == '\n' {
			return i
		}
	}
	return -1
}

method_from_string :: proc(s: string) -> Method {
	switch s {
	case "GET":     return .GET
	case "HEAD":    return .HEAD
	case "POST":    return .POST
	case "PUT":     return .PUT
	case "DELETE":  return .DELETE
	case "PATCH":   return .PATCH
	case "OPTIONS": return .OPTIONS
	}
	return .Unknown
}

contains_token_ci :: proc(value: string, token: string) -> bool {
	i := 0
	for i <= len(value) {
		start := i
		for i < len(value) && value[i] != ',' do i += 1
		part := value[start:i]
		// trim ASCII spaces/tabs
		lo := 0
		hi := len(part)
		for lo < hi && (part[lo] == ' ' || part[lo] == '\t') do lo += 1
		for hi > lo && (part[hi - 1] == ' ' || part[hi - 1] == '\t') do hi -= 1
		if eq_ignore_case(part[lo:hi], token) do return true
		i += 1 // skip comma
	}
	return false
}

parse_content_length :: proc(s: string) -> int {
	if len(s) == 0 do return -1
	value := 0
	for i in 0..<len(s) {
		c := s[i]
		if c < '0' || c > '9' do return -1
		if value > (max(int) - 9) / 10 do return -1
		value = value * 10 + int(c - '0')
	}
	return value
}

parse_request_head :: proc(conn: ^Connection, data: []u8, head_start: int) -> Parsed_Head {
	out := Parsed_Head{}
	out.err_status = 400

	clear(&conn.headers)

	line_end := find_crlf(data, 0)
	if line_end < 0 || line_end > head_start do return out

	line := string(data[:line_end])
	sp1 := -1
	sp2 := -1
	for i in 0..<len(line) {
		if line[i] == ' ' {
			if sp1 < 0 {
				sp1 = i
			} else {
				sp2 = i
				break
			}
		}
	}
	if sp1 <= 0 || sp2 < 0 || sp2 + 1 >= len(line) do return out
	if sp1 + 1 >= sp2 do return out

	method := method_from_string(line[:sp1])
	if method == .Unknown do return out
	target := line[sp1 + 1:sp2]
	version := line[sp2 + 1:]
	if len(version) != 8 || version[:7] != "HTTP/1." do return out
	minor := int(version[7] - '0')
	if minor != 0 && minor != 1 do return out

	content_length := -1
	chunked := false
	conn_close := false
	conn_keep_alive := false

	pos := line_end + 2
	for pos < head_start {
		le := find_crlf(data, pos)
		if le < 0 || le > head_start do return out
		hline := data[pos:le]
		if len(hline) == 0 do break

		colon := -1
		for i in 0..<len(hline) {
			if hline[i] == ':' {
				colon = i
				break
			}
		}
		if colon <= 0 do return out

		name := string(hline[:colon])
		value_bytes := trim_ows(hline[colon + 1:])
		value := string(value_bytes)

		if eq_ignore_case(name, "Content-Length") {
			cl := parse_content_length(value)
			if cl < 0 do return out
			if content_length >= 0 && content_length != cl do return out
			content_length = cl
		} else if eq_ignore_case(name, "Transfer-Encoding") {
			if contains_token_ci(value, "chunked") do chunked = true
		} else if eq_ignore_case(name, "Connection") {
			if contains_token_ci(value, "close") do conn_close = true
			if contains_token_ci(value, "keep-alive") do conn_keep_alive = true
		}

		append(&conn.headers, Header{name = name, value = value})
		pos = le + 2
	}

	if content_length < 0 do content_length = 0
	if content_length > conn.max_body {
		out.err_status = 413
		return out
	}
	if chunked {
		out.err_status = 501
		return out
	}

	keep_alive := minor == 1
	if minor == 0 do keep_alive = conn_keep_alive
	if conn_close do keep_alive = false

	path := target
	query := ""
	for i in 0..<len(target) {
		if target[i] == '?' {
			path = target[:i]
			query = target[i + 1:]
			break
		}
	}

	out.ok = true
	out.err_status = 0
	out.method = method
	out.target = target
	out.path = path
	out.query = query
	out.minor_version = minor
	out.body_len = content_length
	out.keep_alive = keep_alive
	out.head_total = head_start + 4
	out.has_chunked = chunked
	return out
}

// ------------------------------------------------------------ response -

status_text :: proc(status: int) -> string {
	switch status {
	case 200: return "OK"
	case 201: return "Created"
	case 202: return "Accepted"
	case 204: return "No Content"
	case 301: return "Moved Permanently"
	case 302: return "Found"
	case 303: return "See Other"
	case 304: return "Not Modified"
	case 307: return "Temporary Redirect"
	case 308: return "Permanent Redirect"
	case 400: return "Bad Request"
	case 401: return "Unauthorized"
	case 403: return "Forbidden"
	case 404: return "Not Found"
	case 405: return "Method Not Allowed"
	case 413: return "Payload Too Large"
	case 431: return "Request Header Fields Too Large"
	case 500: return "Internal Server Error"
	case 501: return "Not Implemented"
	}
	return "Unknown"
}

append_str :: proc(buf: ^[dynamic]u8, s: string) {
	append(buf, ..transmute([]u8)s)
}

append_hex :: proc(buf: ^[dynamic]u8, value: int) {
	v := value
	if v <= 0 {
		append(buf, '0')
		return
	}
	tmp: [32]u8
	n := 0
	hex := "0123456789abcdef"
	for v > 0 {
		tmp[n] = hex[v & 15]
		n += 1
		v >>= 4
	}
	for i := n - 1; i >= 0; i -= 1 {
		append(buf, tmp[i])
	}
}

append_int :: proc(buf: ^[dynamic]u8, value: int) {
	v := value
	if v < 0 {
		append(buf, '-')
		v = -v
	}
	if v == 0 {
		append(buf, '0')
		return
	}
	tmp: [24]u8
	n := 0
	for v > 0 {
		tmp[n] = u8('0' + v % 10)
		n += 1
		v /= 10
	}
	for i := n - 1; i >= 0; i -= 1 {
		append(buf, tmp[i])
	}
}
