// Content-versioned static asset URLs.
//
// The build embeds a version string (content hash) for every static asset and
// registers it here at startup. Templates and generated SSR code call
// asset_url(path) to append ?v=<version>; requests carrying the matching
// version can be cached immutably, while bare paths keep no-cache + ETag.
package server

import "core:slice"
import "core:strings"

g_asset_versions: map[string]string
Asset_Content_Provider :: #type proc() -> (data: []u8, ok: bool)
g_asset_providers: map[string]Asset_Content_Provider

asset_register_content :: proc(path: string, provider: Asset_Content_Provider) {
	if len(path) == 0 || provider == nil do return
	if g_asset_providers == nil do g_asset_providers = make(map[string]Asset_Content_Provider)
	g_asset_providers[strings.clone(path, context.allocator)] = provider
}

asset_content :: proc(path: string) -> (data: []u8, ok: bool) {
	if g_asset_providers == nil do return nil, false
	if provider, found := g_asset_providers[path]; found do return provider()
	return nil, false
}

asset_paths :: proc() -> []string {
	out := make([dynamic]string, 0, len(g_asset_versions))
	for path in g_asset_versions {
		append(&out, strings.clone(path, context.allocator))
	}
	slice.sort(out[:])
	return out[:]
}

asset_register :: proc(path, version: string) {
	if len(path) == 0 || len(version) == 0 do return
	if g_asset_versions == nil do g_asset_versions = make(map[string]string)
	old, exists := g_asset_versions[path]
	if exists && old == version do return
	g_asset_versions[strings.clone(path, context.allocator)] = strings.clone(version, context.allocator)
}

asset_version :: proc(path: string) -> (version: string, ok: bool) {
	if g_asset_versions == nil do return "", false
	v, exists := g_asset_versions[path]
	return v, exists
}

query_param_value :: proc(query, name: string) -> string {
	if len(query) == 0 || len(name) == 0 do return ""
	i := 0
	for i <= len(query) {
		start := i
		for i < len(query) && query[i] != '&' do i += 1
		part := query[start:i]
		if len(part) > 0 {
			eq := -1
			for j in 0..<len(part) {
				if part[j] == '=' {
					eq = j
					break
				}
			}
			key := eq >= 0 ? part[:eq] : part
			val := eq >= 0 ? part[eq + 1:] : ""
			if key == name do return val
		}
		i += 1
	}
	return ""
}

asset_url :: proc(path: string) -> string {
	if len(path) == 0 || path[0] != '/' do return path
	if strings.index_byte(path, '?') >= 0 do return path
	base := path
	suffix := ""
	if hash := strings.index_byte(path, '#'); hash >= 0 {
		base = path[:hash]
		suffix = path[hash:]
	}
	version, ok := asset_version(base)
	if !ok do return path
	return strings.concatenate([]string{base, "?v=", version, suffix}, context.allocator)
}

asset_version_matches :: proc(path, query: string) -> bool {
	if len(query) == 0 do return false
	v := query_param_value(query, "v")
	if len(v) == 0 do return false
	version, ok := asset_version(path)
	return ok && v == version
}
