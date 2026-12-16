package tests

import "core:strings"
import "core:testing"
import hg "../core"

@(test)
test_core_form_parse_and_get :: proc(t: ^testing.T) {
	body := transmute([]u8)string("email=ada%40huginn.dev&name=Ada+Lovelace&empty=&plus=1%2B2&noeq")
	fd := hg.parse_form(body)
	defer hg.form_destroy(&fd)
	defer delete(body)
	testing.expect_value(t, hg.form_get(&fd, "email"), "ada@huginn.dev")
	testing.expect_value(t, hg.form_get(&fd, "name"), "Ada Lovelace")
	testing.expect_value(t, hg.form_get(&fd, "empty"), "")
	testing.expect_value(t, hg.form_get(&fd, "plus"), "1+2")
	testing.expect_value(t, hg.form_get(&fd, "noeq"), "")
	testing.expect_value(t, hg.form_get(&fd, "missing"), "")
	testing.expect_value(t, len(fd.fields), 5)

	// Malformed percent escapes are preserved literally.
	raw := hg.url_decode("a%ZZb%2")
	defer delete(raw)
	expect_true(t, strings.contains(raw, "%ZZ"))
	expect_true(t, strings.contains(raw, "%2"))
}

@(test)
test_core_form_empty_body :: proc(t: ^testing.T) {
	fd := hg.parse_form(nil)
	defer hg.form_destroy(&fd)
	testing.expect_value(t, len(fd.fields), 0)
	testing.expect_value(t, hg.form_get(&fd, "x"), "")
}
