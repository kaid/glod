// Project CLI option parsing.

package main

import "core:fmt"
import "core:strings"

Project_CLI :: struct {
	dir:  string,
	sdk:  string,
	port: int,
}

parse_project_cli :: proc(args: []string, allow_port: bool) -> (opts: Project_CLI, ok: bool) {
	opts.dir = "."
	have_dir := false
	for i := 2; i < len(args); i += 1 {
		a := args[i]
		if a == "--no-minify" {
			g_minify = false
			continue
		}
		if a == "--no-tree-shake" {
			g_tree_shake = false
			continue
		}
		if a == "--sdk" {
			if i + 1 >= len(args) {
				fmt.eprintln("huginc: --sdk requires a directory")
				return opts, false
			}
			opts.sdk = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--sdk=") {
			opts.sdk = a[6:]
		} else if a == "--project" {
			if i + 1 >= len(args) {
				fmt.eprintln("huginc: --project requires a directory")
				return opts, false
			}
			opts.dir = args[i + 1]
			have_dir = true
			i += 1
		} else if strings.has_prefix(a, "--project=") {
			opts.dir = a[10:]
			have_dir = true
		} else if allow_port && a == "--port" {
			if i + 1 >= len(args) {
				fmt.eprintln("huginc: --port requires a number")
				return opts, false
			}
			p := parse_unsigned_int(args[i + 1])
			if p <= 0 || p > 65535 {
				fmt.eprintfln("huginc: invalid port %q", args[i + 1])
				return opts, false
			}
			opts.port = p
			i += 1
		} else if allow_port && strings.has_prefix(a, "--port=") {
			p := parse_unsigned_int(a[7:])
			if p <= 0 || p > 65535 {
				fmt.eprintfln("huginc: invalid port %q", a[7:])
				return opts, false
			}
			opts.port = p
		} else if !strings.has_prefix(a, "-") && !have_dir {
			opts.dir = a
			have_dir = true
		} else {
			fmt.eprintfln("huginc: unknown argument %q", a)
			return opts, false
		}
	}
	return opts, true
}

