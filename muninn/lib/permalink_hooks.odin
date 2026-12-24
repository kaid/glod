#+build !js
package app

import ext "../ext"

permalink_url_for :: proc(target_type: string, target_id: i64, slug, default_url: string) -> string {
	return ext.permalink_url(target_type, target_id, slug, default_url)
}

legacy_verify_password :: proc(record, password: string) -> (bool, string) {
	return ext.verify_legacy_password(record, password)
}
