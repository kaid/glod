// Native (non-Wasm) Net_Capability for SSR prefetch.
//
// MVP: performs a blocking HTTP/1.1 request on the calling thread (http://
// only), parses Content-Length/close-delimited response and invokes the
// callback BEFORE returning. core.Resource supports synchronous completion,
// so SSR setup sees the loaded data immediately.
#+build !js
package driver_native

import "core:fmt"
import "core:net"
import "core:strings"
import hg "../../core"

net_capability :: proc() -> hg.Net_Capability {
	return hg.Net_Capability{
		data   = nil,
		fetch  = blocking_fetch,
		cancel = blocking_cancel,
	}
}

blocking_cancel :: proc(cap: ^hg.Net_Capability, handle: hg.Task_Handle) {
	_ = cap
	_ = handle
}

http_request :: proc(options: hg.Fetch_Options) -> (body: []u8, err: string) {
	url := options.url
	if !strings.has_prefix(url, "http://") {
		return nil, "only http:// URLs are supported by the native client"
	}
	rest := url[7:]
	slash := strings.index(rest, "/")
	hostport := slash >= 0 ? rest[:slash] : rest
	path := slash >= 0 ? rest[slash:] : "/"
	if len(hostport) == 0 do return nil, "empty URL host"
	if strings.index(hostport, ":") < 0 {
		hostport = strings.concatenate([]string{hostport, ":80"})
	}

	sock, derr := net.dial_tcp_from_hostname_and_port_string(hostport)
	if derr != nil {
		return nil, fmt.aprintf("dial failed: %v", derr)
	}
	defer net.close(net.Any_Socket(sock))

	method := "GET"
	#partial switch options.method {
	case .POST:   method = "POST"
	case .PUT:    method = "PUT"
	case .DELETE: method = "DELETE"
	case .PATCH:  method = "PATCH"
	}

	req := strings.builder_make()
	strings.write_string(&req, method)
	strings.write_byte(&req, ' ')
	strings.write_string(&req, path)
	strings.write_string(&req, " HTTP/1.1\r\nHost: ")
	strings.write_string(&req, hostport)
	strings.write_string(&req, "\r\nConnection: close\r\nContent-Length: ")
	fmt.sbprintf(&req, "%d", len(options.body))
	strings.write_string(&req, "\r\n")
	for h in options.headers {
		strings.write_string(&req, h.name)
		strings.write_string(&req, ": ")
		strings.write_string(&req, h.value)
		strings.write_string(&req, "\r\n")
	}
	strings.write_string(&req, "\r\n")
	if len(options.body) > 0 {
		strings.write_bytes(&req, options.body)
	}

	raw_req := transmute([]u8)strings.to_string(req)
	sent := 0
	for sent < len(raw_req) {
		n, serr := net.send_tcp(sock, raw_req[sent:])
		if serr != nil {
			strings.builder_destroy(&req)
			return nil, fmt.aprintf("send failed: %v", serr)
		}
		if n <= 0 {
			strings.builder_destroy(&req)
			return nil, "send failed: closed"
		}
		sent += n
	}
	strings.builder_destroy(&req)

	response := make([dynamic]u8)
	recv_buf: [4096]u8
	recv_err := ""
	for {
		n, rerr := net.recv_tcp(sock, recv_buf[:])
		if n > 0 {
			append(&response, ..recv_buf[:n])
		}
		if rerr != nil {
			if len(response) == 0 {
				recv_err = fmt.aprintf("recv failed: %v", rerr)
			}
			break
		}
		if n <= 0 do break
		if len(response) > 16 * 1024 * 1024 do break
	}
	if len(recv_err) > 0 do return nil, recv_err
	if len(response) == 0 do return nil, "empty response"

	data := response[:]
	sep := strings.index(string(data), "\r\n\r\n")
	if sep < 0 do return nil, "malformed HTTP response"
	head := string(data[:sep])
	line_end := strings.index(head, "\r\n")
	status_line := line_end >= 0 ? head[:line_end] : head
	sp := strings.index(status_line, " ")
	if sp < 0 do return nil, "malformed status line"
	code := 0
	for i in sp + 1..<len(status_line) {
		c := status_line[i]
		if c == ' ' do break
		if c < '0' || c > '9' do return nil, "malformed status code"
		code = code * 10 + int(c - '0')
	}
	if code < 200 || code >= 300 do return nil, fmt.aprintf("HTTP %d", code)
	return data[sep + 4:], ""
}

blocking_fetch :: proc(
	cap: ^hg.Net_Capability,
	scope: ^hg.Scope,
	options: hg.Fetch_Options,
	callback: hg.Fetch_Callback,
	user_data: rawptr,
) -> hg.Task_Handle {
	_ = cap
	_ = scope
	body, err := http_request(options)
	if callback != nil {
		callback(body, err, user_data)
	}
	return hg.Task_Handle(1)
}
