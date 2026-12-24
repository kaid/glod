#+build !js
package app

import "base:runtime"
import "core:c"
import "core:crypto/hash"
import "core:crypto/hmac"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import curl "vendor:curl"

// Storage backend abstraction: filesystem or S3-compatible object storage.
// Object names are always the public /uploads/<name> filename; S3 uses
// path-style requests against MUNINN_S3_ENDPOINT/<bucket>/<prefix><name>.

Storage_Object :: struct {
	name:        string,
	size:        i64,
	modified_at: i64,
}

s3_key :: proc(name: string) -> string {
	_, _, _, _, _, prefix, _ := s3_config()
	p := prefix
	if len(p) > 0 && p[len(p) - 1] != '/' do p = strings.concatenate([]string{p, "/"}, context.allocator)
	return strings.concatenate([]string{p, name}, context.allocator)
}

s3_strip_prefix :: proc(key: string) -> string {
	_, _, _, _, _, prefix, _ := s3_config()
	p := prefix
	if len(p) > 0 && p[len(p) - 1] != '/' do p = strings.concatenate([]string{p, "/"}, context.allocator)
	if len(p) > 0 && strings.has_prefix(key, p) do return key[len(p):]
	return key
}

sha256_hex :: proc(data: []u8) -> string {
	digest := hash.hash_bytes(.SHA256, data, context.allocator)
	defer delete(digest)
	return hex_encode(digest)
}

hmac_sha256_bytes :: proc(key, data: []u8) -> []u8 {
	out := make([]u8, 32)
	hmac.sum(.SHA256, out, data, key)
	return out
}

hmac_sha256_hex :: proc(key, data: []u8) -> string {
	out := hmac_sha256_bytes(key, data)
	defer delete(out)
	return hex_encode(out)
}

host_from_url :: proc(url: string) -> string {
	i := strings.index(url, "://")
	start := i >= 0 ? i + 3 : 0
	rest := url[start:]
	if slash := strings.index_byte(rest, '/'); slash >= 0 do return rest[:slash]
	return rest
}

S3_Config :: struct {
	endpoint:   string,
	bucket:     string,
	region:     string,
	access_key: string,
	secret_key: string,
	prefix:     string,
	public_base: string,
}

s3_current :: proc() -> S3_Config {
	e, b, r, a, s, p, pb := s3_config()
	return S3_Config{endpoint = strings.trim_right(e, "/"), bucket = b, region = len(r) > 0 ? r : "us-east-1", access_key = a, secret_key = s, prefix = p, public_base = pb}
}

// Public URL for a stored upload object. When S3/R2 is active and a public
// base is configured, media is served directly from the object storage/CDN
// origin instead of proxying through the Muninn binary.
upload_public_url :: proc(name: string) -> string {
	if strings.equal_fold(storage_backend(), "s3") {
		base := strings.trim_right(strings.trim_space(s3_current().public_base), "/")
		if len(base) > 0 {
			return fmt.aprintf("%s/%s", base, name)
		}
	}
	return strings.concatenate([]string{"/uploads/", name}, context.allocator)
}

// Resolve either a legacy /uploads/<name> URL or a configured public-base URL
// back to the stored object filename.
upload_url_name :: proc(url: string) -> (string, bool) {
	base := strings.trim_right(strings.trim_space(s3_current().public_base), "/")
	if len(base) > 0 && strings.has_prefix(url, base) && len(url) > len(base) && url[len(base)] == '/' {
		name := url[len(base) + 1:]
		if valid_upload_name(name) do return name, true
	}
	if strings.has_prefix(url, "/uploads/") {
		name := url[len("/uploads/"):]
		if valid_upload_name(name) do return name, true
	}
	return "", false
}

Curl_Buf :: struct {
	data: [dynamic]u8,
}

curl_write_cb :: proc "c" (ptr: [^]byte, size, nmemb: c.size_t, user: rawptr) -> c.size_t {
	context = runtime.default_context()
	n := int(size * nmemb)
	b := cast(^Curl_Buf)user
	for i in 0..<n do append(&b.data, ptr[i])
	return size * nmemb
}

curl_request :: proc(method, url: string, headers: []string, body: []u8) -> (status: int, response: []u8, ok: bool) {
	h := curl.easy_init()
	if h == nil do return 0, nil, false
	defer curl.easy_cleanup(h)
	buf: Curl_Buf
	defer delete(buf.data)
	c_url := strings.clone_to_cstring(url, context.allocator)
	defer delete(c_url)
	c_method := strings.clone_to_cstring(method, context.allocator)
	defer delete(c_method)
	_ = curl.easy_setopt(h, .URL, c_url)
	_ = curl.easy_setopt(h, .CUSTOMREQUEST, c_method)
	_ = curl.easy_setopt(h, .TIMEOUT, c.long(20))
	_ = curl.easy_setopt(h, .NOSIGNAL, c.long(1))
	_ = curl.easy_setopt(h, .WRITEFUNCTION, curl.write_callback(curl_write_cb))
	_ = curl.easy_setopt(h, .WRITEDATA, &buf)
	if len(body) > 0 {
		_ = curl.easy_setopt(h, .POSTFIELDS, raw_data(body))
		_ = curl.easy_setopt(h, .POSTFIELDSIZE, c.long(len(body)))
	}
	list: ^curl.slist
	defer if list != nil do curl.slist_free_all(list)
	for hdr in headers {
		ch := strings.clone_to_cstring(hdr, context.allocator)
		list = curl.slist_append(list, ch)
		delete(ch, context.allocator)
	}
	if list != nil do _ = curl.easy_setopt(h, .HTTPHEADER, list)
	rc := curl.easy_perform(h)
	if rc != .E_OK do return 0, nil, false
	code: c.long
	curl.easy_getinfo(h, .RESPONSE_CODE, &code)
	status = int(code)
	out := make([]u8, len(buf.data))
	copy(out, buf.data[:])
	return status, out, true
}

s3_signed_request :: proc(method, key, canonical_query: string, body: []u8, content_type := "") -> (status: int, response: []u8, ok: bool) {
	cfg := s3_current()
	if len(cfg.endpoint) == 0 || len(cfg.bucket) == 0 do return 0, nil, false
	host := host_from_url(cfg.endpoint)
	now := time.now()
	dt, dok := time.time_to_datetime(now)
	if !dok do return 0, nil, false
	amz_date := fmt.aprintf("%04d%02d%02dT%02d%02d%02dZ", int(dt.year), int(dt.month), int(dt.day), int(dt.hour), int(dt.minute), int(dt.second))
	date_short := amz_date[:8]
	payload_hash := sha256_hex(body)
	resource := len(key) > 0 ? strings.concatenate([]string{"/", cfg.bucket, "/", key}, context.allocator) : strings.concatenate([]string{"/", cfg.bucket}, context.allocator)
	canonical_headers := strings.concatenate([]string{"host:", host, "\n", "x-amz-content-sha256:", payload_hash, "\n", "x-amz-date:", amz_date, "\n"}, context.allocator)
	signed_headers := "host;x-amz-content-sha256;x-amz-date"
	if len(content_type) > 0 {
		canonical_headers = strings.concatenate([]string{"content-type:", content_type, "\n", canonical_headers}, context.allocator)
		signed_headers = "content-type;host;x-amz-content-sha256;x-amz-date"
	}
	canonical_request := strings.concatenate([]string{method, "\n", resource, "\n", canonical_query, "\n", canonical_headers, "\n", signed_headers, "\n", payload_hash}, context.allocator)
	scope := strings.concatenate([]string{date_short, "/", cfg.region, "/s3/aws4_request"}, context.allocator)
	canonical_hash := sha256_hex(transmute([]u8)canonical_request)
	string_to_sign := strings.concatenate([]string{"AWS4-HMAC-SHA256\n", amz_date, "\n", scope, "\n", canonical_hash}, context.allocator)
	secret_key := strings.concatenate([]string{"AWS4", cfg.secret_key}, context.allocator)
	k_date := hmac_sha256_bytes(transmute([]u8)secret_key, transmute([]u8)date_short)
	k_region := hmac_sha256_bytes(k_date, transmute([]u8)cfg.region)
	s3_label := "s3"
	aws4_label := "aws4_request"
	k_service := hmac_sha256_bytes(k_region, transmute([]u8)s3_label)
	k_signing := hmac_sha256_bytes(k_service, transmute([]u8)aws4_label)
	signature := hmac_sha256_hex(k_signing, transmute([]u8)string_to_sign)
	auth := strings.concatenate([]string{"AWS4-HMAC-SHA256 Credential=", cfg.access_key, "/", scope, ", SignedHeaders=", signed_headers, ", Signature=", signature}, context.allocator)
	url := strings.concatenate([]string{cfg.endpoint, resource}, context.allocator)
	if len(canonical_query) > 0 do url = strings.concatenate([]string{url, "?", canonical_query}, context.allocator)
	headers := make([dynamic]string, 0, 4)
	append(&headers, strings.concatenate([]string{"Authorization: ", auth}, context.allocator))
	append(&headers, strings.concatenate([]string{"x-amz-date: ", amz_date}, context.allocator))
	append(&headers, strings.concatenate([]string{"x-amz-content-sha256: ", payload_hash}, context.allocator))
	if len(content_type) > 0 do append(&headers, strings.concatenate([]string{"Content-Type: ", content_type}, context.allocator))
	return curl_request(method, url, headers[:], body)
}

s3_list_objects :: proc() -> (out: []Storage_Object, ok: bool) {
	cfg := s3_current()
	prefix := cfg.prefix
	if len(prefix) > 0 && prefix[len(prefix) - 1] != '/' do prefix = strings.concatenate([]string{prefix, "/"}, context.allocator)
	query := strings.concatenate([]string{"list-type=2&max-keys=1000&prefix=", url_encode(prefix)}, context.allocator)
	status, response, okreq := s3_signed_request("GET", "", query, nil)
	if !okreq || (status != 200 && status != 204) do return nil, false
	res := make([dynamic]Storage_Object, 0, 16)
	text := string(response)
	pos := 0
	for {
		kopen := strings.index(text[pos:], "<Key>")
		if kopen < 0 do break
		kstart := pos + kopen + 5
		kclose := strings.index(text[kstart:], "</Key>")
		if kclose < 0 do break
		key := text[kstart:kstart + kclose]
		name := s3_strip_prefix(key)
		size := i64(0)
		after := kstart + kclose
		if close_contents := strings.index(text[after:], "</Contents>"); close_contents >= 0 {
			chunk := text[after:after + close_contents]
			if szopen := strings.index(chunk, "<Size>"); szopen >= 0 {
				sztext := chunk[szopen + 6:]
				if szclose := strings.index(sztext, "</Size>"); szclose >= 0 {
					for ch in sztext[:szclose] {
						if ch >= '0' && ch <= '9' do size = size * 10 + i64(ch - '0')
					}
				}
			}
		}
		if valid_upload_name(name) do append(&res, Storage_Object{name = strings.clone(name, context.allocator), size = size, modified_at = 0})
		pos = kstart + kclose
	}
	return res[:], true
}

s3_object_exists :: proc(name: string) -> bool {
	status, _, ok := s3_signed_request("GET", s3_key(name), "", nil)
	return ok && status == 200
}

s3_read :: proc(name: string) -> ([]u8, bool) {
	status, response, ok := s3_signed_request("GET", s3_key(name), "", nil)
	if !ok || status != 200 do return nil, false
	out := make([]u8, len(response))
	copy(out, response)
	return out, true
}

s3_write :: proc(name: string, data: []u8) -> bool {
	status, _, ok := s3_signed_request("PUT", s3_key(name), "", data, upload_content_type_for_name(name))
	return ok && (status == 200 || status == 204)
}

s3_delete :: proc(name: string) -> bool {
	status, _, ok := s3_signed_request("DELETE", s3_key(name), "", nil)
	return ok && (status == 200 || status == 204 || status == 404)
}

// ---------------------------------------------------------------------------
// Public storage API
// ---------------------------------------------------------------------------

storage_list :: proc() -> []Storage_Object {
	if strings.equal_fold(storage_backend(), "s3") {
		objs, ok := s3_list_objects()
		if ok do return objs
		return nil
	}
	out := make([dynamic]Storage_Object, 0, 16)
	dir := uploads_dir()
	if !os.exists(dir) do return out[:]
	entries, derr := os.read_all_directory_by_path(dir, context.allocator)
	if derr != nil do return out[:]
	defer os.file_info_slice_delete(entries, context.allocator)
	for e in entries {
		if e.type == .Directory do continue
		if !valid_upload_name(e.name) do continue
		append(&out, Storage_Object{
			name = strings.clone(e.name, context.allocator),
			size = i64(e.size),
			modified_at = time.time_to_unix(e.modification_time),
		})
	}
	return out[:]
}

storage_exists :: proc(name: string) -> bool {
	if strings.equal_fold(storage_backend(), "s3") do return s3_object_exists(name)
	return os.exists(upload_join(uploads_dir(), name))
}

storage_read :: proc(name: string) -> ([]u8, bool) {
	if strings.equal_fold(storage_backend(), "s3") do return s3_read(name)
	path := upload_join(uploads_dir(), name)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil do return nil, false
	return data, true
}

storage_write :: proc(name: string, data: []u8) -> bool {
	if strings.equal_fold(storage_backend(), "s3") do return s3_write(name, data)
	dir := uploads_dir()
	if !os.exists(dir) {
		if mk := os.make_directory_all(dir); mk != nil do return false
	}
	path := upload_join(dir, name)
	werr := os.write_entire_file(path, data)
	if werr != nil do return false
	return true
}

storage_delete :: proc(name: string) -> bool {
	if strings.equal_fold(storage_backend(), "s3") do return s3_delete(name)
	path := upload_join(uploads_dir(), name)
	if !os.exists(path) do return false
	rerr := os.remove(path)
	if rerr != nil do return false
	return true
}

storage_test_current :: proc() -> string {
	if strings.equal_fold(storage_backend(), "s3") {
		cfg := s3_current()
		if len(cfg.endpoint) == 0 || len(cfg.bucket) == 0 || len(cfg.access_key) == 0 || len(cfg.secret_key) == 0 {
			return "S3 endpoint, bucket, access key, and secret key are required."
		}
		_, ok := s3_list_objects()
		if !ok do return "Could not connect to S3-compatible storage (check endpoint, bucket, and credentials)."
		return ""
	}
	dir := uploads_dir()
	if !os.exists(dir) {
		if mk := os.make_directory_all(dir); mk != nil do return "Could not create uploads directory."
	}
	probe := upload_join(dir, ".muninn_storage_test")
	if err := os.write_entire_file(probe, []u8{'o', 'k'}); err != nil do return "Uploads directory is not writable."
	data, rerr := os.read_entire_file(probe, context.allocator)
	_ = os.remove(probe)
	if rerr != nil || len(data) != 2 || data[0] != 'o' do return "Uploads directory read test failed."
	return ""
}
