// OpenSSL-backed TLS transport for the native server adapter.
// Uses memory BIOs so encrypt/decrypt fits into the existing nbio loop and
// sans-io HTTP connection state machine.
package server_native

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import "core:net"
import server ".."

SSL_CTX :: struct {}
SSL :: struct {}
BIO :: struct {}
BIO_METHOD :: struct {}
SSL_METHOD :: struct {}

foreign import libssl "system:ssl"
foreign import libcrypto "system:crypto"

@(default_calling_convention = "c")
foreign libssl {
	TLS_server_method :: proc() -> ^SSL_METHOD ---
	SSL_CTX_new :: proc(method: ^SSL_METHOD) -> ^SSL_CTX ---
	SSL_CTX_free :: proc(ctx: ^SSL_CTX) ---
	SSL_CTX_use_certificate_chain_file :: proc(ctx: ^SSL_CTX, file: cstring) -> c.int ---
	SSL_CTX_use_PrivateKey_file :: proc(ctx: ^SSL_CTX, file: cstring, file_type: c.int) -> c.int ---
	SSL_CTX_check_private_key :: proc(ctx: ^SSL_CTX) -> c.int ---
	SSL_CTX_ctrl :: proc(ctx: ^SSL_CTX, cmd: c.int, larg: c.long, parg: rawptr) -> c.long ---
	SSL_new :: proc(ctx: ^SSL_CTX) -> ^SSL ---
	SSL_free :: proc(ssl: ^SSL) ---
	SSL_set_accept_state :: proc(ssl: ^SSL) ---
	SSL_set_bio :: proc(ssl: ^SSL, rbio: ^BIO, wbio: ^BIO) ---
	SSL_do_handshake :: proc(ssl: ^SSL) -> c.int ---
	SSL_read :: proc(ssl: ^SSL, buf: rawptr, num: c.int) -> c.int ---
	SSL_write :: proc(ssl: ^SSL, buf: rawptr, num: c.int) -> c.int ---
	SSL_get_error :: proc(ssl: ^SSL, ret: c.int) -> c.int ---
	SSL_shutdown :: proc(ssl: ^SSL) -> c.int ---
}

@(default_calling_convention = "c")
foreign libcrypto {
	BIO_s_mem :: proc() -> ^BIO_METHOD ---
	BIO_new :: proc(method: ^BIO_METHOD) -> ^BIO ---
	BIO_free :: proc(bio: ^BIO) -> c.int ---
	BIO_read :: proc(bio: ^BIO, data: rawptr, len: c.int) -> c.int ---
	BIO_write :: proc(bio: ^BIO, data: rawptr, len: c.int) -> c.int ---
	BIO_ctrl :: proc(bio: ^BIO, cmd: c.int, larg: c.long, parg: rawptr) -> c.long ---
}

SSL_ERROR_NONE :: c.int(0)
SSL_ERROR_SSL :: c.int(1)
SSL_ERROR_WANT_READ :: c.int(2)
SSL_ERROR_WANT_WRITE :: c.int(3)
SSL_ERROR_SYSCALL :: c.int(5)
SSL_ERROR_ZERO_RETURN :: c.int(6)
SSL_FILETYPE_PEM :: c.int(1)
BIO_CTRL_PENDING :: c.int(10)
SSL_CTRL_SET_MIN_PROTO_VERSION :: c.int(123)
TLS1_2_VERSION :: c.long(0x0303)

tls_cstring :: proc(s: string) -> (cstring, []u8) {
	buf := make([]u8, len(s) + 1)
	for i in 0..<len(s) do buf[i] = s[i]
	buf[len(s)] = 0
	return cstring(raw_data(buf)), buf
}

tls_load_context :: proc(cert_file, key_file: string) -> ^SSL_CTX {
	ctx := SSL_CTX_new(TLS_server_method())
	if ctx == nil do return nil
	_ = SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_2_VERSION, nil)
	c_cert, cert_buf := tls_cstring(cert_file)
	defer delete(cert_buf)
	c_key, key_buf := tls_cstring(key_file)
	defer delete(key_buf)
	if SSL_CTX_use_certificate_chain_file(ctx, c_cert) != 1 {
		fmt.eprintln("huginn: could not load TLS certificate:", cert_file)
		SSL_CTX_free(ctx)
		return nil
	}
	if SSL_CTX_use_PrivateKey_file(ctx, c_key, SSL_FILETYPE_PEM) != 1 {
		fmt.eprintln("huginn: could not load TLS private key:", key_file)
		SSL_CTX_free(ctx)
		return nil
	}
	if SSL_CTX_check_private_key(ctx) != 1 {
		fmt.eprintln("huginn: TLS certificate and private key do not match")
		SSL_CTX_free(ctx)
		return nil
	}
	return ctx
}

native_tls_enable :: proc(adapter: ^Native_Adapter, cert_file, key_file: string) -> bool {
	if adapter == nil do return false
	cert := strings.trim_space(cert_file)
	key := strings.trim_space(key_file)
	if len(cert) == 0 || len(key) == 0 do return false
	ctx := tls_load_context(cert, key)
	if ctx == nil do return false
	if adapter.tls_ctx != nil do SSL_CTX_free(adapter.tls_ctx)
	adapter.tls_ctx = ctx
	adapter.tls_cert_file = strings.clone(cert)
	adapter.tls_key_file = strings.clone(key)
	adapter.tls_cert_mtime = native_tls_file_mtime(cert)
	adapter.tls_key_mtime = native_tls_file_mtime(key)
	adapter.tls_enabled = true
	return true
}

native_tls_file_mtime :: proc(path: string) -> i64 {
	t, err := os.modification_time_by_path(path)
	if err != nil do return 0
	return i64(t._nsec)
}

native_tls_maybe_reload :: proc(adapter: ^Native_Adapter) {
	if adapter == nil || !adapter.tls_enabled || adapter.tls_ctx == nil do return
	cm := native_tls_file_mtime(adapter.tls_cert_file)
	km := native_tls_file_mtime(adapter.tls_key_file)
	if cm == 0 || km == 0 do return
	if cm == adapter.tls_cert_mtime && km == adapter.tls_key_mtime do return
	ctx := tls_load_context(adapter.tls_cert_file, adapter.tls_key_file)
	if ctx == nil do return
	old := adapter.tls_ctx
	adapter.tls_ctx = ctx
	adapter.tls_cert_mtime = cm
	adapter.tls_key_mtime = km
	if old != nil do SSL_CTX_free(old)
	fmt.println("huginn: TLS certificate reloaded")
}

native_conn_tls_attach :: proc(sc: ^Native_Conn) -> bool {
	if sc == nil || sc.adapter == nil || !sc.adapter.tls_enabled || sc.adapter.tls_ctx == nil do return true
	sync.mutex_lock(&sc.adapter.tls_lock)
	ctx := sc.adapter.tls_ctx
	ssl := SSL_new(ctx)
	sync.mutex_unlock(&sc.adapter.tls_lock)
	if ssl == nil do return false
	rbio := BIO_new(BIO_s_mem())
	wbio := BIO_new(BIO_s_mem())
	if rbio == nil || wbio == nil {
		if rbio != nil do BIO_free(rbio)
		if wbio != nil do BIO_free(wbio)
		SSL_free(ssl)
		return false
	}
	SSL_set_bio(ssl, rbio, wbio)
	SSL_set_accept_state(ssl)
	sc.tls_active = true
	sc.tls_ssl = ssl
	sc.tls_rbio = rbio
	sc.tls_wbio = wbio
	sc.tls_handshake_done = false
	return true
}

native_conn_tls_free :: proc(sc: ^Native_Conn) {
	if sc == nil do return
	if sc.tls_ssl != nil {
		_ = SSL_shutdown(sc.tls_ssl)
	}
	if sc.tls_ssl != nil do SSL_free(sc.tls_ssl)
	sc.tls_ssl = nil
	sc.tls_rbio = nil
	sc.tls_wbio = nil
	sc.tls_active = false
	sc.tls_handshake_done = false
}

native_tls_feed :: proc(sc: ^Native_Conn, data: []u8) -> bool {
	if sc == nil || sc.tls_rbio == nil || len(data) == 0 do return true
	off := 0
	for off < len(data) {
		n := BIO_write(sc.tls_rbio, rawptr(&data[off]), c.int(len(data) - off))
		if n <= 0 do return false
		off += int(n)
	}
	return true
}

native_tls_process :: proc(sc: ^Native_Conn) {
	if sc == nil || sc.tls_ssl == nil || sc.done do return
	if !sc.tls_handshake_done {
		ret := SSL_do_handshake(sc.tls_ssl)
		if ret == 1 {
			sc.tls_handshake_done = true
		} else {
			err := SSL_get_error(sc.tls_ssl, ret)
			if err == SSL_ERROR_WANT_READ || err == SSL_ERROR_WANT_WRITE do return
			native_close_conn(sc)
			return
		}
	}
	buf: [16384]u8
	for {
		if sc.done || server.conn_is_closed(&sc.conn) do break
		ret := SSL_read(sc.tls_ssl, rawptr(&buf[0]), c.int(len(buf)))
		if ret > 0 {
			_ = server.conn_feed(&sc.conn, buf[:int(ret)])
			continue
		}
		err := SSL_get_error(sc.tls_ssl, ret)
		if err == SSL_ERROR_WANT_READ || err == SSL_ERROR_WANT_WRITE do break
		if err == SSL_ERROR_ZERO_RETURN {
			server.conn_eof(&sc.conn)
			break
		}
		native_close_conn(sc)
		return
	}
}

native_tls_encrypt_pending :: proc(sc: ^Native_Conn) -> bool {
	if sc == nil || sc.tls_ssl == nil do return false
	for {
		out := server.conn_pending_output(&sc.conn)
		if len(out) == 0 do return true
		n := SSL_write(sc.tls_ssl, rawptr(raw_data(out)), c.int(len(out)))
		if n > 0 {
			server.conn_consume_output(&sc.conn, int(n))
			continue
		}
		err := SSL_get_error(sc.tls_ssl, n)
		if err == SSL_ERROR_WANT_READ || err == SSL_ERROR_WANT_WRITE do return true
		return false
	}
}

native_tls_drain_to_sendbuf :: proc(sc: ^Native_Conn) -> bool {
	if sc == nil || sc.tls_wbio == nil do return false
	for {
		pending := int(BIO_ctrl(sc.tls_wbio, BIO_CTRL_PENDING, 0, nil))
		if pending <= 0 do return true
		old := len(sc.send_buf)
		resize(&sc.send_buf, old + pending)
		n := int(BIO_read(sc.tls_wbio, rawptr(&sc.send_buf[old]), c.int(pending)))
		if n <= 0 {
			resize(&sc.send_buf, old)
			return true
		}
		if n < pending do resize(&sc.send_buf, old + n)
	}
}

native_tls_send_wbio_blocking :: proc(sc: ^Native_Conn) -> bool {
	if sc == nil || sc.tls_wbio == nil do return false
	for {
		pending := int(BIO_ctrl(sc.tls_wbio, BIO_CTRL_PENDING, 0, nil))
		if pending <= 0 do return true
		buf: [16384]u8
		want := pending
		if want > len(buf) do want = len(buf)
		n := int(BIO_read(sc.tls_wbio, rawptr(&buf[0]), c.int(want)))
		if n <= 0 do return true
		written := 0
		for written < n {
			wn, err := net.send_tcp(sc.socket, buf[written:n])
			if err != nil || wn <= 0 do return false
			written += wn
		}
	}
}
