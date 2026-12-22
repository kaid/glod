#+build !js
package app

import "base:runtime"
import "core:c"
import "core:crypto"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"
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

hash_invite_token :: proc(token: string) -> string {
	return sha256_hex(transmute([]u8)token)
}

new_invite_token :: proc() -> (string, string) {
	rnd: [32]u8
	crypto.rand_bytes(rnd[:])
	raw := hex_encode(rnd[:])
	return raw, hash_invite_token(raw)
}

invite_public_base :: proc(request_origin := "") -> string {
	b := strings.trim_space(base_url())
	if len(b) == 0 do b = strings.trim_space(request_origin)
	for len(b) > 0 && b[len(b) - 1] == '/' do b = b[:len(b) - 1]
	if len(b) == 0 do b = "http://localhost"
	return b
}

build_invite_link :: proc(token: string, request_origin := "") -> string {
	return fmt.aprintf("%s/register?invite=%s", invite_public_base(request_origin), token)
}

invite_email_body :: proc(link: string) -> string {
	return fmt.aprintf("Hello,\n\nYou've been invited to join %s.\n\nAccept your invitation:\n%s\n\nThis invitation expires in 7 days and can only be used once.\n\nIf you weren't expecting this, you can ignore this email.\n", site_name(), link)
}


enqueue_invite_mail :: proc(invite_id: i64, email, token: string, request_origin := "") -> (link: string, err: string) {
	link = build_invite_link(token, request_origin)
	subject := fmt.aprintf("You're invited to %s", site_name())
	body := invite_email_body(link)
	now := now_unix()
	stmt := db_prepare("INSERT INTO email_outbox (kind, invite_id, to_email, subject, body, invite_url, status, attempts, next_attempt_at, last_error, created_at) VALUES ('invite', ?1, ?2, ?3, ?4, ?5, 'queued', 0, ?6, '', ?7)")
	if stmt == nil do return link, "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, invite_id)
	stmt_bind_text(stmt, 2, email)
	stmt_bind_text(stmt, 3, subject)
	stmt_bind_text(stmt, 4, body)
	stmt_bind_text(stmt, 5, link)
	_ = sqlite3_bind_int64(stmt, 6, now)
	_ = sqlite3_bind_int64(stmt, 7, now)
	if sqlite3_step(stmt) != SQLITE_DONE do return link, "Could not queue invite email."
	return link, ""
}

cancel_outbox_for_invite :: proc(invite_id: i64) {
	if invite_id <= 0 do return
	stmt := db_prepare("UPDATE email_outbox SET status = 'cancelled', next_attempt_at = 0 WHERE invite_id = ?1 AND status IN ('queued', 'failed')")
	if stmt == nil do return
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, invite_id)
	_ = sqlite3_step(stmt)
}

peek_invite :: proc(token: string) -> (email: string, err: string) {
	t := strings.trim_space(token)
	if len(t) == 0 do return "", "Invite link is required."
	hash := hash_invite_token(t)
	stmt := db_prepare("SELECT email, used_at, revoked, expires_at FROM invites WHERE token_hash = ?1")
	if stmt == nil do return "", "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, hash)
	if sqlite3_step(stmt) != SQLITE_ROW do return "", "Invite link is invalid, used, or revoked."
	email = stmt_col_text(stmt, 0)
	used_at := sqlite3_column_int64(stmt, 1)
	revoked := sqlite3_column_int64(stmt, 2) != 0
	expires_at := sqlite3_column_int64(stmt, 3)
	if revoked || used_at > 0 do return "", "Invite link is invalid, used, or revoked."
	if expires_at > 0 && expires_at <= now_unix() do return "", "This invitation has expired."
	return email, ""
}

invite_email :: proc(token: string) -> (string, string) {
	return peek_invite(token)
}

find_invite :: proc(token: string) -> (i64, string) {
	t := strings.trim_space(token)
	if len(t) == 0 do return 0, "Invite link is required."
	hash := hash_invite_token(t)
	stmt := db_prepare("SELECT id, used_at, revoked, expires_at FROM invites WHERE token_hash = ?1")
	if stmt == nil do return 0, "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, hash)
	if sqlite3_step(stmt) != SQLITE_ROW do return 0, "Invite link is invalid, used, or revoked."
	id := sqlite3_column_int64(stmt, 0)
	used_at := sqlite3_column_int64(stmt, 1)
	revoked := sqlite3_column_int64(stmt, 2) != 0
	expires_at := sqlite3_column_int64(stmt, 3)
	if revoked || used_at > 0 do return 0, "Invite link is invalid, used, or revoked."
	if expires_at > 0 && expires_at <= now_unix() do return 0, "This invitation has expired."
	return id, ""
}

list_invites :: proc() -> []Invite_Info {
	out := make([dynamic]Invite_Info, 0, 16)
	stmt := db_prepare(`SELECT i.id, i.code, i.email, i.note, i.created_at, i.used_at, i.revoked, COALESCE(u.display_name, ''), i.expires_at, i.send_status, i.send_error,
		COALESCE((SELECT o.invite_url FROM email_outbox o WHERE o.invite_id = i.id AND o.invite_url != '' ORDER BY o.id DESC LIMIT 1), '')
		FROM invites i LEFT JOIN users u ON u.id = i.used_by
		ORDER BY i.created_at DESC, i.id DESC LIMIT 100`)
	if stmt == nil do return out[:]
	defer _ = sqlite3_finalize(stmt)
	now := now_unix()
	for sqlite3_step(stmt) == SQLITE_ROW {
		used_at := sqlite3_column_int64(stmt, 5)
		revoked := sqlite3_column_int64(stmt, 6) != 0
		expires_at := sqlite3_column_int64(stmt, 8)
		send_status := stmt_col_text(stmt, 9)
		send_error := stmt_col_text(stmt, 10)
		status := "Pending"
		active := true
		if revoked {
			status = "Revoked"
			active = false
		} else if used_at > 0 {
			status = "Used"
			used_name := stmt_col_text(stmt, 7)
			if len(used_name) > 0 do status = strings.concatenate([]string{"Used by ", used_name}, context.allocator)
			active = false
		} else if expires_at > 0 && expires_at <= now {
			status = "Expired"
			active = false
		} else {
			switch send_status {
			case "sent": status = "Sent"
			case "failed": status = "Failed"
			case: status = "Pending"
			}
		}
		expires_text := expires_at > 0 ? format_date(expires_at) : ""
		append(&out, Invite_Info{
			id = sqlite3_column_int64(stmt, 0),
			code = stmt_col_text(stmt, 1),
			email = stmt_col_text(stmt, 2),
			note = stmt_col_text(stmt, 3),
			status = status,
			created_text = format_date(sqlite3_column_int64(stmt, 4)),
			expires_text = expires_text,
			send_status = send_status,
			send_error = send_error,
			link = stmt_col_text(stmt, 11),
			active = active,
		})
	}
	return out[:]
}

create_invite :: proc(actor_id: i64, email, note: string, request_origin := "") -> (Invite_Info, string) {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_admin_role(actor.role) do return {}, "Only admins can create invites."
	addr := strings.to_lower(strings.trim_space(email), context.allocator)
	if !valid_email(addr) do return {}, "Enter a valid email address."
	n := strings.trim_space(note)
	if len(n) > 120 do return {}, "Invite note is too long (max 120 characters)."
	code := ""
	for attempt := 0; attempt < 5; attempt += 1 {
		rnd: [8]u8
		crypto.rand_bytes(rnd[:])
		candidate := hex_encode(rnd[:])
		check := db_prepare("SELECT id FROM invites WHERE code = ?1")
		if check != nil {
			stmt_bind_text(check, 1, candidate)
			exists := sqlite3_step(check) == SQLITE_ROW
			_ = sqlite3_finalize(check)
			if exists do continue
		}
		code = candidate
		break
	}
	if len(code) == 0 do return {}, "Could not generate invite code."
	token, token_hash := new_invite_token()
	now := now_unix()
	expires := now + INVITE_TTL_SECONDS
	stmt := db_prepare("INSERT INTO invites (code, email, note, created_by, created_at, token_hash, expires_at, send_status, send_error) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 'pending', '')")
	if stmt == nil do return {}, "Database error."
	stmt_bind_text(stmt, 1, code)
	stmt_bind_text(stmt, 2, addr)
	stmt_bind_text(stmt, 3, n)
	_ = sqlite3_bind_int64(stmt, 4, actor_id)
	_ = sqlite3_bind_int64(stmt, 5, now)
	stmt_bind_text(stmt, 6, token_hash)
	_ = sqlite3_bind_int64(stmt, 7, expires)
	if sqlite3_step(stmt) != SQLITE_DONE do return {}, "Could not create invite."
	invite_id := sqlite3_last_insert_rowid(g_db)
	_ = sqlite3_finalize(stmt)
	link, eerr := enqueue_invite_mail(invite_id, addr, token, request_origin)
	if len(eerr) > 0 do return {}, eerr
	record_audit(actor_id, "invite_create", "invite", invite_id, addr)
	return Invite_Info{
		id = invite_id,
		code = code,
		email = addr,
		note = n,
		status = "Pending",
		created_text = format_date(now),
		expires_text = format_date(expires),
		send_status = "pending",
		link = link,
		active = true,
	}, ""
}

resend_invite :: proc(actor_id, invite_id: i64, request_origin := "") -> (Invite_Info, string) {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_admin_role(actor.role) do return {}, "Only admins can send invites."
	if invite_id <= 0 do return {}, "Invite not found."
	look := db_prepare("SELECT email, note, used_at, revoked, created_at FROM invites WHERE id = ?1")
	if look == nil do return {}, "Database error."
	_ = sqlite3_bind_int64(look, 1, invite_id)
	if sqlite3_step(look) != SQLITE_ROW {
		_ = sqlite3_finalize(look)
		return {}, "Invite not found."
	}
	email := stmt_col_text(look, 0)
	note := stmt_col_text(look, 1)
	used_at := sqlite3_column_int64(look, 2)
	revoked := sqlite3_column_int64(look, 3) != 0
	created_at := sqlite3_column_int64(look, 4)
	_ = sqlite3_finalize(look)
	if revoked do return {}, "Invite is revoked."
	if used_at > 0 do return {}, "Invite has already been used."
	if !valid_email(email) do return {}, "Invite has no valid email address."
	token, token_hash := new_invite_token()
	now := now_unix()
	expires := now + INVITE_TTL_SECONDS
	cancel_outbox_for_invite(invite_id)
	up := db_prepare("UPDATE invites SET token_hash = ?1, expires_at = ?2, send_status = 'pending', send_error = '' WHERE id = ?3 AND used_at = 0 AND revoked = 0")
	if up == nil do return {}, "Database error."
	defer _ = sqlite3_finalize(up)
	stmt_bind_text(up, 1, token_hash)
	_ = sqlite3_bind_int64(up, 2, expires)
	_ = sqlite3_bind_int64(up, 3, invite_id)
	if sqlite3_step(up) != SQLITE_DONE do return {}, "Could not update invite."
	if sqlite3_changes(g_db) == 0 do return {}, "Invite is no longer available."
	link, eerr := enqueue_invite_mail(invite_id, email, token, request_origin)
	if len(eerr) > 0 do return {}, eerr
	record_audit(actor_id, "invite_resend", "invite", invite_id, email)
	return Invite_Info{
		id = invite_id,
		email = email,
		note = note,
		status = "Pending",
		created_text = format_date(created_at),
		expires_text = format_date(expires),
		send_status = "pending",
		link = link,
		active = true,
	}, ""
}

revoke_invite :: proc(actor_id, invite_id: i64) -> string {
	actor, aok := find_user_by_id(actor_id)
	if !aok || !is_admin_role(actor.role) do return "Only admins can revoke invites."
	if invite_id <= 0 do return "Invite not found."
	stmt := db_prepare("UPDATE invites SET revoked = 1 WHERE id = ?1 AND used_at = 0 AND revoked = 0")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, invite_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not revoke invite."
	if sqlite3_changes(g_db) == 0 do return "Invite is already used or revoked."
	cancel_outbox_for_invite(invite_id)
	record_audit(actor_id, "invite_revoke", "invite", invite_id)
	return ""
}

mark_invite_used :: proc(invite_id, user_id: i64) -> string {
	if invite_id <= 0 || user_id <= 0 do return "Invite not found."
	stmt := db_prepare("UPDATE invites SET used_by = ?1, used_at = ?2 WHERE id = ?3 AND used_by = 0 AND revoked = 0")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	_ = sqlite3_bind_int64(stmt, 1, user_id)
	_ = sqlite3_bind_int64(stmt, 2, now_unix())
	_ = sqlite3_bind_int64(stmt, 3, invite_id)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not record invite use."
	if sqlite3_changes(g_db) == 0 do return "Invite link is no longer available."
	cancel_outbox_for_invite(invite_id)
	record_audit(user_id, "invite_use", "invite", invite_id)
	return ""
}

cancel_outbox_for_kind_email :: proc(kind, email: string) {
	addr := strings.to_lower(strings.trim_space(email), context.allocator)
	if len(kind) == 0 || len(addr) == 0 do return
	stmt := db_prepare("UPDATE email_outbox SET status = 'cancelled', next_attempt_at = 0 WHERE kind = ?1 AND to_email = ?2 AND status IN ('queued', 'failed')")
	if stmt == nil do return
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, kind)
	stmt_bind_text(stmt, 2, addr)
	_ = sqlite3_step(stmt)
}

enqueue_account_mail :: proc(kind, email, subject, body, link: string) -> string {
	now := now_unix()
	stmt := db_prepare("INSERT INTO email_outbox (kind, invite_id, to_email, subject, body, invite_url, status, attempts, next_attempt_at, last_error, created_at) VALUES (?1, 0, ?2, ?3, ?4, ?5, 'queued', 0, ?6, '', ?7)")
	if stmt == nil do return "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, kind)
	stmt_bind_text(stmt, 2, email)
	stmt_bind_text(stmt, 3, subject)
	stmt_bind_text(stmt, 4, body)
	stmt_bind_text(stmt, 5, link)
	_ = sqlite3_bind_int64(stmt, 6, now)
	_ = sqlite3_bind_int64(stmt, 7, now)
	if sqlite3_step(stmt) != SQLITE_DONE do return "Could not queue email."
	return ""
}

create_account_token :: proc(user_id: i64, kind, email: string, ttl: i64) -> (token: string, err: string) {
	if user_id <= 0 do return "", "Account not found."
	addr := strings.to_lower(strings.trim_space(email), context.allocator)
	now := now_unix()
	raw, hash := new_invite_token()
	inv := db_prepare("UPDATE account_tokens SET used_at = ?1 WHERE user_id = ?2 AND kind = ?3 AND used_at = 0")
	if inv != nil {
		_ = sqlite3_bind_int64(inv, 1, now)
		_ = sqlite3_bind_int64(inv, 2, user_id)
		stmt_bind_text(inv, 3, kind)
		_ = sqlite3_step(inv)
		_ = sqlite3_finalize(inv)
	}
	if len(addr) > 0 do cancel_outbox_for_kind_email(kind, addr)
	ins := db_prepare("INSERT INTO account_tokens (user_id, kind, token_hash, email, expires_at, used_at, created_at) VALUES (?1, ?2, ?3, ?4, ?5, 0, ?6)")
	if ins == nil do return "", "Database error."
	defer _ = sqlite3_finalize(ins)
	_ = sqlite3_bind_int64(ins, 1, user_id)
	stmt_bind_text(ins, 2, kind)
	stmt_bind_text(ins, 3, hash)
	stmt_bind_text(ins, 4, addr)
	_ = sqlite3_bind_int64(ins, 5, now + ttl)
	_ = sqlite3_bind_int64(ins, 6, now)
	if sqlite3_step(ins) != SQLITE_DONE do return "", "Could not create account token."
	return raw, ""
}

build_reset_link :: proc(token: string, request_origin := "") -> string {
	return fmt.aprintf("%s/reset-password?token=%s", invite_public_base(request_origin), token)
}

build_verify_link :: proc(token: string, request_origin := "") -> string {
	return fmt.aprintf("%s/verify-email?token=%s", invite_public_base(request_origin), token)
}

password_reset_email_body :: proc(link: string) -> string {
	return fmt.aprintf("Hello,\n\nWe received a request to reset your password for %s.\n\nReset your password:\n%s\n\nThis link expires in 1 hour and can only be used once. If you didn't request this, you can ignore this email.\n", site_name(), link)
}

email_verify_body :: proc(link: string) -> string {
	return fmt.aprintf("Hello,\n\nPlease verify your email address for %s.\n\nVerify your email:\n%s\n\nThis link expires in 24 hours. If you didn't create an account or change your email, you can ignore this email.\n", site_name(), link)
}

request_password_reset :: proc(email: string, request_origin := "") -> (sent: bool, err: string) {
	addr := strings.to_lower(strings.trim_space(email), context.allocator)
	if !valid_email(addr) do return false, "Enter a valid email address."
	user, ok := find_user_by_email(addr)
	if !ok do return false, ""
	token, terr := create_account_token(user.id, TOKEN_KIND_PASSWORD_RESET, addr, PASSWORD_RESET_TTL_SECONDS)
	if len(terr) > 0 do return false, terr
	link := build_reset_link(token, request_origin)
	subject := fmt.aprintf("Reset your %s password", site_name())
	body := password_reset_email_body(link)
	if eerr := enqueue_account_mail(TOKEN_KIND_PASSWORD_RESET, addr, subject, body, link); len(eerr) > 0 do return false, eerr
	record_audit(user.id, "password_reset_request", "user", user.id, addr)
	return true, ""
}

peek_password_reset_token :: proc(token: string) -> (valid: bool, err: string) {
	t := strings.trim_space(token)
	if len(t) == 0 do return false, "Reset link is required."
	hash := hash_invite_token(t)
	stmt := db_prepare("SELECT user_id, used_at, expires_at FROM account_tokens WHERE token_hash = ?1 AND kind = 'password_reset'")
	if stmt == nil do return false, "Database error."
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, hash)
	if sqlite3_step(stmt) != SQLITE_ROW do return false, "This reset link is invalid or has expired."
	uid := sqlite3_column_int64(stmt, 0)
	used_at := sqlite3_column_int64(stmt, 1)
	expires_at := sqlite3_column_int64(stmt, 2)
	if used_at > 0 || expires_at <= now_unix() do return false, "This reset link is invalid or has expired."
	if _, uok := find_user_by_id(uid); !uok do return false, "This reset link is invalid or has expired."
	return true, ""
}

reset_password_with_token :: proc(token, new_password: string) -> string {
	if len(new_password) < PASSWORD_MIN_LENGTH do return "New password must be at least 8 characters."
	t := strings.trim_space(token)
	if len(t) == 0 do return "Reset link is required."
	hash := hash_invite_token(t)
	now := now_unix()
	stmt := db_prepare("SELECT user_id, used_at, expires_at FROM account_tokens WHERE token_hash = ?1 AND kind = 'password_reset'")
	if stmt == nil do return "Database error."
	stmt_bind_text(stmt, 1, hash)
	if sqlite3_step(stmt) != SQLITE_ROW {
		_ = sqlite3_finalize(stmt)
		return "This reset link is invalid or has expired."
	}
	user_id := sqlite3_column_int64(stmt, 0)
	used_at := sqlite3_column_int64(stmt, 1)
	expires_at := sqlite3_column_int64(stmt, 2)
	_ = sqlite3_finalize(stmt)
	if used_at > 0 || expires_at <= now do return "This reset link is invalid or has expired."
	if _, uok := find_user_by_id(user_id); !uok do return "This reset link is invalid or has expired."
	up := db_prepare("UPDATE users SET password_hash = ?1 WHERE id = ?2")
	if up == nil do return "Database error."
	stmt_bind_text(up, 1, make_password_record(new_password))
	_ = sqlite3_bind_int64(up, 2, user_id)
	step := sqlite3_step(up)
	_ = sqlite3_finalize(up)
	if step != SQLITE_DONE do return "Could not update password."
	revoke_user_sessions(user_id)
	mark := db_prepare("UPDATE account_tokens SET used_at = ?1 WHERE user_id = ?2 AND kind = 'password_reset' AND used_at = 0")
	if mark != nil {
		_ = sqlite3_bind_int64(mark, 1, now)
		_ = sqlite3_bind_int64(mark, 2, user_id)
		_ = sqlite3_step(mark)
		_ = sqlite3_finalize(mark)
	}
	record_audit(user_id, "password_reset", "user", user_id, "email link")
	return ""
}

send_email_verification :: proc(user_id: i64, email: string, request_origin := "") -> (link: string, err: string) {
	addr := strings.to_lower(strings.trim_space(email), context.allocator)
	if len(addr) == 0 || !valid_email(addr) do return "", "Enter a valid email address."
	token, terr := create_account_token(user_id, TOKEN_KIND_EMAIL_VERIFY, addr, EMAIL_VERIFY_TTL_SECONDS)
	if len(terr) > 0 do return "", terr
	link = build_verify_link(token, request_origin)
	subject := fmt.aprintf("Verify your email for %s", site_name())
	body := email_verify_body(link)
	if eerr := enqueue_account_mail(TOKEN_KIND_EMAIL_VERIFY, addr, subject, body, link); len(eerr) > 0 do return link, eerr
	return link, ""
}

update_user_email :: proc(user_id: i64, email: string, request_origin := "") -> string {
	if user_id <= 0 do return "Not signed in."
	user, ok := find_user_by_id(user_id)
	if !ok do return "Account not found."
	addr := strings.to_lower(strings.trim_space(email), context.allocator)
	if len(addr) > 0 && !valid_email(addr) do return "Enter a valid email address."
	if len(addr) > 0 && email_in_use(addr, user_id) do return "That email address is already in use."
	if addr == strings.to_lower(user.email, context.allocator) do return ""
	up := db_prepare("UPDATE users SET email = ?1, email_verified = 0 WHERE id = ?2")
	if up == nil do return "Database error."
	stmt_bind_text(up, 1, addr)
	_ = sqlite3_bind_int64(up, 2, user_id)
	step := sqlite3_step(up)
	_ = sqlite3_finalize(up)
	if step != SQLITE_DONE do return "Could not update email address."
	now := now_unix()
	mark := db_prepare("UPDATE account_tokens SET used_at = ?1 WHERE user_id = ?2 AND kind = 'email_verify' AND used_at = 0")
	if mark != nil {
		_ = sqlite3_bind_int64(mark, 1, now)
		_ = sqlite3_bind_int64(mark, 2, user_id)
		_ = sqlite3_step(mark)
		_ = sqlite3_finalize(mark)
	}
	if len(user.email) > 0 do cancel_outbox_for_kind_email(TOKEN_KIND_EMAIL_VERIFY, user.email)
	if len(addr) > 0 do cancel_outbox_for_kind_email(TOKEN_KIND_EMAIL_VERIFY, addr)
	record_audit(user_id, "email_change", "user", user_id, addr)
	if len(addr) > 0 {
		_, err := send_email_verification(user_id, addr, request_origin)
		if len(err) > 0 do return err
	}
	return ""
}

resend_verification_email :: proc(user_id: i64, request_origin := "") -> string {
	user, ok := find_user_by_id(user_id)
	if !ok do return "Account not found."
	if len(user.email) == 0 do return "Add an email address first."
	if user.email_verified do return "This email address is already verified."
	_, err := send_email_verification(user.id, user.email, request_origin)
	if len(err) > 0 do return err
	record_audit(user_id, "email_verification_request", "user", user_id, user.email)
	return ""
}

verify_email_token :: proc(token: string) -> (ok: bool, message, username: string) {
	t := strings.trim_space(token)
	if len(t) == 0 do return false, "Verification link is required.", ""
	hash := hash_invite_token(t)
	now := now_unix()
	stmt := db_prepare("SELECT user_id, email, used_at, expires_at FROM account_tokens WHERE token_hash = ?1 AND kind = 'email_verify'")
	if stmt == nil do return false, "Database error.", ""
	defer _ = sqlite3_finalize(stmt)
	stmt_bind_text(stmt, 1, hash)
	if sqlite3_step(stmt) != SQLITE_ROW do return false, "This verification link is invalid or has expired.", ""
	user_id := sqlite3_column_int64(stmt, 0)
	email := stmt_col_text(stmt, 1)
	used_at := sqlite3_column_int64(stmt, 2)
	expires_at := sqlite3_column_int64(stmt, 3)
	if used_at > 0 || expires_at <= now do return false, "This verification link is invalid or has expired.", ""
	user, uok := find_user_by_id(user_id)
	if !uok || !strings.equal_fold(user.email, email) do return false, "This verification link is invalid or has expired.", ""
	up := db_prepare("UPDATE users SET email_verified = 1 WHERE id = ?1 AND email = ?2")
	if up == nil do return false, "Database error.", ""
	_ = sqlite3_bind_int64(up, 1, user_id)
	stmt_bind_text(up, 2, email)
	step := sqlite3_step(up)
	_ = sqlite3_finalize(up)
	if step != SQLITE_DONE do return false, "Could not verify email address.", ""
	mark := db_prepare("UPDATE account_tokens SET used_at = ?1 WHERE user_id = ?2 AND kind = 'email_verify' AND used_at = 0")
	if mark != nil {
		_ = sqlite3_bind_int64(mark, 1, now)
		_ = sqlite3_bind_int64(mark, 2, user_id)
		_ = sqlite3_step(mark)
		_ = sqlite3_finalize(mark)
	}
	record_audit(user_id, "email_verify", "user", user_id, email)
	return true, "Your email address is verified.", user.username
}

attach_invited_email :: proc(user_id: i64, email: string) -> string {
	if user_id <= 0 do return "Account not found."
	addr := strings.to_lower(strings.trim_space(email), context.allocator)
	if len(addr) == 0 do return ""
	if !valid_email(addr) do return "Invite has no valid email address."
	if email_in_use(addr, user_id) do return "That email address is already in use."
	up := db_prepare("UPDATE users SET email = ?1, email_verified = 1 WHERE id = ?2")
	if up == nil do return "Database error."
	stmt_bind_text(up, 1, addr)
	_ = sqlite3_bind_int64(up, 2, user_id)
	step := sqlite3_step(up)
	_ = sqlite3_finalize(up)
	if step != SQLITE_DONE do return "Could not record invite email address."
	now := now_unix()
	mark := db_prepare("UPDATE account_tokens SET used_at = ?1 WHERE user_id = ?2 AND kind = 'email_verify' AND used_at = 0")
	if mark != nil {
		_ = sqlite3_bind_int64(mark, 1, now)
		_ = sqlite3_bind_int64(mark, 2, user_id)
		_ = sqlite3_step(mark)
		_ = sqlite3_finalize(mark)
	}
	cancel_outbox_for_kind_email(TOKEN_KIND_EMAIL_VERIFY, addr)
	record_audit(user_id, "email_verify", "user", user_id, addr)
	return ""
}

notification_pref_allows :: proc(kind: string, prefs: Notification_Prefs) -> bool {
	switch kind {
	case "comment": return prefs.comments
	case "reply": return prefs.replies
	case "mention": return prefs.mentions
	case "editorial": return prefs.editorial
	}
	return false
}

enqueue_notification_email :: proc(recipient_id, actor_id: i64, kind: string, story_id, comment_id: i64, detail: string) -> string {
	if recipient_id <= 0 || actor_id <= 0 || recipient_id == actor_id do return ""
	recipient, rok := find_user_by_id(recipient_id)
	if !rok || len(recipient.email) == 0 || !recipient.email_verified do return ""
	prefs := notification_prefs(recipient_id)
	if !notification_pref_allows(kind, prefs) do return ""
	actor_name := "Someone"
	if actor, aok := find_user_by_id(actor_id); aok && len(strings.trim_space(actor.display_name)) > 0 do actor_name = strings.trim_space(actor.display_name)
	title := "Untitled story"
	if st, sok := get_story(story_id); sok && len(strings.trim_space(st.title)) > 0 do title = strings.trim_space(st.title)
	snippet := strings.trim_space(detail)
	if len(snippet) == 0 && comment_id > 0 {
		cstmt := db_prepare("SELECT body FROM comments WHERE id = ?1")
		if cstmt != nil {
			_ = sqlite3_bind_int64(cstmt, 1, comment_id)
			if sqlite3_step(cstmt) == SQLITE_ROW do snippet = strings.trim_space(stmt_col_text(cstmt, 0))
			_ = sqlite3_finalize(cstmt)
		}
	}
	if len(snippet) > 0 do snippet = excerpt(snippet, 240)
	base := invite_public_base("")
	link := fmt.aprintf("%s/story/%d", base, story_id)
	if comment_id > 0 do link = fmt.aprintf("%s#comment-%d", link, comment_id)
	subject := ""
	prefix := ""
	switch kind {
	case "comment":
		subject = fmt.aprintf("New response on \"%s\"", title)
		prefix = fmt.aprintf("%s responded to \"%s\".", actor_name, title)
	case "reply":
		subject = fmt.aprintf("%s replied to your response on \"%s\"", actor_name, title)
		prefix = fmt.aprintf("%s replied to your response on \"%s\".", actor_name, title)
	case "mention":
		subject = fmt.aprintf("%s mentioned you on \"%s\"", actor_name, title)
		prefix = fmt.aprintf("%s mentioned you on \"%s\".", actor_name, title)
	case "editorial":
		subject = fmt.aprintf("Editorial update for \"%s\"", title)
		if len(snippet) > 0 {
			prefix = fmt.aprintf("%s: %s", actor_name, snippet)
		} else {
			prefix = fmt.aprintf("%s sent an editorial update.", actor_name)
		}
	case:
		return ""
	}
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "Hello,\n\n")
	strings.write_string(&b, prefix)
	strings.write_string(&b, "\n\n")
	if len(snippet) > 0 && kind != "editorial" {
		strings.write_string(&b, "\"")
		strings.write_string(&b, snippet)
		strings.write_string(&b, "\"\n\n")
	}
	strings.write_string(&b, "View: ")
	strings.write_string(&b, link)
	strings.write_string(&b, "\n\nYou can change which emails you receive in Account settings.\n")
	return enqueue_account_mail("notification", recipient.email, subject, strings.to_string(b), link)
}

email_settings :: proc() -> Email_Settings {
	host, port, user, password, from_addr, tls := smtp_stored_config()
	if len(port) == 0 do port = "587"
	label := "STARTTLS"
	if tls == "ssl" do label = "SMTPS (implicit TLS)"
	else if tls == "none" do label = "None (plain SMTP)"
	return Email_Settings{
		host = host,
		port = port,
		user = user,
		from = from_addr,
		tls_mode = tls,
		tls_label = label,
		has_password = len(password) > 0,
		configured = smtp_configured(),
		summary = smtp_summary(),
	}
}

update_email_settings :: proc(actor_id: i64, host, port, user, password, from_addr, tls_mode: string) -> string {
	actor, ok := find_user_by_id(actor_id)
	if !ok || !is_admin_role(actor.role) do return "Only admins can change email settings."
	h := strings.trim_space(host)
	if len(h) > 200 do return "SMTP host is too long (max 200 characters)."
	p := strings.trim_space(port)
	if len(p) > 0 {
		v, vok := parse_i64(p)
		if !vok || v < 1 || v > 65535 do return "SMTP port must be between 1 and 65535."
	}
	f := strings.trim_space(from_addr)
	if len(f) > 200 do return "From address is too long (max 200 characters)."
	if len(f) > 0 && !valid_email(f) do return "From address must be a valid email address."
	tls := normalize_smtp_tls(tls_mode)
	all_ok := true
	all_ok = setting_put("smtp_host", h) && all_ok
	all_ok = setting_put("smtp_port", p) && all_ok
	all_ok = setting_put("smtp_user", strings.trim_space(user)) && all_ok
	if len(password) > 0 do all_ok = setting_put("smtp_password", password) && all_ok
	all_ok = setting_put("smtp_from", f) && all_ok
	all_ok = setting_put("smtp_tls", tls) && all_ok
	if !all_ok do return "Could not write runtime configuration."
	record_audit(actor_id, "settings_update", "settings", 0, "email")
	return ""
}

g_outbox_mutex: sync.Mutex
g_email_worker_mutex: sync.Mutex
g_email_worker_started: bool

email_worker_thread :: proc(_: ^thread.Thread) {
	for {
		time.sleep(2 * time.Second)
		process_email_outbox(10)
	}
}

start_email_worker :: proc() {
	sync.mutex_lock(&g_email_worker_mutex)
	defer sync.mutex_unlock(&g_email_worker_mutex)
	if g_email_worker_started do return
	g_email_worker_started = true
	t := thread.create(email_worker_thread, name = "muninn-email")
	if t != nil do thread.start(t)
}

drain_email_outbox :: proc() {
	if !smtp_configured() do process_email_outbox(10)
}

process_email_outbox :: proc(limit := 10) {
	if !db_ensure() do return
	sync.mutex_lock(&g_outbox_mutex)
	defer sync.mutex_unlock(&g_outbox_mutex)
	now := now_unix()
	rows := make([dynamic]Invite_Outbox_Row, 0, 8)
	defer delete(rows)
	stmt := db_prepare("SELECT id, invite_id, to_email, subject, body, invite_url, attempts FROM email_outbox WHERE (status = 'queued' OR status = 'failed') AND attempts < ?1 AND (next_attempt_at = 0 OR next_attempt_at <= ?2) ORDER BY id ASC LIMIT ?3")
	if stmt == nil do return
	_ = sqlite3_bind_int64(stmt, 1, i64(OUTBOX_MAX_ATTEMPTS))
	_ = sqlite3_bind_int64(stmt, 2, now)
	_ = sqlite3_bind_int64(stmt, 3, i64(limit))
	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&rows, Invite_Outbox_Row{
			id = sqlite3_column_int64(stmt, 0),
			invite_id = sqlite3_column_int64(stmt, 1),
			to_email = stmt_col_text(stmt, 2),
			subject = stmt_col_text(stmt, 3),
			body = stmt_col_text(stmt, 4),
			invite_url = stmt_col_text(stmt, 5),
			attempts = int(sqlite3_column_int64(stmt, 6)),
		})
	}
	_ = sqlite3_finalize(stmt)
	if len(rows) == 0 do return
	local := !smtp_configured()
	for row in rows {
		ok := false
		err_text := ""
		if local {
			ok = true
		} else {
			ok, err_text = smtp_send(row.to_email, row.subject, row.body)
		}
		if ok {
			up := db_prepare("UPDATE email_outbox SET status = 'sent', attempts = attempts + 1, sent_at = ?1, next_attempt_at = 0, last_error = '' WHERE id = ?2")
			if up != nil {
				_ = sqlite3_bind_int64(up, 1, now)
				_ = sqlite3_bind_int64(up, 2, row.id)
				_ = sqlite3_step(up)
				_ = sqlite3_finalize(up)
			}
			if row.invite_id > 0 {
				iv := db_prepare("UPDATE invites SET send_status = 'sent', send_error = '' WHERE id = ?1")
				if iv != nil {
					_ = sqlite3_bind_int64(iv, 1, row.invite_id)
					_ = sqlite3_step(iv)
					_ = sqlite3_finalize(iv)
				}
			}
		} else {
			attempts := row.attempts + 1
			next_at := i64(0)
			if attempts < OUTBOX_MAX_ATTEMPTS {
				delay := i64(30) * (i64(1) << u64(attempts - 1))
				if delay > 3600 do delay = 3600
				next_at = now + delay
			}
			up := db_prepare("UPDATE email_outbox SET status = 'failed', attempts = ?1, next_attempt_at = ?2, last_error = ?3 WHERE id = ?4")
			if up != nil {
				_ = sqlite3_bind_int64(up, 1, i64(attempts))
				_ = sqlite3_bind_int64(up, 2, next_at)
				stmt_bind_text(up, 3, err_text)
				_ = sqlite3_bind_int64(up, 4, row.id)
				_ = sqlite3_step(up)
				_ = sqlite3_finalize(up)
			}
			if row.invite_id > 0 {
				iv := db_prepare("UPDATE invites SET send_status = 'failed', send_error = ?1 WHERE id = ?2")
				if iv != nil {
					stmt_bind_text(iv, 1, err_text)
					_ = sqlite3_bind_int64(iv, 2, row.invite_id)
					_ = sqlite3_step(iv)
					_ = sqlite3_finalize(iv)
				}
			}
		}
	}
}
