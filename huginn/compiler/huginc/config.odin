// huginn.toml project configuration and path resolution.

package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

Dep_Spec :: struct {
	name:     string,
	source:   string,
	tag:      string,
	rev:      string,
	version:  string,
	checksum: string,
}

Dep_Override :: struct {
	name: string,
	path: string,
}

Extension_Spec :: struct {
	name:    string,
	path:    string,
	pkg:     string,
}

Asset_Spec :: struct {
	url:    string,
	source: string,
}

Project_Config :: struct {
	dir:        string,
	name:       string,
	src:        string,
	gen:        string,
	bin:        string,
	collection:     string,
	app_collection: string,
	app_path:       string,
	runes_bin:      string,
	runes_content:  string,
	runes_theme:    string,
	runes_safelist: string,
	runes_theme_packages: string,
	component_paths: string,
	collections:    string,
	sdk:            string,
	port:           int,
	deps:           [16]Dep_Spec,
	dep_count:      int,
	overrides:      [16]Dep_Override,
	override_count: int,
	extensions:     [16]Extension_Spec,
	extension_count: int,
	assets:         [32]Asset_Spec,
	asset_count:    int,
	dep_roots:      map[string]string,
}

absolute_path :: proc(p: string) -> string {
	if filepath.is_abs(p) do return p
	abs, err := filepath.abs(p)
	if err != nil do return p
	return abs
}

path_under :: proc(dir, p: string) -> string {
	if filepath.is_abs(p) do return p
	return absolute_path(join_path(dir, p))
}

parse_unsigned_int :: proc(s: string) -> int {
	v := 0
	if len(s) == 0 do return 0
	for i in 0..<len(s) {
		c := s[i]
		if c < '0' || c > '9' do return 0
		v = v * 10 + int(c - '0')
	}
	return v
}

valid_collection_name :: proc(name: string) -> bool {
	if len(name) == 0 do return false
	for i in 0..<len(name) {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
		if !ok do return false
	}
	return true
}

config_unquote :: proc(raw: string) -> string {
	v := strings.trim_space(raw)
	if len(v) == 0 do return v
	if v[0] == '"' || v[0] == '\'' {
		quote := v[0]
		for i in 1..<len(v) {
			if v[i] == quote do return v[1:i]
		}
		return v[1:]
	}
	for i in 0..<len(v) {
		if v[i] == '#' do return strings.trim_space(v[:i])
	}
	return v
}


// Tree shaking: keep only components reachable from routes, layouts and error
// pages. Unreferenced components (unused library widgets, demo leftovers) get no
// generated code and no CSS at all.
component_tag_used :: proc(text, name: string, allocator := context.allocator) -> bool {
	if len(name) == 0 do return false
	needle := strings.concatenate([]string{"<", name}, allocator)
	defer delete(needle, allocator)
	pos := 0
	for pos < len(text) {
		idx := strings.index(text[pos:], needle)
		if idx < 0 do return false
		after := pos + idx + len(needle)
		if after >= len(text) do return true
		next := text[after]
		if next == '>' || next == '/' || next == ' ' || next == '\n' || next == '\r' || next == '\t' do return true
		pos = after
	}
	return false
}

prune_unreachable_components :: proc(comps: ^[dynamic]Project_Comp) {
	if len(comps) <= 1 do return
	reachable := make(map[string]bool)
	defer delete(reachable)
	for c in comps {
		if c.is_route || c.is_layout || c.is_error do reachable[c.stem] = true
		if c.is_external {
			if len(c.extension_name) > 0 {
				reachable[c.stem] = true
			} else if data, err := os.read_entire_file(c.file, context.allocator); err == nil {
				text := string(data)
				if strings.contains(text, "THEME_SLUG") && strings.contains(text, "THEME_PAGE") do reachable[c.stem] = true
				delete(data)
			}
		}
	}
	changed := true
	for changed {
		changed = false
		for c in comps {
			if !reachable[c.stem] do continue
			data, err := os.read_entire_file(c.file, context.allocator)
			if err != nil do continue
			text := string(data)
			for other in comps {
				if reachable[other.stem] do continue
				if component_tag_used(text, other.name) {
					reachable[other.stem] = true
					changed = true
				}
			}
			delete(data)
		}
	}
	kept := make([dynamic]Project_Comp, 0, len(comps))
	for c in comps {
		if reachable[c.stem] do append(&kept, c)
	}
	dropped := len(comps) - len(kept)
	if dropped > 0 {
		fmt.printfln("huginc: tree-shook %d unreachable component(s)", dropped)
	}
	comps^ = kept
}

dep_add :: proc(cfg: ^Project_Config, dep: Dep_Spec) {
	if cfg.dep_count >= len(cfg.deps) do return
	cfg.deps[cfg.dep_count] = dep
	cfg.dep_count += 1
}

extension_collection_name :: proc(name: string) -> string {
	return strings.concatenate([]string{"ext_", name}, context.allocator)
}

extension_import_alias :: proc(name: string) -> string {
	return extension_collection_name(name)
}

extension_add :: proc(cfg: ^Project_Config, spec: Extension_Spec) {
	if cfg.extension_count >= len(cfg.extensions) do return
	cfg.extensions[cfg.extension_count] = spec
	cfg.extension_count += 1
}

parse_extension_inline_table :: proc(raw: string) -> (spec: Extension_Spec, ok: bool) {
	inner := strings.trim_space(raw)
	if len(inner) < 2 || inner[0] != '{' || inner[len(inner) - 1] != '}' do return spec, false
	inner = strings.trim_space(inner[1:len(inner) - 1])
	parts := strings.split(inner, ",", context.allocator)
	defer delete(parts)
	for part in parts {
		entry := strings.trim_space(part)
		if len(entry) == 0 do continue
		eq := strings.index_byte(entry, '=')
		if eq <= 0 do continue
		k := strings.trim_space(entry[:eq])
		v := config_unquote(entry[eq + 1:])
		switch k {
		case "path": spec.path = strings.clone(v, context.allocator)
		case "package": spec.pkg = strings.clone(v, context.allocator)
		}
	}
	if len(spec.pkg) == 0 do spec.pkg = "ext"
	return spec, len(spec.path) > 0
}

extension_name_valid :: proc(name: string) -> bool {
	if len(name) == 0 do return false
	for i in 0..<len(name) {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
		if !ok do return false
	}
	return true
}

parse_dep_inline_table :: proc(raw: string) -> (dep: Dep_Spec, ok: bool) {
	inner := strings.trim_space(raw)
	if len(inner) < 2 || inner[0] != '{' || inner[len(inner) - 1] != '}' do return dep, false
	inner = strings.trim_space(inner[1:len(inner) - 1])
	parts := strings.split(inner, ",", context.allocator)
	defer delete(parts)
	for part in parts {
		entry := strings.trim_space(part)
		if len(entry) == 0 do continue
		eq := strings.index_byte(entry, '=')
		if eq <= 0 do continue
		k := strings.trim_space(entry[:eq])
		v := config_unquote(entry[eq + 1:])
		switch k {
		case "source": dep.source = strings.clone(v, context.allocator)
		case "tag": dep.tag = strings.clone(v, context.allocator)
		case "rev": dep.rev = strings.clone(v, context.allocator)
		case "version": dep.version = strings.clone(v, context.allocator)
		case "checksum": dep.checksum = strings.clone(v, context.allocator)
		}
	}
	return dep, len(dep.source) > 0 || len(dep.rev) > 0 || len(dep.tag) > 0 || len(dep.version) > 0
}

override_find :: proc(cfg: ^Project_Config, name: string) -> string {
	for i in 0..<cfg.override_count {
		if cfg.overrides[i].name == name do return cfg.overrides[i].path
	}
	return ""
}

override_set :: proc(cfg: ^Project_Config, name, path: string) {
	for i in 0..<cfg.override_count {
		if cfg.overrides[i].name == name {
			cfg.overrides[i].path = path
			return
		}
	}
	if cfg.override_count >= len(cfg.overrides) do return
	cfg.overrides[cfg.override_count] = Dep_Override{name = name, path = path}
	cfg.override_count += 1
}

load_local_overrides :: proc(cfg: ^Project_Config) {
	if cfg == nil do return
	path := join_path(cfg.dir, "huginn.local.toml")
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil do return
	defer delete(data)
	lines, _ := strings.split_lines(string(data))
	defer delete(lines)
	section := ""
	for line in lines {
		s := strings.trim_space(line)
		if len(s) == 0 || s[0] == '#' do continue
		if s[0] == '[' {
			close := strings.index_byte(s, ']')
			if close > 0 do section = strings.trim_space(s[1:close])
			continue
		}
		if section != "overrides" do continue
		eq := strings.index_byte(s, '=')
		if eq <= 0 do continue
		name := strings.trim_space(s[:eq])
		val := config_unquote(s[eq + 1:])
		if len(name) > 0 && len(val) > 0 do override_set(cfg, strings.clone(name, context.allocator), strings.clone(val, context.allocator))
	}
}

load_project_config :: proc(project_dir: string) -> (cfg: Project_Config, ok: bool) {
	cfg = Project_Config{
		dir        = absolute_path(project_dir),
		name       = base_name(absolute_path(project_dir)),
		src        = "src",
		gen        = "gen",
		bin        = "build/app",
		collection     = "huginn",
		app_collection = "",
		app_path       = ".",
		runes_bin       = "",
		runes_content   = "",
		runes_theme     = "",
		runes_safelist  = "",
		runes_theme_packages = "",
		component_paths = "",
		collections     = "",
		port           = 8085,
	}
	if len(cfg.name) == 0 || cfg.name == "." || cfg.name == ".." do cfg.name = "huginn-app"
	path := join_path(project_dir, "huginn.toml")
	data, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil {
		fmt.eprintfln("huginc: cannot read %s: %v", path, rerr)
		return cfg, false
	}
	defer delete(data)
	lines, _ := strings.split_lines(string(data))
	defer delete(lines)
	section := ""
	for line in lines {
		s := strings.trim_space(line)
		if len(s) == 0 || s[0] == '#' do continue
		if s[0] == '[' {
			close := strings.index_byte(s, ']')
			if close > 0 do section = strings.trim_space(s[1:close])
			continue
		}
		eq := strings.index_byte(s, '=')
		if eq < 0 do continue
		key := strings.trim_space(s[:eq])
		raw_val := strings.trim_space(s[eq + 1:])
		if section == "deps" {
			if dep, dok := parse_dep_inline_table(raw_val); dok {
				dep.name = strings.clone(key, context.allocator)
				dep_add(&cfg, dep)
			}
			continue
		}
		if section == "assets" {
			url := config_unquote(key)
			src := config_unquote(raw_val)
			if !strings.has_prefix(url, "/") || len(src) == 0 || cfg.asset_count >= len(cfg.assets) {
				fmt.eprintfln("huginc: %s: invalid [assets] entry %q = %q", path, key, raw_val)
				return cfg, false
			}
			cfg.assets[cfg.asset_count] = Asset_Spec{url = strings.clone(url, context.allocator), source = strings.clone(src, context.allocator)}
			cfg.asset_count += 1
			continue
		}
		if section == "extensions" {
			if !extension_name_valid(key) {
				fmt.eprintfln("huginc: %s: invalid extension name %q", path, key)
				return cfg, false
			}
			if spec, sok := parse_extension_inline_table(raw_val); sok {
				spec.name = strings.clone(key, context.allocator)
				extension_add(&cfg, spec)
			} else {
				fmt.eprintfln("huginc: %s: extension %q requires { path = \"...\", package = \"...\" }", path, key)
				return cfg, false
			}
			continue
		}
		val := config_unquote(raw_val)
		switch key {
		case "name":
			if len(val) > 0 do cfg.name = strings.clone(val, context.allocator)
		case "src":
			cfg.src = strings.clone(val, context.allocator)
		case "gen":
			cfg.gen = strings.clone(val, context.allocator)
		case "bin":
			if section == "runes" {
				cfg.runes_bin = strings.clone(val, context.allocator)
			} else {
				cfg.bin = strings.clone(val, context.allocator)
			}
		case "port":
			port := parse_unsigned_int(val)
			if port <= 0 || port > 65535 {
				fmt.eprintfln("huginc: %s: invalid port %q", path, val)
				return cfg, false
			}
			cfg.port = port
		case "collection":
			cfg.collection = strings.clone(val, context.allocator)
		case "app_collection":
			cfg.app_collection = strings.clone(val, context.allocator)
		case "app_path":
			cfg.app_path = strings.clone(val, context.allocator)
		case "runes_bin":
			cfg.runes_bin = strings.clone(val, context.allocator)
		case "content":
			if section == "runes" {
				cfg.runes_content = strings.clone(val, context.allocator)
			}
		case "runes_content":
			cfg.runes_content = strings.clone(val, context.allocator)
		case "theme":
			if section == "runes" {
				cfg.runes_theme = strings.clone(val, context.allocator)
			}
		case "safelist":
			if section == "runes" {
				cfg.runes_safelist = strings.clone(val, context.allocator)
			}
		case "theme_packages":
			if section == "runes" {
				cfg.runes_theme_packages = strings.clone(val, context.allocator)
			}
		case "component_paths":
			cfg.component_paths = strings.clone(val, context.allocator)
		case "collections":
			cfg.collections = strings.clone(val, context.allocator)
		case "sdk":
			cfg.sdk = strings.clone(val, context.allocator)
		}
	}
	if len(cfg.src) == 0 || len(cfg.gen) == 0 || len(cfg.bin) == 0 {
		fmt.eprintfln("huginc: %s: src/gen/bin must not be empty", path)
		return cfg, false
	}
	if !valid_collection_name(cfg.collection) {
		fmt.eprintfln("huginc: %s: invalid collection name %q", path, cfg.collection)
		return cfg, false
	}
	if len(cfg.app_collection) > 0 && !valid_collection_name(cfg.app_collection) {
		fmt.eprintfln("huginc: %s: invalid app collection name %q", path, cfg.app_collection)
		return cfg, false
	}
	load_local_overrides(&cfg)
	return cfg, true
}

resolve_sdk_path :: proc(cfg: Project_Config, cli_sdk: string) -> (string, bool) {
	sdk := ""
	if len(cli_sdk) > 0 {
		sdk = absolute_path(cli_sdk)
	} else if env_sdk := os.get_env("HUGINN_HOME", context.allocator); len(env_sdk) > 0 {
		sdk = absolute_path(env_sdk)
	} else if len(cfg.sdk) > 0 {
		sdk = path_under(cfg.dir, cfg.sdk)
	}
	if len(sdk) == 0 {
		fmt.eprintln("huginc: Huginn SDK not found: pass --sdk <sdk_dir>, set HUGINN_HOME, or set sdk in huginn.toml")
		return "", false
	}
	if !os.exists(join_path(sdk, "core")) || !os.exists(join_path(sdk, "dom")) {
		fmt.eprintfln("huginc: %s does not look like a Huginn SDK (missing core/ or dom/)", sdk)
		return "", false
	}
	return sdk, true
}

resolve_runes_theme :: proc(cfg: Project_Config) -> string {
	if len(cfg.runes_theme) == 0 do return ""
	if filepath.is_abs(cfg.runes_theme) do return cfg.runes_theme
	return path_under(cfg.dir, cfg.runes_theme)
}

resolve_runes_safelist :: proc(cfg: Project_Config) -> string {
	if len(cfg.runes_safelist) == 0 do return ""
	parts := strings.split(cfg.runes_safelist, ",", context.allocator)
	defer delete(parts)
	b := strings.builder_make()
	for part in parts {
		f := strings.trim_space(part)
		if len(f) == 0 do continue
		resolved := path_under(cfg.dir, f)
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, resolved)
	}
	return strings.to_string(b)
}

resolve_path_list :: proc(cfg: Project_Config, raw: string) -> string {
	if len(raw) == 0 do return ""
	parts := strings.split(raw, ",", context.allocator)
	defer delete(parts)
	b := strings.builder_make()
	for part in parts {
		dir := strings.trim_space(part)
		if len(dir) == 0 do continue
		resolved := path_under(cfg.dir, dir)
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, resolved)
	}
	return strings.to_string(b)
}

// Parse `name=path,name2=path2` collections relative to the project directory
// into `name=absolute_path,...`.
resolve_extra_collections :: proc(cfg: Project_Config) -> string {
	if len(cfg.collections) == 0 do return ""
	parts := strings.split(cfg.collections, ",", context.allocator)
	defer delete(parts)
	b := strings.builder_make()
	for part in parts {
		entry := strings.trim_space(part)
		if len(entry) == 0 do continue
		eq := strings.index_byte(entry, '=')
		if eq <= 0 do continue
		name := strings.trim_space(entry[:eq])
		dir := strings.trim_space(entry[eq + 1:])
		if !valid_collection_name(name) || len(dir) == 0 do continue
		resolved := path_under(cfg.dir, dir)
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, name)
		strings.write_byte(&b, '=')
		strings.write_string(&b, resolved)
	}
	return strings.to_string(b)
}

resolve_project_extensions :: proc(cfg: ^Project_Config) -> bool {
	for i in 0..<cfg.extension_count {
		ext := &cfg.extensions[i]
		if len(ext.path) == 0 do continue
		root := path_under(cfg.dir, ext.path)
		ext.path = root
		pkg_dir := join_path(root, ext.pkg)
		if !os.exists(pkg_dir) {
			fmt.eprintfln("huginc: extension %q package directory does not exist: %s", ext.name, pkg_dir)
			return false
		}
		collection := extension_collection_name(ext.name)
		cfg.collections = csv_append(cfg.collections, strings.concatenate([]string{collection, "=", root}, context.allocator))
	}
	return true
}

resolve_runes_bin :: proc(cfg: Project_Config) -> string {
	if len(cfg.runes_bin) == 0 do return ""
	if filepath.is_abs(cfg.runes_bin) do return cfg.runes_bin
	return path_under(cfg.dir, cfg.runes_bin)
}

resolve_runes_content :: proc(cfg: Project_Config) -> string {
	if len(cfg.runes_content) == 0 do return ""
	parts := strings.split(cfg.runes_content, ",", context.allocator)
	defer delete(parts)
	b := strings.builder_make()
	for part in parts {
		dir := strings.trim_space(part)
		if len(dir) == 0 do continue
		resolved := path_under(cfg.dir, dir)
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, resolved)
	}
	return strings.to_string(b)
}

write_project_file :: proc(path, content: string) -> bool {
	if werr := os.write_entire_file(path, content); werr != nil {
		fmt.eprintfln("huginc: cannot write %s: %v", path, werr)
		return false
	}
	return true
}

config_write_string :: proc(sb: ^strings.Builder, value: string) {
	strings.write_byte(sb, '"')
	for i in 0..<len(value) {
		c := value[i]
		if c == '\\' || c == '"' do strings.write_byte(sb, '\\')
		strings.write_byte(sb, c)
	}
	strings.write_byte(sb, '"')
}

