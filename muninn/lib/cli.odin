#+build !js
package app

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import server "huginn:server"

@(init)
cli_register :: proc "contextless" () {
	context = runtime.default_context()
	server.set_cli_handler(cli_main)
}

cli_basename :: proc(path: string) -> string {
	p := strings.trim_right(path, "/")
	idx := strings.last_index_byte(p, '/')
	if idx >= 0 do return p[idx + 1:]
	return p
}

cli_slugify :: proc(name: string) -> string {
	lower := strings.to_lower(strings.trim_space(name), context.allocator)
	b := strings.builder_make()
	for i in 0..<len(lower) {
		ch := lower[i]
		if (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') {
			strings.write_byte(&b, ch)
		} else if ch == ' ' || ch == '_' || ch == '-' {
			if strings.builder_len(b) > 0 && b.buf[len(b.buf)-1] != '-' do strings.write_byte(&b, '-')
		}
	}
	s := strings.trim_right(strings.to_string(b), "-")
	if len(s) == 0 do s = "my-theme"
	return s
}

CLI_THEME_SAMPLE :: `# Scoped only to the layout fragment.
<template name="layout">
<div class="t-page">
  <header class="t-header">
    <a class="t-brand" href="/">{ctx.site.name}</a>
    <nav class="t-nav">
      {#each ctx.user.nav as item}
        <a class="t-nav-link {item.key == ctx.nav.active ? 'is-active' : ''}" href="{item.href}">{item.label}</a>
      {/each}
    </nav>
    <form class="t-search" method="GET" action="/">
      <input name="q" value="{ctx.nav.search_query}" placeholder="Search stories" aria-label="Search stories" />
      <button type="submit">Search</button>
    </form>
  </header>
  <main class="t-main"><slot /></main>
  <footer class="t-footer">
    <span>{ctx.site.name}{ctx.site.tagline != "" ? " — " + ctx.site.tagline : ""}</span>
    <span><a href="/feed.xml">RSS</a> · <a href="/sitemap.xml">Sitemap</a></span>
  </footer>
</div>
</template>

<template name="home">
<section class="t-hero">
  <p class="t-kicker">Stories · {ctx.home.count}</p>
  <h1>{ctx.home.heading}</h1>
  {#if ctx.home.has_filter}
    <p class="t-sub">Showing filtered stories. <a href="/">Clear filters</a></p>
  {/if}
</section>
{#if ctx.home.empty}
  <div class="t-empty">
    <h2>Nothing here yet</h2>
    <p>Try a different search, or publish the first story.</p>
  </div>
{:else}
  <section class="t-grid">
    {#each ctx.home.stories as story}
      <article class="t-card">
        {#if story.cover_image != ""}<a class="t-cover" href="{story.href}"><img src="{story.cover_image}" alt="" /></a>{/if}
        <p class="t-meta"><a href="{story.author_href}">{story.author_name}</a> · {story.date} · {story.read_time}</p>
        <h2><a href="{story.href}">{story.title}</a></h2>
        <p class="t-excerpt">{story.excerpt}</p>
        <p class="t-tags">{story.tags_text}</p>
      </article>
    {/each}
  </section>
{/if}
{#if ctx.home.has_prev || ctx.home.has_next}
  <nav class="t-pager">
    {#if ctx.home.has_prev}<a href="{ctx.home.prev_href}">Newer stories</a>{/if}
    <span>{ctx.home.page_label}</span>
    {#if ctx.home.has_next}<a href="{ctx.home.next_href}">Older stories</a>{/if}
  </nav>
{/if}
</template>

<template name="story">
<article class="t-story">
  {#if ctx.story.draft}<p class="t-banner">{ctx.story.draft_banner}</p>{/if}
  <header class="t-story-head">
    <p class="t-kicker">{ctx.story.date} · {ctx.story.read_time}</p>
    <h1>{ctx.story.title}</h1>
    {#if ctx.story.subtitle != ""}<p class="t-dek">{ctx.story.subtitle}</p>{/if}
    <p class="t-byline"><a href="{ctx.story.author_href}">{ctx.story.author_name}</a>{#if ctx.story.can_comment}<a class="t-edit" href="{ctx.story.edit_href}">Edit</a>{/if}</p>
    {#if ctx.story.cover_image != ""}<img class="t-story-cover" src="{ctx.story.cover_image}" alt="Cover image" />{/if}
    <p class="t-tags">{#each ctx.story.tags as tag}<a href="{tag.href}">#{tag.name}</a> {/each}</p>
  </header>
  <div class="t-story-body">{@html ctx.story.body_html}</div>
  {#if ctx.story.can_react}
    <div class="t-react">
      <slot name="clap" />
      <slot name="bookmark" />
    </div>
  {/if}
  <slot name="comments" />
</article>
</template>

<template name="profile">
<section class="t-profile">
  <div class="t-avatar">{ctx.profile.initial}</div>
  <div>
    <h1>{ctx.profile.display_name}</h1>
    <p class="t-muted">{ctx.profile.handle_text} · {ctx.profile.joined_text}</p>
    <p>{ctx.profile.bio != "" ? ctx.profile.bio : "Writer on " + ctx.site.name + "."}</p>
  </div>
</section>
<h2 class="t-section-title">Published stories</h2>
{#if ctx.profile.empty}
  <p class="t-muted">No published stories yet.</p>
{:else}
  <section class="t-grid">
    {#each ctx.profile.stories as story}
      <article class="t-card">
        <p class="t-meta">{story.date} · {story.read_time}</p>
        <h2><a href="{story.href}">{story.title}</a></h2>
        <p class="t-excerpt">{story.excerpt}</p>
      </article>
    {/each}
  </section>
{/if}
</template>

<template name="tag">
<header class="t-hero">
  <p class="t-kicker">Topic · {ctx.tag.count_text}</p>
  <h1>#{ctx.tag.name}</h1>
  <p class="t-sub">{ctx.tag.description}</p>
</header>
{#if ctx.tag.empty}
  <div class="t-empty"><h2>No stories tagged #{ctx.tag.name} yet</h2></div>
{:else}
  <section class="t-grid">
    {#each ctx.tag.stories as story}
      <article class="t-card">
        <p class="t-meta">{story.date} · {story.read_time}</p>
        <h2><a href="{story.href}">{story.title}</a></h2>
        <p class="t-excerpt">{story.excerpt}</p>
      </article>
    {/each}
  </section>
{/if}
</template>

<style>
:root { color-scheme: light; }
* { box-sizing: border-box; }
body { margin: 0; background: var(--paper); color: var(--ink); font-family: var(--font-body); }
a { color: inherit; }
.t-page { min-height: 100vh; display: flex; flex-direction: column; }
.t-header { display: flex; flex-wrap: wrap; align-items: center; gap: 18px; padding: 18px clamp(16px, 4vw, 48px); border-bottom: 2px solid var(--line); background: var(--paper); }
.t-brand { font: 700 22px var(--font-display); text-decoration: none; letter-spacing: -0.02em; }
.t-nav { display: flex; gap: 14px; flex-wrap: wrap; margin-left: auto; }
.t-nav-link { font: 600 12px var(--font-mono); text-transform: uppercase; letter-spacing: .08em; text-decoration: none; padding-bottom: 2px; border-bottom: 2px solid transparent; }
.t-nav-link.is-active { border-bottom-color: var(--red); }
.t-search { display: flex; gap: 6px; margin: 0; }
.t-search input { height: 34px; border: 2px solid var(--line); background: var(--paper); padding: 0 10px; font: 14px var(--font-body); width: 150px; }
.t-search button { height: 34px; border: 2px solid var(--line); background: var(--ink); color: var(--paper); font: 700 11px var(--font-mono); text-transform: uppercase; padding: 0 12px; cursor: pointer; }
.t-main { flex: 1; width: min(1180px, 100%); margin: 0 auto; padding: clamp(24px, 4vw, 52px) clamp(16px, 4vw, 48px); }
.t-hero { margin-bottom: 30px; }
.t-kicker { font: 700 11px var(--font-mono); text-transform: uppercase; letter-spacing: .1em; color: var(--red); margin: 0 0 8px; }
.t-hero h1 { font: 700 clamp(32px, 5vw, 56px) var(--font-display); letter-spacing: -0.03em; margin: 0 0 10px; }
.t-sub { color: var(--muted); margin: 0; }
.t-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(280px, 1fr)); gap: 22px; }
.t-card { border: 2px solid var(--line); background: var(--paper); padding: 20px; box-shadow: 4px 4px 0 var(--ink); }
.t-card h2 { font: 700 24px/1.15 var(--font-display); margin: 0 0 10px; }
.t-card h2 a { text-decoration: none; }
.t-cover img { width: 100%; aspect-ratio: 16/9; object-fit: cover; border: 2px solid var(--line); margin-bottom: 14px; display: block; }
.t-meta { font: 12px var(--font-mono); color: var(--muted); margin: 0 0 10px; }
.t-meta a { text-decoration: none; color: var(--ink); font-weight: 700; }
.t-excerpt { margin: 0 0 12px; line-height: 1.55; color: #2b2a25; }
.t-tags { font: 12px var(--font-mono); color: var(--muted); margin: 0; }
.t-tags a { text-decoration: none; margin-right: 8px; }
.t-pager { display: flex; align-items: center; justify-content: space-between; gap: 14px; margin-top: 30px; font: 12px var(--font-mono); text-transform: uppercase; }
.t-pager a { border: 2px solid var(--line); padding: 8px 12px; text-decoration: none; box-shadow: 3px 3px 0 var(--ink); }
.t-empty { border: 2px dashed var(--line); padding: 34px; text-align: center; }
.t-story { max-width: 760px; margin: 0 auto; }
.t-story-head h1 { font: 700 clamp(34px, 5vw, 58px)/1.05 var(--font-display); letter-spacing: -0.03em; margin: 0 0 12px; }
.t-dek { font-size: 21px; line-height: 1.45; color: var(--muted); margin: 0 0 16px; }
.t-byline { font: 13px var(--font-mono); margin: 0 0 18px; }
.t-byline a { text-decoration: none; font-weight: 700; }
.t-edit { margin-left: 12px; color: var(--blue); }
.t-story-cover { width: 100%; border: 2px solid var(--line); box-shadow: 5px 5px 0 var(--ink); margin: 0 0 26px; display: block; }
.t-story-body { font-size: 19px; line-height: 1.75; }
.t-story-body img { max-width: 100%; height: auto; border: 2px solid var(--line); }
.t-story-body h2 { font: 700 30px var(--font-display); margin: 32px 0 12px; }
.t-story-body h3 { font: 700 22px var(--font-display); margin: 26px 0 10px; }
.t-story-body blockquote { margin: 22px 0; padding: 4px 18px; border-left: 4px solid var(--red); color: var(--muted); }
.t-story-body pre { background: var(--ink); color: var(--paper); padding: 16px; overflow-x: auto; font-family: var(--font-mono); font-size: 14px; }
.t-react { display: flex; align-items: center; gap: 14px; margin: 38px 0 24px; padding: 18px 0; border-top: 2px solid var(--line); border-bottom: 2px solid var(--line); }
.clap-controls { display: flex; align-items: center; gap: 10px; }
.clap-btn, .bookmark-btn { height: 40px; border: 2px solid var(--line); background: var(--paper); color: var(--ink); font: 700 12px var(--font-mono); text-transform: uppercase; padding: 0 14px; cursor: pointer; box-shadow: 3px 3px 0 var(--ink); }
.clap-btn.is-clapped { background: var(--ochre); }
.clap-btn.is-maxed { opacity: .75; }
.bookmark-form { margin-left: auto; }
.bookmark-btn.is-bookmarked { background: var(--blue); color: var(--paper); }
.comments { margin-top: 32px; }
.comments-heading { font: 700 26px var(--font-display); margin: 0 0 16px; }
.comment-form { display: flex; flex-direction: column; gap: 10px; margin-bottom: 24px; }
.comment-input { width: 100%; min-height: 90px; border: 2px solid var(--line); background: var(--paper); padding: 10px 12px; font: 16px/1.5 var(--font-body); }
.comment-actions { display: flex; justify-content: flex-end; }
.comment-submit { height: 38px; border: 2px solid var(--line); background: var(--ink); color: var(--paper); font: 700 12px var(--font-mono); text-transform: uppercase; padding: 0 16px; cursor: pointer; }
.comment-item { border-top: 2px solid var(--line); padding: 14px 0; }
.comment-item.is-reply { margin-left: calc(var(--comment-depth, 0) * 22px); }
.comment-reply { margin-top: 8px; }
.comment-reply-toggle { font: 700 11px var(--font-mono); text-transform: uppercase; cursor: pointer; }
.comment-meta { display: flex; align-items: center; gap: 8px; font: 12px var(--font-mono); margin-bottom: 6px; }
.comment-author { font-weight: 700; text-decoration: none; }
.comment-body { margin: 0; line-height: 1.55; }
.comment-hide-form { display: inline; }
.comment-hide { border: 0; background: transparent; font: 700 11px var(--font-mono); text-transform: uppercase; color: var(--red); cursor: pointer; }
.comment-signin { font: 13px var(--font-mono); }
.t-profile { display: flex; gap: 20px; align-items: center; margin-bottom: 30px; }
.t-avatar { width: 76px; height: 76px; flex: 0 0 auto; display: grid; place-items: center; background: var(--blue); color: var(--paper); font: 700 34px var(--font-display); border: 2px solid var(--line); box-shadow: 4px 4px 0 var(--ink); }
.t-profile h1 { font: 700 38px var(--font-display); margin: 0 0 4px; letter-spacing: -0.02em; }
.t-muted { color: var(--muted); }
.t-section-title { font: 700 24px var(--font-display); margin: 0 0 16px; }
.t-footer { display: flex; justify-content: space-between; gap: 14px; flex-wrap: wrap; padding: 18px clamp(16px, 4vw, 48px); border-top: 2px solid var(--line); font: 12px var(--font-mono); }
.t-footer a { font-weight: 700; }
.t-banner { border: 2px solid var(--ink); background: var(--ochre); padding: 10px 12px; font: 600 13px var(--font-mono); }
</style>
`

cli_write_sample :: proc(dir, slug, name: string) -> string {
	if mk := os.make_directory_all(theme_path_join(dir, "assets")); mk != nil do return "cannot create theme directory"
	manifest := strings.concatenate([]string{
		"[theme]\n",
		"api = 1\n",
		"slug = \"", slug, "\"\n",
		"name = \"", name, "\"\n",
		"version = \"0.1.0\"\n",
		"description = \"A custom Muninn theme.\"\n\n",
		"[tokens]\n",
		"paper = \"#f3f0e7\"\n",
		"paper-2 = \"#e9e4d5\"\n",
		"ink = \"#0d0d0b\"\n",
		"red = \"#e4402a\"\n",
		"blue = \"#1e3ae0\"\n",
		"ochre = \"#f7c41a\"\n",
		"muted = \"#5a574d\"\n",
		"line = \"#0d0d0b\"\n",
		"font-display = \"'Space Grotesk', 'Helvetica Neue', Arial, sans-serif\"\n",
		"font-body = \"Georgia, 'Times New Roman', serif\"\n",
		"font-mono = \"'JetBrains Mono', ui-monospace, monospace\"\n",
	}, context.allocator)
	if err := os.write_entire_file(theme_path_join(dir, "theme.toml"), transmute([]u8)manifest); err != nil do return "cannot write theme.toml"
	sample, _ := strings.replace_all(CLI_THEME_SAMPLE, "__SLUG__", slug)
	sample, _ = strings.replace_all(sample, "__NAME__", name)
	if err := os.write_entire_file(theme_path_join(dir, "theme.hg"), transmute([]u8)sample); err != nil do return "cannot write theme.hg"
	return ""
}

cli_theme_init :: proc(args: []string) -> bool {
	if len(args) < 4 {
		fmt.eprintln("muninn theme init: missing directory")
		return false
	}
	dir := args[3]
	name := cli_basename(dir)
	slug := cli_slugify(cli_basename(dir))
	for i := 4; i < len(args); i += 1 {
		if args[i] == "--name" && i + 1 < len(args) {
			name = args[i + 1]
			i += 1
		} else if args[i] == "--slug" && i + 1 < len(args) {
			slug = cli_slugify(args[i + 1])
			i += 1
		}
	}
	if !theme_slug_valid(slug) do slug = "my-theme"
	if err := cli_write_sample(dir, slug, name); len(err) > 0 {
		fmt.eprintfln("muninn theme init: %s", err)
		return false
	}
	fmt.printfln("Theme scaffolded in %s\n  theme.toml\n  theme.hg\n  assets/", dir)
	return true
}

cli_theme_check :: proc(dir: string) -> bool {
	data, err := theme_load_dir(dir)
	if len(err) > 0 {
		fmt.eprintfln("theme check failed: %s", err)
		return false
	}
	fmt.printfln("theme check: OK — %s (%s) v%s, %d assets, %d style blocks", data.manifest.slug, data.manifest.name, data.manifest.version, len(data.assets), len(compile_template_file(data.template_source).styles))
	return true
}

cli_theme_pack :: proc(args: []string) -> bool {
	if len(args) < 4 {
		fmt.eprintln("muninn theme pack: missing directory")
		return false
	}
	dir := args[3]
	out_path := ""
	level := 6
	for i := 4; i < len(args); i += 1 {
		if (args[i] == "-o" || args[i] == "--out" || args[i] == "--output") && i + 1 < len(args) {
			out_path = args[i + 1]
			i += 1
		} else if args[i] == "--level" && i + 1 < len(args) {
			level = atoi_simple(args[i + 1])
			if level < 0 || level > 9 do level = 6
			i += 1
		}
	}
	if len(out_path) == 0 {
		_, err := theme_load_dir(dir)
		if len(err) > 0 {
			fmt.eprintfln("theme pack failed: %s", err)
			return false
		}
		data, _ := theme_load_dir(dir)
		out_path = fmt.aprintf("%s-%s.tar.gz", data.manifest.slug, data.manifest.version)
	}
	if err := theme_pack_dir(dir, out_path, level); len(err) > 0 {
		fmt.eprintfln("theme pack failed: %s", err)
		return false
	}
	fmt.printfln("packed %s", out_path)
	return true
}

cli_theme_install :: proc(args: []string) -> bool {
	if len(args) < 4 {
		fmt.eprintln("muninn theme install: missing path")
		return false
	}
	path := args[3]
	activate := false
	for i := 4; i < len(args); i += 1 {
		if args[i] == "--activate" do activate = true
	}
	slug, err := theme_install_path(path)
	if len(err) > 0 {
		fmt.eprintfln("theme install failed: %s", err)
		return false
	}
	fmt.printfln("installed theme %s", slug)
	if activate {
		if !setting_put("public_theme", slug) {
			fmt.eprintln("theme installed but activation failed")
			return false
		}
		fmt.printfln("active public theme: %s", slug)
	}
	return true
}

cli_theme_list :: proc() -> bool {
	active := public_theme()
	fmt.println("Built-in themes:")
	for slug in ([]string{"neobrutalism", "swiss", "marathon"}) {
		mark := slug == active ? " *" : ""
		fmt.printfln("  %s — %s%s", slug, theme_builtin_label(slug), mark)
	}
	recs := theme_list_installed()
	any := false
	for rec in recs {
		if !any {
			fmt.println("Installed themes:")
			any = true
		}
		mark := rec.slug == active ? " *" : ""
		fmt.printfln("  %s — %s v%s%s", rec.slug, rec.name, rec.version, mark)
	}
	if !any do fmt.println("Installed themes: (none)")
	return true
}

cli_theme_preview :: proc(args: []string) -> bool {
	if len(args) < 4 {
		fmt.eprintln("muninn theme preview: missing directory")
		os.exit(1)
	}
	dir := args[3]
	port := "8095"
	for i := 4; i < len(args); i += 1 {
		if (args[i] == "--port" || args[i] == "-p") && i + 1 < len(args) {
			port = args[i + 1]
			i += 1
		}
	}
	abs_dir := dir
	if a, err := os.get_absolute_path(dir, context.allocator); err == nil do abs_dir = a
	data, lerr := theme_load_dir(abs_dir)
	if len(lerr) > 0 {
		fmt.eprintfln("theme preview failed: %s", lerr)
		os.exit(1)
	}
	_ = os.set_env("MUNINN_THEME_DEV", abs_dir)
	_ = os.set_env("MUNINN_PUBLIC_THEME", data.manifest.slug)
	_ = os.set_env("HUGINN_PORT", port)
	// Let the generated main parse the preview port from argv.
	preview_args := make([]string, 2, context.allocator)
	preview_args[0] = os.args[0]
	preview_args[1] = port
	os.args = preview_args
	fmt.printfln("Previewing theme %s (%s) from %s on http://127.0.0.1:%s/", data.manifest.slug, data.manifest.name, abs_dir, port)
	return false
}

cli_theme_activate :: proc(slug: string) -> bool {
	if !theme_exists(slug) {
		fmt.eprintfln("theme activate: unknown theme %q", slug)
		return false
	}
	normalized := normalize_public_theme(slug)
	if !setting_put("public_theme", normalized) {
		fmt.eprintln("theme activate: could not save setting")
		return false
	}
	fmt.printfln("active public theme: %s", normalized)
	return true
}

cli_user_reset_password :: proc(args: []string) -> bool {
	if len(args) < 5 {
		fmt.eprintln("usage: muninn user reset-password <username> <new-password>")
		return false
	}
	username := strings.trim_space(args[3])
	new_password := args[4]
	db_path_resolved := db_path()
	user, ok := find_user_by_username(username)
	if !ok {
		fmt.eprintfln("muninn user reset-password: user %q not found in %s (set MUNINN_DB or run with the service environment)", username, db_path_resolved)
		return false
	}
	if len(new_password) < PASSWORD_MIN_LENGTH {
		fmt.eprintfln("muninn user reset-password: password must be at least %d characters", PASSWORD_MIN_LENGTH)
		return false
	}
	stmt := db_prepare("UPDATE users SET password_hash = ?1 WHERE id = ?2")
	if stmt == nil {
		fmt.eprintln("muninn user reset-password: database error")
		return false
	}
	stmt_bind_text(stmt, 1, make_password_record(new_password))
	_ = sqlite3_bind_int64(stmt, 2, user.id)
	step := sqlite3_step(stmt)
	_ = sqlite3_finalize(stmt)
	if step != SQLITE_DONE {
		fmt.eprintln("muninn user reset-password: could not update password")
		return false
	}
	revoke_user_sessions(user.id)
	record_audit(user.id, "password_change", "user", user.id)
	fmt.printfln("password reset for %s in %s", user.username, db_path_resolved)
	return true
}

cli_main :: proc(args: []string) -> bool {
	if len(args) < 2 do return false
	if args[1] == "user" {
		if len(args) < 3 {
			fmt.eprintln("usage: muninn user reset-password <username> <new-password>")
			return true
		}
		if args[2] != "reset-password" {
			fmt.eprintfln("muninn user: unknown command %q", args[2])
			return true
		}
		if !cli_user_reset_password(args) do os.exit(1)
		return true
	}
	if args[1] != "theme" {
		return false
	}
	if len(args) < 3 {
		fmt.println("muninn theme <init|check|pack|install|list|activate|preview> ...")
		return true
	}
	switch args[2] {
	case "init":
		if !cli_theme_init(args) do os.exit(1)
		return true
	case "check":
		if len(args) < 4 {
			fmt.eprintln("muninn theme check: missing directory")
			os.exit(1)
		}
		if !cli_theme_check(args[3]) do os.exit(1)
		return true
	case "pack":
		if !cli_theme_pack(args) do os.exit(1)
		return true
	case "install":
		if !cli_theme_install(args) do os.exit(1)
		return true
	case "list":
		if !cli_theme_list() do os.exit(1)
		return true
	case "activate":
		if len(args) < 4 {
			fmt.eprintln("muninn theme activate: missing slug")
			os.exit(1)
		}
		if !cli_theme_activate(args[3]) do os.exit(1)
		return true
	case "preview":
		_ = cli_theme_preview(args)
		return false
	case "--help", "-h", "help":
		fmt.println("muninn theme <init|check|pack|install|list|activate|preview> ...")
		return true
	}
	fmt.eprintfln("muninn: unknown theme command %q", args[2])
	return true
}
