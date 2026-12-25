#+build !js
package app

import "core:fmt"
import "core:strings"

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
