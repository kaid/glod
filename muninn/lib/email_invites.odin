#+build !js
package app

import "core:crypto"
import "core:fmt"
import "core:strings"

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
