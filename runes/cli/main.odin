package main

import "core:fmt"
import "core:os"
import "core:strings"
import rbuild "../build"

main :: proc() {
	args := os.args
	if len(args) < 2 || args[1] != "build" {
		usage()
		os.exit(1)
	}
	content := make([dynamic]string, context.allocator)
	defer delete(content)
	safelist_files := make([dynamic]string, context.allocator)
	defer delete(safelist_files)
	out_path := "runes.css"
	theme_path := ""
	preflight := true
	unlayered_utilities := false
	theme_package := false

	i := 2
	for i < len(args) {
		a := args[i]
		if a == "--content" || a == "-c" {
			if i + 1 >= len(args) { fail("--content requires a directory") }
			append(&content, args[i + 1])
			i += 2
		} else if strings.has_prefix(a, "--content=") {
			append(&content, a[len("--content="):])
			i += 1
		} else if a == "--safelist" || a == "-s" {
			if i + 1 >= len(args) { fail("--safelist requires a file path") }
			append(&safelist_files, args[i + 1])
			i += 2
		} else if strings.has_prefix(a, "--safelist=") {
			append(&safelist_files, a[len("--safelist="):])
			i += 1
		} else if a == "--out" || a == "-o" {
			if i + 1 >= len(args) { fail("--out requires a file path") }
			out_path = args[i + 1]
			i += 2
		} else if strings.has_prefix(a, "--out=") {
			out_path = a[len("--out="):]
			i += 1
		} else if a == "--theme" {
			if i + 1 >= len(args) { fail("--theme requires a CSS file") }
			theme_path = args[i + 1]
			i += 2
		} else if strings.has_prefix(a, "--theme=") {
			theme_path = a[len("--theme="):]
			i += 1
		} else if a == "--no-preflight" {
			preflight = false
			i += 1
		} else if a == "--unlayered-utilities" || a == "--unlayered" {
			unlayered_utilities = true
			i += 1
		} else if a == "--theme-package" {
			theme_package = true
			i += 1
		} else if a == "--help" || a == "-h" {
			usage()
			return
		} else {
			fail(fmt.tprintf("unknown argument %q", a))
		}
	}
	if len(content) == 0 do append(&content, ".")

	theme_css := ""
	if len(theme_path) > 0 {
		data, err := os.read_entire_file(theme_path, context.allocator)
		if err != nil {
			fail(fmt.tprintf("cannot read theme %s: %v", theme_path, err))
		}
		theme_css = string(data)
	}

	scan, ok := rbuild.scan_content_dirs(content[:])
	if !ok {
		fail("failed to scan content directories")
	}
	defer rbuild.free_scan_result(&scan)

	extra := make([dynamic]string, 0, 32)
	defer {
		for e in extra do delete(e)
		delete(extra)
	}
	for sf in safelist_files {
		part, sok := rbuild.scan_safelist_file(sf)
		if !sok {
			fail(fmt.tprintf("cannot read safelist %s", sf))
		}
		for e in part do append(&extra, e)
		delete(part)
	}
	all_candidates := make([]string, len(scan.candidates) + len(extra), context.allocator)
	copy(all_candidates[:len(scan.candidates)], scan.candidates[:])
	copy(all_candidates[len(scan.candidates):], extra[:])
	defer delete(all_candidates)
	result := rbuild.generate_css(all_candidates, rbuild.Generate_Options{
		preflight = preflight,
		theme_css = theme_css,
		unlayered_utilities = unlayered_utilities,
		theme_package = theme_package,
	})

	parent := parent_dir(out_path)
	if len(parent) > 0 && !os.exists(parent) {
		_ = os.make_directory_all(parent)
	}
	if err := os.write_entire_file(out_path, result.css); err != nil {
		fail(fmt.tprintf("cannot write %s: %v", out_path, err))
	}
	fmt.printfln("rune: scanned %d files, %d candidates, %d rules -> %s (%d bytes)",
		scan.files, len(all_candidates), result.rules, out_path, len(result.css))
}

parent_dir :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' do return path[:i]
	}
	return ""
}

usage :: proc() {
	fmt.eprintln("usage: rune build [--content <dir>]... [--safelist <file>]... [--out <file>] [--theme <css>] [--no-preflight] [--unlayered-utilities] [--theme-package]")
}

fail :: proc(message: string) {
	fmt.eprintfln("rune: %s", message)
	os.exit(1)
}
