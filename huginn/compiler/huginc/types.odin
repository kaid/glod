// Shared compiler types and small path/name helpers.

package main

import "core:strings"

base_name :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' do return path[i + 1:]
	}
	return path
}

strip_hg :: proc(name: string) -> string {
	if strings.has_suffix(name, ".hg") do return name[:len(name) - 3]
	return name
}

make_stem :: proc(name: string) -> string {
	b := strings.builder_make()
	for i in 0..<len(name) {
		c := name[i]
		if c == '-' do c = '_'
		if c >= 'A' && c <= 'Z' do c = c - 'A' + 'a'
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

make_component_name :: proc(stem: string) -> string {
	b := strings.builder_make()
	upper_next := true
	for i in 0..<len(stem) {
		c := stem[i]
		if c == '_' {
			upper_next = true
			continue
		}
		if upper_next {
			if c >= 'a' && c <= 'z' do c = c - 'a' + 'A'
			upper_next = false
		}
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

join_path :: proc(dir, name: string) -> string {
	if len(dir) > 0 && dir[len(dir) - 1] == '/' do return strings.concatenate([]string{dir, name})
	return strings.concatenate([]string{dir, "/", name})
}

Project_Comp :: struct {
	stem:      string,
	name:      string,
	file:      string,
	rel_dir:   string,
	is_route:  bool,
	is_layout: bool,
	is_error:  bool,
	is_external: bool,
	route_path: string,
	has_load:  bool,
	has_actions: bool,
	has_slot:        bool,
	has_title:       bool,
	has_page_head:   bool,
	has_form_action: bool,
	fragment_refresh: bool,
	interactive:     bool,
	has_on_mount:    bool,
	has_on_destroy:  bool,
	theme_slug:      string,
	theme_page:      string,
	has_theme_ok:    bool,
	extension_name:  string,
	plugin_slot:     string,
	plugin_order:    int,
	plugin_view:     string,
	plugin_role:     string,
	plugin_title:    string,
	plugin_module_render: string,
	plugin_block_render:  string,
}

Project_Source :: struct {
	rel_dir:        string,
	name:           string,
	file:           string,
	is_server:      bool,
	is_external:    bool,
	extension_name: string,
}

Project_Endpoint :: struct {
	pkg:        string,
	file:       string,
	rel_dir:    string,
	route_path: string,
}

strip_server_odin :: proc(name: string) -> string {
	suffix := ".server.odin"
	if strings.has_suffix(name, suffix) do return name[:len(name) - len(suffix)]
	return name
}

