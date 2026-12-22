package tests

import "core:strings"
import "core:testing"
import hg "../core"

@(test)
test_core_form_parse_and_get :: proc(t: ^testing.T) {
	body := transmute([]u8)string("email=ada%40huginn.dev&name=Ada+Lovelace&empty=&plus=1%2B2&noeq")
	fd := hg.parse_form(body)
	defer hg.form_destroy(&fd)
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

@(test)
test_core_form_multipart_parse :: proc(t: ^testing.T) {
	boundary := "----HuginnBoundary123"
	png := []u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0xFF, 0x0D, 0x0A}
	b := strings.builder_make()
	strings.write_string(&b, "--")
	strings.write_string(&b, boundary)
	strings.write_string(&b, "\r\n")
	strings.write_string(&b, "Content-Disposition: form-data; name=\"title\"\r\n\r\n")
	strings.write_string(&b, "Hello multipart\r\n")
	strings.write_string(&b, "--")
	strings.write_string(&b, boundary)
	strings.write_string(&b, "\r\n")
	strings.write_string(&b, "Content-Disposition: form-data; name=\"file\"; filename=\"tiny.png\"\r\n")
	strings.write_string(&b, "Content-Type: image/png\r\n\r\n")
	for ch in png do strings.write_byte(&b, ch)
	strings.write_string(&b, "\r\n--")
	strings.write_string(&b, boundary)
	strings.write_string(&b, "--\r\n")
	raw := strings.to_string(b)
	ctype := strings.concatenate([]string{"multipart/form-data; boundary=", boundary}, context.allocator)
	defer delete(ctype)
	fd := hg.parse_form_content_type(transmute([]u8)raw, ctype)
	defer hg.form_destroy(&fd)
	testing.expect_value(t, hg.form_get(&fd, "title"), "Hello multipart")
	testing.expect_value(t, len(fd.fields), 1)
	file, ok := hg.form_file(&fd, "file")
	testing.expect(t, ok)
	testing.expect_value(t, file.filename, "tiny.png")
	testing.expect_value(t, file.content_type, "image/png")
	testing.expect_value(t, len(file.data), len(png))
	for i in 0..<len(png) do testing.expect_value(t, file.data[i], png[i])
	testing.expect_value(t, hg.form_get(&fd, "missing"), "")
}
