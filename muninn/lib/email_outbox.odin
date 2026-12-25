#+build !js
package app

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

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
