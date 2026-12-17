package tests

import "core:strings"
import "core:testing"
import "core:bytes"
import minify "../compiler/minify"

@(test)
test_minify_css :: proc(t: ^testing.T) {
	src := "/* banner */\n.a {\n  color: red;\n  margin: 0 auto;\n}\n\n.b , .c > .d {\n  padding : 0 ;\n}\n"
	out := minify.css(src)
	testing.expect_value(t, out, ".a{color:red;margin:0 auto}.b,.c>.d{padding:0}")
	// Calc expressions keep their mandatory spaces.
	calc := minify.css(".x { width: calc(100% - 2rem); }")
	testing.expect(t, strings.contains(calc, "calc(100% - 2rem)"))
}

@(test)
test_minify_js :: proc(t: ^testing.T) {
	src := "// leading comment\nfunction add(a, b) {\n  /* inner */\n  return a + b; // trailing\n}\n\nconst s = \"// not a comment  two  spaces\";\nconst t = `keep\n  template   as-is`;\nconst r = /a  b/g;\nconst diff = (x) => x - -1;\n"
	out := minify.js(src)
	testing.expect(t, !strings.contains(out, "leading comment"))
	testing.expect(t, strings.contains(out, "\"// not a comment  two  spaces\""))
	testing.expect(t, strings.contains(out, "`keep\n  template   as-is`"))
	testing.expect(t, strings.contains(out, "/a  b/g"))
	testing.expect(t, strings.contains(out, "x- -1"))
	// Regex literals after keywords and with escaped slashes must survive.
	keyword := "var f = files.find(function (x) { return /^image\\//i.test(x.type); });\n"
	kw_out := minify.js(keyword)
	kw_want := "var f=files.find(function(x){return /^image\\//i.test(x.type);});"
	testing.expectf(t, kw_out == kw_want, "got <%q> want <%q>", kw_out, kw_want)
	// Regex literals with quotes/classes must survive untouched.
	regex := "const q = /['\"]+/g; const s = 'a b';\n"
	regex_out := minify.js(regex)
	testing.expect_value(t, regex_out, "const q=/['\"]+/g;const s='a b';")
	testing.expectf(t, strings.contains(out, "function add(a,b){"), "unexpected output: %s", out)
	testing.expect(t, len(out) < len(src))
	// Newlines are preserved for ASI safety.
	testing.expect(t, strings.contains(out, "\n"))
}

@(test)
test_minify_svg :: proc(t: ^testing.T) {
	src := "<svg  xmlns=\"http://www.w3.org/2000/svg\">\n  <!-- icon -->\n  <symbol id=\"x\" viewBox=\"0 0 24 24\">\n    <path d=\"M0 0h24v24H0z\" />\n  </symbol>\n</svg>\n"
	out := minify.svg(src)
	testing.expect(t, !strings.contains(out, "<!--"))
	testing.expect(t, strings.contains(out, "<symbol id=\"x\" viewBox=\"0 0 24 24\">"))
	testing.expect(t, len(out) < len(src))
}

@(test)
test_minify_wasm_strips_custom_sections :: proc(t: ^testing.T) {
	// Minimal wasm module: magic + empty type section + custom "name" section.
	module := []u8{
		0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00,
		0x01, 0x01, 0x00, // type section, empty
		0x00, 0x09, 0x04, 'n', 'a', 'm', 'e', 0x01, 0x02, 0x01, 0x00, // custom section
		0x03, 0x01, 0x00, // function section, empty
	}
	out := minify.wasm_bytes(module)
	testing.expect_value(t, len(out), 8 + 3 + 3)
	testing.expect(t, bytes.equal(out, []u8{
		0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00,
		0x01, 0x01, 0x00,
		0x03, 0x01, 0x00,
	}))
	// Non-wasm input is passed through untouched.
	plain := []u8{'h', 'i'}
	testing.expect(t, bytes.equal(minify.wasm_bytes(plain), plain))
}

@(test)
test_minify_png_and_jpeg :: proc(t: ^testing.T) {
	png := [dynamic]u8{}
	append(&png, ..[]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A})
	append_chunk :: proc(dst: ^[dynamic]u8, kind: string, payload: []u8) {
		size := len(payload)
		append(dst, u8(size >> 24), u8(size >> 16), u8(size >> 8), u8(size))
		append(dst, ..transmute([]u8)kind)
		append(dst, ..payload)
		append(dst, 0, 0, 0, 0) // CRC placeholder (not validated here)
	}
	append_chunk(&png, "IHDR", []u8{0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0})
	append_chunk(&png, "tEXt", []u8{'t', 'i', 't', 'l', 'e', 0, 'h', 'i'})
	append_chunk(&png, "IDAT", []u8{1, 2, 3})
	append_chunk(&png, "IEND", []u8{})
	out := minify.png_bytes(png[:])
	testing.expect(t, len(out) < len(png[:]))
	out_text := string(out)
	testing.expect(t, !strings.contains(out_text, "tEXt"))
	testing.expect(t, strings.contains(out_text, "IDAT"))
	testing.expect(t, strings.contains(out_text, "IEND"))

	jpeg := [dynamic]u8{}
	append(&jpeg, 0xFF, 0xD8)
	append(&jpeg, 0xFF, 0xE1, 0x00, 0x08, 'E', 'x', 'i', 'f', 0, 0) // APP1 EXIF payload
	append(&jpeg, 0xFF, 0xFE, 0x00, 0x04, 'h', 'i')                  // COM
	append(&jpeg, 0xFF, 0xDA, 0x00, 0x04, 1, 2)                      // SOS
	append(&jpeg, 0x11, 0x22)
	append(&jpeg, 0xFF, 0xD9)
	jout := minify.jpeg_bytes(jpeg[:])
	testing.expect(t, len(jout) < len(jpeg[:]))
	testing.expect(t, jout[0] == 0xFF && jout[1] == 0xD8 && jout[len(jout) - 2] == 0xFF && jout[len(jout) - 1] == 0xD9)
	testing.expect(t, !strings.contains(string(jout), "Exif"))
}

@(test)
test_minify_asset_dispatch :: proc(t: ^testing.T) {
	js_src := "// c\nconst a = 1;\n"
	js_out := minify.asset("app.js", transmute([]u8)js_src)
	testing.expect(t, strings.contains(string(js_out), "const a=1"))
	css_src := ".a { color: red; }"
	css_out := minify.asset("app.css", transmute([]u8)css_src)
	testing.expect_value(t, string(css_out), ".a{color:red}")
	bin := []u8{0xDE, 0xAD}
	testing.expect(t, bytes.equal(minify.asset("font.woff2", bin), bin))
}
