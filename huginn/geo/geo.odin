// Request geolocation abstraction.
//
// Providers return coarse country/continent codes only; raw IP addresses are
// never stored by this package. The default provider trusts Cloudflare's
// CF-IPCountry header when the request also carries CF-Ray (i.e. it arrived
// through Cloudflare's proxy/tunnel). A local IP database provider can be
// plugged in later behind the same Country_Resolver interface.
package geo

import "core:strings"
import server "huginn:server"

Geo_Source :: enum u8 {
	Unknown,
	Cloudflare,
	Database,
}

Geo_Result :: struct {
	country:   string, // ISO 3166-1 alpha-2 (uppercase), empty if unknown
	continent: string, // optional ISO continent code (uppercase), empty if unknown
	source:    Geo_Source,
}

Country_Resolver :: struct {
	user_data: rawptr,
	resolve:   proc(user_data: rawptr, req: ^server.Request) -> Geo_Result,
}

resolve_country :: proc(resolver: Country_Resolver, req: ^server.Request) -> Geo_Result {
	if resolver.resolve == nil do return {}
	return resolver.resolve(resolver.user_data, req)
}

@(private = "file")
normalize_country_code :: proc(raw: string) -> string {
	s := strings.to_upper(strings.trim_space(raw), context.allocator)
	if len(s) != 2 do return ""
	if s == "XX" || s == "T1" do return ""
	if s[0] < 'A' || s[0] > 'Z' || s[1] < 'A' || s[1] > 'Z' do return ""
	return s
}

@(private = "file")
normalize_continent_code :: proc(raw: string) -> string {
	s := strings.to_upper(strings.trim_space(raw), context.allocator)
	if len(s) != 2 do return ""
	if s[0] < 'A' || s[0] > 'Z' || s[1] < 'A' || s[1] > 'Z' do return ""
	return s
}

// Cloudflare puts CF-IPCountry on proxied/tunneled requests. Require CF-Ray as
// a cheap sanity check that the request really passed through Cloudflare.
@(private = "file")
cloudflare_resolve :: proc(user_data: rawptr, req: ^server.Request) -> Geo_Result {
	_ = user_data
	if req == nil do return {}
	if _, has_ray := server.header_get(req.headers, "CF-Ray"); !has_ray do return {}
	raw_country, ok := server.header_get(req.headers, "CF-IPCountry")
	if !ok do return {}
	country := normalize_country_code(raw_country)
	if len(country) == 0 do return {}
	continent := ""
	if raw_cont, cok := server.header_get(req.headers, "CF-IPContinent"); cok {
		continent = normalize_continent_code(raw_cont)
	}
	return Geo_Result{country = country, continent = continent, source = .Cloudflare}
}

cloudflare_resolver :: proc() -> Country_Resolver {
	return Country_Resolver{resolve = cloudflare_resolve}
}

unknown_resolver :: proc() -> Country_Resolver {
	return Country_Resolver{}
}
