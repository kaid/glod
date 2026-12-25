#+build !js
package app

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:strings"
import "core:time"
import curl "vendor:curl"

INVITE_TTL_SECONDS :: i64(7 * 24 * 60 * 60)
PASSWORD_RESET_TTL_SECONDS :: i64(60 * 60)
EMAIL_VERIFY_TTL_SECONDS :: i64(24 * 60 * 60)
TOKEN_KIND_PASSWORD_RESET :: "password_reset"
TOKEN_KIND_EMAIL_VERIFY :: "email_verify"
OUTBOX_MAX_ATTEMPTS :: 5

Invite_Outbox_Row :: struct {
	id:         i64,
	invite_id:  i64,
	to_email:   string,
	subject:    string,
	body:       string,
	invite_url: string,
	attempts:   int,
}

Smtp_Reader :: struct {
	data:   []u8,
	offset: int,
}

smtp_read_cb :: proc "c" (buffer: [^]byte, size, nitems: c.size_t, user: rawptr) -> c.size_t {
	context = runtime.default_context()
	r := cast(^Smtp_Reader)user
	if r == nil do return 0
	want := int(size * nitems)
	remaining := len(r.data) - r.offset
	if want > remaining do want = remaining
	if want <= 0 do return 0
	for i in 0..<want do buffer[i] = r.data[r.offset + i]
	r.offset += want
	return c.size_t(want)
}

cstring_for :: proc(s: string) -> (cstring, []u8) {
	buf := make([]u8, len(s) + 1)
	for i in 0..<len(s) do buf[i] = s[i]
	buf[len(s)] = 0
	return cstring(raw_data(buf)), buf
}

smtp_rfc2822_date :: proc() -> string {
	now := time.now()
	dt, ok := time.time_to_datetime(now)
	if !ok do return "Thu, 01 Jan 1970 00:00:00 +0000"
	wd := [7]string{"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"}
	mon := [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	wi := int(time.weekday(now))
	if wi < 0 || wi > 6 do wi = 0
	mi := int(dt.month) - 1
	if mi < 0 || mi > 11 do mi = 0
	return fmt.aprintf("%s, %02d %s %04d %02d:%02d:%02d +0000", wd[wi], int(dt.day), mon[mi], int(dt.year), int(dt.hour), int(dt.minute), int(dt.second))
}

header_safe :: proc(s: string) -> string {
	b := strings.builder_make()
	for i in 0..<len(s) {
		switch s[i] {
		case '\r', '\n': strings.write_byte(&b, ' ')
		case: strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

smtp_send :: proc(to_email, subject, body: string) -> (bool, string) {
	host, port, user, password, from_addr, tls_mode := smtp_config()
	h_host := strings.trim_space(host)
	if len(h_host) == 0 do return false, "SMTP is not configured."
	scheme := tls_mode == "ssl" ? "smtps" : "smtp"
	url := fmt.aprintf("%s://%s:%s", scheme, h_host, port)
	defer delete(url)
	from_header := header_safe(strings.trim_space(from_addr))
	to_header := header_safe(strings.trim_space(to_email))
	subj_header := header_safe(strings.trim_space(subject))
	from_cmd := strings.has_prefix(from_header, "<") ? from_header : strings.concatenate([]string{"<", from_header, ">"}, context.allocator)
	to_cmd := strings.has_prefix(to_header, "<") ? to_header : strings.concatenate([]string{"<", to_header, ">"}, context.allocator)
	date_header := smtp_rfc2822_date()
	msg_builder := strings.builder_make()
	strings.write_string(&msg_builder, "From: ")
	strings.write_string(&msg_builder, from_header)
	strings.write_string(&msg_builder, "\r\nTo: ")
	strings.write_string(&msg_builder, to_header)
	strings.write_string(&msg_builder, "\r\nSubject: ")
	strings.write_string(&msg_builder, subj_header)
	strings.write_string(&msg_builder, "\r\nDate: ")
	strings.write_string(&msg_builder, date_header)
	strings.write_string(&msg_builder, "\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n")
	for i in 0..<len(body) {
		if body[i] == '\n' {
			strings.write_string(&msg_builder, "\r\n")
		} else if body[i] != '\r' {
			strings.write_byte(&msg_builder, body[i])
		}
	}
	strings.write_string(&msg_builder, "\r\n")
	message := strings.to_string(msg_builder)
	defer strings.builder_destroy(&msg_builder)

	h := curl.easy_init()
	if h == nil do return false, "Could not initialize SMTP transport."
	defer curl.easy_cleanup(h)

	c_url, url_buf := cstring_for(url)
	defer delete(url_buf)
	c_from, from_buf := cstring_for(from_cmd)
	defer delete(from_buf)
	c_to, to_buf := cstring_for(to_cmd)
	defer delete(to_buf)
	list: ^curl.slist
	defer if list != nil do curl.slist_free_all(list)
	list = curl.slist_append(list, c_to)

	reader := Smtp_Reader{data = transmute([]u8)message}
	_ = curl.easy_setopt(h, .URL, c_url)
	_ = curl.easy_setopt(h, .UPLOAD, c.long(1))
	_ = curl.easy_setopt(h, .READFUNCTION, curl.read_callback(smtp_read_cb))
	_ = curl.easy_setopt(h, .READDATA, &reader)
	_ = curl.easy_setopt(h, .INFILESIZE, c.long(len(message)))
	_ = curl.easy_setopt(h, .MAIL_FROM, c_from)
	_ = curl.easy_setopt(h, .MAIL_RCPT, list)
	_ = curl.easy_setopt(h, .NOSIGNAL, c.long(1))
	_ = curl.easy_setopt(h, .CONNECTTIMEOUT, c.long(5))
	_ = curl.easy_setopt(h, .TIMEOUT, c.long(20))
	switch tls_mode {
	case "none":
		_ = curl.easy_setopt(h, .USE_SSL, c.long(curl.USESSL_NONE))
	case "ssl":
		_ = curl.easy_setopt(h, .USE_SSL, c.long(curl.USESSL_ALL))
	case:
		_ = curl.easy_setopt(h, .USE_SSL, c.long(curl.USESSL_ALL))
	}
	if len(user) > 0 {
		c_user, user_buf := cstring_for(user)
		defer delete(user_buf)
		c_pass, pass_buf := cstring_for(password)
		defer delete(pass_buf)
		_ = curl.easy_setopt(h, .USERNAME, c_user)
		_ = curl.easy_setopt(h, .PASSWORD, c_pass)
	}
	rc := curl.easy_perform(h)
	if rc != .E_OK {
		es := curl.easy_strerror(rc)
		return false, strings.clone(string(es), context.allocator)
	}
	return true, ""
}

valid_email :: proc(email: string) -> bool {
	e := strings.trim_space(email)
	if len(e) < 5 || len(e) > 254 do return false
	for i in 0..<len(e) {
		ch := e[i]
		if ch <= 32 || ch == 127 || ch == ',' || ch == ';' do return false
	}
	at := strings.index_byte(e, '@')
	if at <= 0 || at >= len(e) - 1 do return false
	if strings.index_byte(e[at + 1:], '@') >= 0 do return false
	dot := strings.index_byte(e[at + 1:], '.')
	return dot > 0 && dot < len(e) - at - 2
}
