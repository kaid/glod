// Minimal read-only MaxMind DB (MMDB v2) country resolver.
// Supports GeoLite2-Country / DB-IP country lite files without cgo or external
// libraries. Only country/continent codes are extracted; file contents are
// loaded once and kept in memory.
package geo

import "base:runtime"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"

MMDB_DB :: struct {
	data:               []u8,
	allocator:          mem.Allocator,
	node_count:         u32,
	record_size:        int,
	ip_version:         int,
	search_tree_size:   int,
	data_section_start: int,
	valid:              bool,
}

@(private = "file")
MMDB_Reader :: struct {
	data: []u8,
	base: int, // start of the data section that pointer offsets are relative to
}

// Parse one control header without following pointers. Returns type, payload
// size, payload offset (start for non-pointers) and the offset just after the
// header. For pointers type is 1, size is the relative pointer value and
// `after` is the offset just past the pointer bytes.
@(private = "file")
mmdb_parse_control :: proc(r: ^MMDB_Reader, start: int) -> (typ, size, payload, after: int, ok: bool) {
	if start < 0 || start >= len(r.data) do return 0, 0, 0, 0, false
	pos := start
	ctrl := r.data[pos]
	pos += 1
	raw_type := int(ctrl >> 5)
	sz := int(ctrl & 0x1f)
	if raw_type == 1 {
		ptr_size := (sz >> 3) & 0x3
		vvv := sz & 0x7
		ptr := 0
		if ptr_size == 3 {
			if pos + 4 > len(r.data) do return 0, 0, 0, 0, false
			ptr = (int(r.data[pos]) << 24) | (int(r.data[pos + 1]) << 16) | (int(r.data[pos + 2]) << 8) | int(r.data[pos + 3])
			pos += 4
		} else {
			n := ptr_size + 1
			if pos + n > len(r.data) do return 0, 0, 0, 0, false
			val := 0
			for i in 0..<n do val = (val << 8) | int(r.data[pos + i])
			pos += n
			ptr = (vvv << uint(8 * n)) | val
			if ptr_size == 1 do ptr += 2048
			else if ptr_size == 2 do ptr += 526336
		}
		return 1, ptr, -1, pos, true
	}
	typ = raw_type
	if typ == 0 {
		if pos >= len(r.data) do return 0, 0, 0, 0, false
		typ = 7 + int(r.data[pos])
		pos += 1
	}
	size = sz
	if size >= 29 {
		if size == 29 {
			if pos >= len(r.data) do return 0, 0, 0, 0, false
			size = 29 + int(r.data[pos])
			pos += 1
		} else if size == 30 {
			if pos + 2 > len(r.data) do return 0, 0, 0, 0, false
			size = 285 + ((int(r.data[pos]) << 8) | int(r.data[pos + 1]))
			pos += 2
		} else {
			if pos + 3 > len(r.data) do return 0, 0, 0, 0, false
			size = 65821 + ((int(r.data[pos]) << 16) | (int(r.data[pos + 1]) << 8) | int(r.data[pos + 2]))
			pos += 3
		}
	}
	return typ, size, pos, pos, true
}

// Resolve a value header at `offset`, following pointers. Returns the resolved
// type, size/count and the payload offset inside the target.
@(private = "file")
mmdb_peek :: proc(r: ^MMDB_Reader, offset: int, depth := 0) -> (typ, size, payload: int, ok: bool) {
	if depth > 8 do return 0, 0, 0, false
	t, s, p, after, cok := mmdb_parse_control(r, offset)
	if !cok do return 0, 0, 0, false
	if t == 1 {
		_ = after
		target := r.base + s
		if target < 0 || target >= len(r.data) do return 0, 0, 0, false
		return mmdb_peek(r, target, depth + 1)
	}
	return t, s, p, true
}

// Advance `pos` past one encoded value at `pos` (pointers consume only their
// pointer bytes; container payloads are skipped recursively).
@(private = "file")
mmdb_advance_encoded :: proc(r: ^MMDB_Reader, pos: ^int, depth := 0) -> bool {
	if depth > 32 do return false
	t, s, p, after, ok := mmdb_parse_control(r, pos^)
	if !ok do return false
	if t == 1 {
		pos^ = after
		return true
	}
	pos^ = p
	switch t {
	case 2, 3, 4, 5, 6, 8, 9, 10, 15:
		if pos^ < 0 || pos^ + s > len(r.data) do return false
		pos^ += s
	case 7:
		for i in 0..<s {
			if !mmdb_advance_encoded(r, pos, depth + 1) do return false
			if !mmdb_advance_encoded(r, pos, depth + 1) do return false
		}
	case 11:
		for i in 0..<s {
			if !mmdb_advance_encoded(r, pos, depth + 1) do return false
		}
	case 13, 14:
		// end marker / boolean: no payload
	case:
		return false
	}
	return true
}

// Read a string field from a map value located at `value_offset`.
@(private = "file")
mmdb_map_string :: proc(r: ^MMDB_Reader, value_offset: int, target: string) -> (value: string, ok: bool) {
	vtyp, vsize, vpayload, vok := mmdb_peek(r, value_offset)
	if !vok || vtyp != 7 do return "", false
	pos := vpayload
	for i in 0..<vsize {
		ktyp, ksize, kpayload, kok := mmdb_peek(r, pos)
		if !kok || ktyp != 2 do return "", false
		if kpayload < 0 || kpayload + ksize > len(r.data) do return "", false
		key := string(r.data[kpayload : kpayload + ksize])
		if !mmdb_advance_encoded(r, &pos) do return "", false
		vtyp2, vsize2, vpayload2, vok2 := mmdb_peek(r, pos)
		if !vok2 do return "", false
		if key == target && vtyp2 == 2 {
			if vpayload2 < 0 || vpayload2 + vsize2 > len(r.data) do return "", false
			value = string(r.data[vpayload2 : vpayload2 + vsize2])
		}
		if !mmdb_advance_encoded(r, &pos) do return "", false
	}
	return value, true
}

@(private = "file")
mmdb_read_record :: proc(r: ^MMDB_Reader, offset: int) -> Geo_Result {
	if offset < 0 || offset >= len(r.data) do return {}
	typ, size, payload, ok := mmdb_peek(r, offset)
	if !ok || typ != 7 do return {}
	country := ""
	registered := ""
	continent := ""
	pos := payload
	for i in 0..<size {
		ktyp, ksize, kpayload, kok := mmdb_peek(r, pos)
		if !kok || ktyp != 2 do return {}
		if kpayload < 0 || kpayload + ksize > len(r.data) do return {}
		key := string(r.data[kpayload : kpayload + ksize])
		if !mmdb_advance_encoded(r, &pos) do return {}
		vtyp, vsize, _, vok := mmdb_peek(r, pos)
		if !vok do return {}
		if (key == "country" || key == "registered_country") && vtyp == 7 {
			iso, iok := mmdb_map_string(r, pos, "iso_code")
			if !iok do return {}
			if key == "country" do country = iso
			else do registered = iso
		} else if key == "continent" && vtyp == 7 {
			code, cok := mmdb_map_string(r, pos, "code")
			if !cok do return {}
			continent = code
		}
		if !mmdb_advance_encoded(r, &pos) do return {}
		_ = vsize
	}
	if len(country) == 0 do country = registered
	out := normalize_country_code(country)
	if len(out) == 0 do return {}
	return Geo_Result{
		country = out,
		continent = normalize_continent_code(continent),
		source = .Database,
	}
}

@(private = "file")
mmdb_find_marker :: proc(data: []u8) -> int {
	marker := [?]u8{0xab, 0xcd, 0xef, 'M', 'a', 'x', 'M', 'i', 'n', 'd', '.', 'c', 'o', 'm'}
	if len(data) < len(marker) do return -1
	limit := len(data) - 128 * 1024
	if limit < 0 do limit = 0
	i := len(data) - len(marker)
	for i >= limit {
		match := true
		for j in 0..<len(marker) {
			if data[i + j] != marker[j] {
				match = false
				break
			}
		}
		if match do return i
		i -= 1
	}
	return -1
}

@(private = "file")
mmdb_uint_at :: proc(r: ^MMDB_Reader, offset, size: int) -> int {
	if offset < 0 || offset + size > len(r.data) do return -1
	val := 0
	for i in 0..<size do val = (val << 8) | int(r.data[offset + i])
	return val
}

mmdb_open_file :: proc(path: string, allocator := context.allocator) -> (db: MMDB_DB, ok: bool) {
	data, err := os.read_entire_file(path, allocator)
	if err != nil || len(data) < 1024 do return {}, false
	marker_at := mmdb_find_marker(data)
	if marker_at < 0 {
		delete(data, allocator)
		return {}, false
	}
	meta_start := marker_at + 14
	r := MMDB_Reader{data = data, base = meta_start}
	typ, size, payload, bok := mmdb_peek(&r, meta_start)
	if !bok || typ != 7 {
		delete(data, allocator)
		return {}, false
	}
	node_count := -1
	record_size := 0
	ip_version := 0
	major := 0
	pos := payload
	for i in 0..<size {
		ktyp, ksize, kpayload, kok := mmdb_peek(&r, pos)
		if !kok || ktyp != 2 do break
		if kpayload < 0 || kpayload + ksize > len(data) do break
		key := string(data[kpayload : kpayload + ksize])
		if !mmdb_advance_encoded(&r, &pos) do break
		vtyp, vsize, vpayload, vok := mmdb_peek(&r, pos)
		if !vok do break
		if vtyp == 5 || vtyp == 6 || vtyp == 9 || vtyp == 10 {
			val := mmdb_uint_at(&r, vpayload, vsize)
			if key == "node_count" do node_count = val
			else if key == "record_size" do record_size = val
			else if key == "ip_version" do ip_version = val
			else if key == "binary_format_major_version" do major = val
		}
		if !mmdb_advance_encoded(&r, &pos) do break
	}
	if node_count <= 0 || (record_size != 24 && record_size != 28 && record_size != 32) || (ip_version != 4 && ip_version != 6) || (major != 0 && major != 2) {
		delete(data, allocator)
		return {}, false
	}
	tree_size := (record_size * 2 / 8) * node_count
	if tree_size + 16 > len(data) {
		delete(data, allocator)
		return {}, false
	}
	up := u32(node_count)
	if int(up) != node_count {
		delete(data, allocator)
		return {}, false
	}
	db = MMDB_DB{
		data = data,
		allocator = allocator,
		node_count = up,
		record_size = record_size,
		ip_version = ip_version,
		search_tree_size = tree_size,
		data_section_start = tree_size + 16,
		valid = true,
	}
	return db, true
}

mmdb_destroy :: proc(db: ^MMDB_DB) {
	if db == nil do return
	if len(db.data) > 0 do delete(db.data, db.allocator)
	db^ = {}
}

@(private = "file")
mmdb_read_node :: proc(db: ^MMDB_DB, node: u32, bit: u8) -> (rec: u32, ok: bool) {
	node_bytes := db.record_size * 2 / 8
	off := int(node) * node_bytes
	if off < 0 || off + node_bytes > db.search_tree_size do return 0, false
	d := db.data
	switch db.record_size {
	case 24:
		base := off + (bit != 0 ? 3 : 0)
		rec = (u32(d[base]) << 16) | (u32(d[base + 1]) << 8) | u32(d[base + 2])
	case 28:
		b3 := d[off + 3]
		if bit == 0 {
			rec = (u32(b3 >> 4) << 24) | (u32(d[off]) << 16) | (u32(d[off + 1]) << 8) | u32(d[off + 2])
		} else {
			rec = (u32(b3 & 0x0f) << 24) | (u32(d[off + 4]) << 16) | (u32(d[off + 5]) << 8) | u32(d[off + 6])
		}
	case 32:
		base := off + (bit != 0 ? 4 : 0)
		rec = (u32(d[base]) << 24) | (u32(d[base + 1]) << 16) | (u32(d[base + 2]) << 8) | u32(d[base + 3])
	case:
		return 0, false
	}
	return rec, true
}

mmdb_lookup :: proc(db: ^MMDB_DB, raw_ip: string) -> Geo_Result {
	if db == nil || !db.valid || len(db.data) == 0 do return {}
	ip := strings.trim_space(raw_ip)
	if len(ip) >= 2 && ip[0] == '[' && ip[len(ip) - 1] == ']' do ip = ip[1 : len(ip) - 1]
	addr: [16]u8
	bits := 0
	ip4, v4ok := net.parse_ip4_address(ip)
	ip6, v6ok := net.parse_ip6_address(ip)
	if v4ok {
		if db.ip_version == 4 {
			addr[0] = ip4[0]; addr[1] = ip4[1]; addr[2] = ip4[2]; addr[3] = ip4[3]
			bits = 32
		} else {
			addr[12] = ip4[0]; addr[13] = ip4[1]; addr[14] = ip4[2]; addr[15] = ip4[3]
			bits = 128
		}
	} else if v6ok {
		v6bytes: [16]u8
		for i in 0..<8 {
			v6bytes[i * 2] = u8(ip6[i] >> 8)
			v6bytes[i * 2 + 1] = u8(ip6[i] & 0xff)
		}
		is_mapped := true
		for i in 0..<10 do if v6bytes[i] != 0 do is_mapped = false
		if v6bytes[10] != 0xff || v6bytes[11] != 0xff do is_mapped = false
		if is_mapped && db.ip_version == 4 {
			addr[0] = v6bytes[12]; addr[1] = v6bytes[13]; addr[2] = v6bytes[14]; addr[3] = v6bytes[15]
			bits = 32
		} else if db.ip_version == 4 {
			return {}
		} else {
			copy(addr[:], v6bytes[:])
			bits = 128
		}
	} else {
		return {}
	}
	node := u32(0)
	for i in 0..<bits {
		if node >= db.node_count do return {}
		bit := (addr[i / 8] >> (7 - u8(i % 8))) & 1
		rec, ok := mmdb_read_node(db, node, bit)
		if !ok do return {}
		if rec < db.node_count {
			node = rec
			continue
		}
		if rec == db.node_count do return {}
		offset_in_data := int(rec) - int(db.node_count) - 16
		if offset_in_data < 0 do return {}
		file_offset := db.data_section_start + offset_in_data
		r := MMDB_Reader{data = db.data, base = db.data_section_start}
		return mmdb_read_record(&r, file_offset)
	}
	return {}
}
