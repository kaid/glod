// `huginc init` starter templates and project scaffolding.

package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

STARTER_LAYOUT_HG :: `<script lang="odin">
State :: struct {
	visits: ^hg.Signal(int),
}

Props :: struct {}

setup :: proc(ctx: ^State, props: Props) {
	_ = props
	ctx.visits = hg.create_signal(0)
}

visit :: proc(ctx: ^State) {
	hg.set(ctx.visits, hg.get(ctx.visits) + 1)
}
</script>
<template>
	<div class="shell">
		<link rel="stylesheet" href="/app.css" />
		<header class="top">
			<a class="brand" href="/">Huginn</a>
			<span class="visit"><button class="visit_btn" @click={visit}>visit</button> <span class="visits">{hg.get(ctx.visits)}</span></span>
		</header>
		<main><slot /></main>
	</div>
</template>
<style>
.shell { min-height: 100vh; }
</style>
`

STARTER_INDEX_HG :: `<script lang="odin">
State :: struct {}

Props :: struct {}

setup :: proc(ctx: ^State, props: Props) {
	_ = ctx
	_ = props
}

page_head :: proc(ctx: ^State) -> hg.Head {
	_ = ctx
	return hg.Head{title = "Huginn App", description = "A full-stack Huginn app"}
}
</script>
<template>
	<section class="hero">
		<h1>Huginn</h1>
		<p>Signals, islands, routes and forms in one binary.</p>
	</section>
</template>
<style>
.hero { padding: 2rem; }
</style>
`

STARTER_ERROR_HG :: `<script lang="odin">
State :: struct {
	status:  int,
	message: string,
}

Props :: struct {
	status:  int,
	message: string,
}

setup :: proc(ctx: ^State, props: Props) {
	ctx.status = props.status
	ctx.message = props.message
}
</script>
<template>
	<div class="error_page">
		<h1>{ctx.status}</h1>
		<p>{ctx.message}</p>
		<a href="/">Home</a>
	</div>
</template>
<style>
.error_page { padding: 2rem; }
</style>
`

STARTER_API_SERVER_ODIN :: `package api

import hg "huginn:core"
import server "huginn:server"

handle :: proc(req: ^server.Request, res: ^server.Response, params: []hg.Param) {
	_ = req
	_ = params
	server.respond_json(res, 200, "{\"message\":\"hello from Huginn\"}")
}
`

STARTER_CSS :: `body { margin: 0; font-family: ui-sans-serif, system-ui, sans-serif; color: #1f2933; background: #fbfbf8; }
.top { display: flex; justify-content: space-between; align-items: center; padding: 1rem 2rem; border-bottom: 1px solid #e4e7eb; }
.brand { color: inherit; text-decoration: none; font-weight: 700; letter-spacing: 0.04em; }
.visit { display: inline-flex; gap: 0.5rem; align-items: center; }
.visit_btn { padding: 0.4rem 0.8rem; border: 1px solid #cbd2d9; border-radius: 6px; background: #fff; cursor: pointer; }
.visits { font-variant-numeric: tabular-nums; }
main { padding: 2rem; }
h1 { margin-top: 0; }
`

copy_sdk_collection :: proc(sdk, dst_root: string) -> bool {
	runtime := []string{"core", "server", "dom", "drivers", "runtime"}
	for name in runtime {
		src := join_path(sdk, name)
		dst := join_path(dst_root, name)
		if !os.exists(src) {
			fmt.eprintfln("huginc: SDK %s is missing %s/", sdk, name)
			return false
		}
		if err := os.copy_directory_all(dst, src); err != nil {
			fmt.eprintfln("huginc: cannot copy %s -> %s: %v", src, dst, err)
			return false
		}
	}
	return true
}

run_init :: proc(args: []string) -> bool {
	if len(args) < 3 {
		fmt.eprintln("usage: huginc init <project_dir> [--name <name>] [--sdk <sdk_dir>] [--vendor]")
		return false
	}
	project_dir := args[2]
	name := ""
	sdk_arg := ""
	vendor := false
	for i := 3; i < len(args); i += 1 {
		a := args[i]
		if a == "--vendor" {
			vendor = true
		} else if a == "--name" {
			if i + 1 >= len(args) {
				fmt.eprintln("huginc: --name requires a value")
				return false
			}
			name = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--name=") {
			name = a[7:]
		} else if a == "--sdk" {
			if i + 1 >= len(args) {
				fmt.eprintln("huginc: --sdk requires a directory")
				return false
			}
			sdk_arg = args[i + 1]
			i += 1
		} else if strings.has_prefix(a, "--sdk=") {
			sdk_arg = a[6:]
		} else {
			fmt.eprintfln("huginc: unknown argument %q", a)
			return false
		}
	}
	if os.exists(join_path(project_dir, "huginn.toml")) {
		fmt.eprintfln("huginc: %s already contains a huginn.toml", project_dir)
		return false
	}
	abs_dir := absolute_path(project_dir)
	if len(name) == 0 {
		name = base_name(abs_dir)
		if len(name) == 0 || name == "." || name == ".." do name = "huginn-app"
	}

	config_sdk := ""
	sdk_for_copy := ""
	if vendor {
		if len(sdk_arg) > 0 {
			sdk_for_copy = absolute_path(sdk_arg)
		} else if env_sdk := os.get_env("HUGINN_HOME", context.allocator); len(env_sdk) > 0 {
			sdk_for_copy = absolute_path(env_sdk)
		}
		if len(sdk_for_copy) == 0 {
			fmt.eprintln("huginc: --vendor requires --sdk <sdk_dir> or HUGINN_HOME")
			return false
		}
		config_sdk = "vendor/huginn"
	} else if len(sdk_arg) > 0 {
		config_sdk = absolute_path(sdk_arg)
	}

	if err := os.make_directory_all(join_path(abs_dir, "src")); err != nil {
		fmt.eprintfln("huginc: cannot create %s: %v", join_path(abs_dir, "src"), err)
		return false
	}
	if err := os.make_directory_all(join_path(abs_dir, "src/public")); err != nil {
		fmt.eprintfln("huginc: cannot create %s: %v", join_path(abs_dir, "src/public"), err)
		return false
	}
	if err := os.make_directory_all(join_path(abs_dir, "src/api")); err != nil {
		fmt.eprintfln("huginc: cannot create %s: %v", join_path(abs_dir, "src/api"), err)
		return false
	}
	if vendor {
		vendor_root := join_path(abs_dir, "vendor/huginn")
		if err := os.make_directory_all(vendor_root); err != nil {
			fmt.eprintfln("huginc: cannot create %s: %v", vendor_root, err)
			return false
		}
		if !copy_sdk_collection(sdk_for_copy, vendor_root) do return false
	}

	cfg := strings.builder_make()
	strings.write_string(&cfg, "# Huginn project configuration\n\n[project]\nname = ")
	config_write_string(&cfg, name)
	strings.write_string(&cfg, "\nsrc = \"src\"\ngen = \"gen\"\nbin = \"build/app\"\nport = 8085\n\n[huginn]\ncollection = \"huginn\"\nsdk = ")
	config_write_string(&cfg, config_sdk)
	strings.write_string(&cfg, "\n")
	if !write_project_file(join_path(abs_dir, "huginn.toml"), strings.to_string(cfg)) do return false
	strings.builder_destroy(&cfg)
	if !write_project_file(join_path(abs_dir, "src/layout.hg"), STARTER_LAYOUT_HG) do return false
	if !write_project_file(join_path(abs_dir, "src/index.hg"), STARTER_INDEX_HG) do return false
	if !write_project_file(join_path(abs_dir, "src/error.hg"), STARTER_ERROR_HG) do return false
	if !write_project_file(join_path(abs_dir, "src/api/hello.server.odin"), STARTER_API_SERVER_ODIN) do return false
	if !write_project_file(join_path(abs_dir, "src/public/app.css"), STARTER_CSS) do return false
	if !write_project_file(join_path(abs_dir, ".gitignore"), "/gen/\n/build/\n/app.wasm\n") do return false
	if len(config_sdk) > 0 {
		sdk_abs := config_sdk
		if !filepath.is_abs(sdk_abs) do sdk_abs = path_under(abs_dir, config_sdk)
		init_cfg := Project_Config{dir = abs_dir, src = "src", gen = "gen", collection = "huginn", sdk = config_sdk}
		_ = ensure_ols_config(init_cfg, sdk_abs)
	}

	fmt.printfln("initialized Huginn project in %s", abs_dir)
	if len(config_sdk) == 0 {
		fmt.println("  SDK: set sdk in huginn.toml, pass --sdk <sdk_dir>, or set HUGINN_HOME")
	}
	fmt.println("  build: huginc build <project_dir> [--sdk <sdk_dir>]")
	fmt.println("  dev:   huginc dev <project_dir> [--port <port>] [--sdk <sdk_dir>]")
	fmt.println("  lsp:   huginc lsp <project_dir> [--ols <path>] [--no-ols]")
	return true
}

