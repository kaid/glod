# Muninn

Muninn is a multi-user publishing platform (Medium-style blog/CMS) built entirely with [Huginn](../huginn), [Runes](../runes) and [Andvari](../andvari). It compiles to a single native binary with embedded client runtime, Wasm islands and static assets.

## Features

- Multi-user accounts, roles (admin / editor / author), invites, email verification, password reset and SMTP outbox
- Story editor with rich WYSIWYG, autosave, revisions, editorial workflow, scheduling, co-authors, notes, cover uploads and media library (filesystem or S3-compatible)
- Public front end: feed, stories, tags, search, claps, bookmarks, nested comments, reports, RSS and sitemap (public profile pages are retired; extensions can add custom routes under `/u/*`)
- Server-rendered home tag filter: `tags`/`tag_mode` query state + `X-Huginn-Fragment` home updates (OR/AND, preserved URL/share state, `#latest` scroll anchor)
- Workspace admin: dashboard, stories, media, comments moderation, reports, tags, users/roles, audit log, notifications and settings
- Public themes: built-in **Neobrutalism**, **Swiss Grid · Bauhaus** and **Marathon Acid Brutalism**, plus compile-time theme packages registered by extensions; theme-owned `theme.js` assets are staged with the theme package
- Extension plugin hooks: compile-time extensions can register story/content modules, routes, middleware, path resolvers/permalinks, theme slots (`register_theme_slot`), theme scripts (`register_theme_script`) and workspace plugin pages/nav (`register_workspace_page`)
- Plugin SFC components: any `.hg` file under a compile-time extension directory is compiled by `huginc` as an SSR-only plugin component; see **Plugin SFC components** below
- Site branding under **Workspace → Settings → Branding**: custom logo and favicon can be uploaded to `/uploads` or set by URL; themes read `app.site_logo_url()` / `app.site_favicon_href()`, manifest `logo`/`icon` assets are theme defaults, and the app generates an initial-based SVG icon at `/site-icon.svg` when nothing is configured
- SQLite-backed settings, sessions and full-text search (FTS5)
- Single native binary; production Dockerfile, systemd units, backup/restore scripts

## Requirements

- [Odin](https://odin-lang.org/) `dev-2026-12` or compatible
- `clang`, `libsqlite3-dev`, `libcurl4-openssl-dev`, `zlib1g-dev`
- Node.js (for smoke tests)
- Optional: `sqlite3` CLI, Docker, Helium/Chromium for UI smoke tests

## Quick start (monorepo)

From the monorepo root (with `huginn/`, `runes/`, `andvari/`, `muninn/` as siblings):

```sh
cd muninn
sh scripts/bootstrap.sh build .
./build/app 8090
```

`scripts/bootstrap.sh` builds `huginc` from `../huginn` into `.huginn/bin` if needed, then runs `huginc build .`. The project manifest uses sibling path dependencies:

```toml
[deps]
huginn = { source = "path:../huginn" }
runes = { source = "path:../runes" }
andvari = { source = "path:../andvari" }
```

Open `http://127.0.0.1:8090/` and complete `/setup` to create the admin account and initial settings.

## Configuration

`muninn.toml` is a **bootstrap** config file, written by `/setup`:

- `db` — SQLite database path (default `muninn.db`)
- `uploads` — upload directory (default `uploads`)
- `storage_backend` — `filesystem`, `s3` or `qingstor`
- S3 credentials/endpoint/bucket/region/prefix/public base
- Locale: `MUNINN_LOCALE=zh-CN` (or `en`) overrides the site language setting.
- Theme CDN: set `MUNINN_THEME_CDN_BASE=https://cdn.example.com` (left unset, theme assets are served by the app; set it explicitly to the CDN base, e.g. `https://static.exound.com`). Run `muninn assets sync` to upload content-versioned built-in theme packages (`/theme-packages/<slug>.<hash>.css|js`) and embedded theme assets (`/themes/<slug>/<hash>/theme.css|theme.js|...`) to the S3/QingStor bucket; rendered HTML then uses CDN URLs instead of app-relative paths. Without a CDN base, the embedded app serves the same assets directly.
- QingStor: set `storage_backend = "qingstor"` (or `MUNINN_STORAGE_BACKEND=qingstor`, or exporting `QINGSTOR_ACCESS_KEY` auto-selects it). Legacy Exound env vars are supported directly: `QINGSTOR_ACCESS_KEY`, `QINGSTOR_SECRET_KEY`, `QINGSTOR_BUCKET`, `QINGSTOR_ZONE` (default `pek3b`), `QINGSTOR_HOST` (public CDN base), optional `QINGSTOR_ENDPOINT` / `QINGSTOR_PREFIX`. The default endpoint is `https://s3.<zone>.qsstor.com` with path-style SigV4 and the zone as the signing region; standard `MUNINN_S3_*` env vars override those values.

Site settings (site name, tagline, description, base URL, comments, prefetch, registration mode, public theme, SMTP credentials) live in the SQLite `settings` table and are managed from the workspace UI. Environment variables override both, for example:

```sh
MUNINN_CONFIG=muninn.toml
MUNINN_DB=muninn.db
MUNINN_UPLOADS=uploads
MUNINN_BASE_URL=https://example.com
MUNINN_SITE_NAME=Muninn
MUNINN_PUBLIC_THEME=neobrutalism
MUNINN_REGISTRATION_MODE=open
```

`muninn.toml` itself is gitignored and never committed.

If you forget the local admin password, reset it from the CLI:

```sh
./build/app user reset-password <username> <new-password>
```

The command updates the Argon2id password hash and revokes that user's sessions.

### In-process telemetry

Set `MUNINN_TELEMETRY=1` to enable Huginn's fixed-size in-process telemetry
(operation IDs, span ring, topology edge histograms and tail traces). Admin users
can open `/workspace/settings/telemetry` for the Trace explorer UI (topology +
trace waterfall + inspector); the read-only snapshot endpoint is
`/workspace/settings/telemetry/data` and is admin-guarded. Telemetry stays in
memory and never writes to the business SQLite database.

## Internationalization

Muninn ships a lightweight server-side i18n layer (`app.tr(locale, "English source string")`) with a Simplified Chinese (`zh-CN`) catalog covering navigation, authentication, account settings, workspace chrome and common admin/settings labels. Set the site language from **Workspace → Settings → General → Site language**, or force it with `MUNINN_LOCALE=zh-CN`; the choice is stored in the SQLite `settings` table (`locale`) and sets `<html lang="...">` on public pages. Missing keys fall back to the original English string, and extensions/themes can call the same helper. Interactive SFC pages receive already-translated props so the Wasm bundle does not need to ship the catalog.


## Plugin SFC components

Extensions no longer need to assemble HTML strings in Odin. Put `.hg` components anywhere inside an extension directory (for example `ext/sidebar/components/Sidebar_Portals.hg`). Huginc discovers them automatically, compiles them as SSR-only SFC components, and registers the ones that declare a plugin target.

A plugin SFC uses the normal Huginn SFC `Props`/`State`/`setup`/`load`/`page_head` contract. It may import its own extension package through the extension's generated collection (`ext_<extension-name>:<package>`, e.g. `import side "ext_sidebar:ext"`).

**Theme slot component**

```odin
PLUGIN_SLOT :: "sidebar_portals"
PLUGIN_ORDER :: 15

Props :: struct { items: []Item, has_items: bool }
State :: struct { items: []Item, has_items: bool }

load :: proc(req: ^hg.Load_Request) -> (Props, string) { ... }
setup :: proc(ctx: ^State, props: Props) { ... }
```

The generated slot adapter provides `req.path`/`req.query` and `req.locals` entries for `path`, `query`, `page_kind`, `slot`, `story_id`, `user_id`, `uid`, `role` and `theme_slug`. `PLUGIN_SLOT` may also be a comma-separated list of slots when one component serves several placements (read `req.locals["slot"]` to branch). The component's scoped `<style>` is emitted alongside its HTML.

**Workspace view component**

```odin
PLUGIN_VIEW :: "taxonomy"       // served at /workspace/ext/taxonomy
PLUGIN_ROLE :: "staff"          // "any" | "staff" | "admin" (default "any")
PLUGIN_TITLE :: "标签分类"

Props :: struct { ... }
State :: struct { ... }

load :: proc(req: ^hg.Load_Request) -> (Props, string) { ... }
setup :: proc(ctx: ^State, props: Props) { ... }
```

Workspace view components run inside the core workspace layout. `req.locals` carries `path`, `query`, `role`, `user_id` and `uid`. Components without `PLUGIN_SLOT`/`PLUGIN_VIEW` are reusable child components. Plugin SFCs are currently SSR-only; client-side behavior stays in the extension's JS assets (loaded with the workspace/theme), and server mutations stay on the extension's registered routes.

**Module / content block renderers**

```odin
PLUGIN_MODULE_RENDER :: "exound.review_scores"   // replaces Module_Def.render at render time
PLUGIN_BLOCK_RENDER :: "exound.video_embed"      // replaces Content_Block_Def.render at render time
```

The generated module adapter passes `data_json`, `story_id`, `story_title`, `module_id`, `module_type`, `host` and `placement` via `req.locals`. The content-block adapter passes `data_json`, `story_id`, `block_id` and `block_type`. Extensions still register the module/block definition (id, fields, validation) normally; the plugin component overrides its renderer without HTML string builders.

## Themes

Themes are compile-time assets: built-in themes ship under `themes/` (`neobrutalism`, `swiss`, `marathon`; Swiss and Marathon extend Neobrutalism), and external projects register additional themes from compile-time extension packages via `register_embedded_theme`:

```text
my-theme/
  theme.toml      # [theme] api=1, slug, name, version, description, extends, poster, icon, icon_dark, logo, logo_dark; [tokens]
  theme.hg        # named <template> fragments: layout, home, story, tag (transitional)
  theme.js        # optional theme-owned client script (staged as /theme-packages/<slug>.js; extends inherits parent JS)
  assets/         # optional static assets (passed to register_embedded_theme; embedded themes may also ship theme.js here)
```

Theme manifests may declare `icon`, `icon_dark`, `logo` and/or `logo_dark` relative asset paths (files passed to `register_embedded_theme`, e.g. `brand/icon.svg`); these are served under `/themes/<slug>/<hash>/<path>` and used as the theme default favicon/logo until an admin overrides them in Settings → Branding. `icon_dark` supplies a `prefers-color-scheme: dark` favicon variant; logo images invert automatically under themes with an ink/dark mode.

Theme pages can migrate incrementally from legacy `theme.hg` fragments to Huginn SFC components. Add the component directory via `[huginn] component_paths`, declare `THEME_SLUG :: "<slug>"` and `THEME_PAGE :: "home|story|tag|page"` in the component script, and implement the normal SFC `load`/`setup`/`page_head` contract (plus optional `theme_ok`); Huginc compiles it into the binary and registers it with `huginn:server`, and the theme renderer uses it in place of that named fragment (the legacy layout wraps it until the layout itself is migrated). Themes ultimately become SFC-only components; legacy `.hg` fragments are transitional. Theme-specific client behavior belongs in each theme's own `theme.js` asset or in SFC event handlers/signals rather than a shared public script, and interactive host controls use framework slots (`clap`, `bookmark`, `comments`, `search-dialog`, etc.). Compile-time extensions can add Odin logic, theme slots and scripts alongside a theme.

Administrators activate any available theme from `/workspace/settings/themes` (or the General settings page). There is no runtime upload/install, no SQLite theme storage and no `MUNINN_THEME_DEV` filesystem override.

## Deploy

The production Dockerfile builds from the **monorepo root** so the sibling projects are available:

```sh
# from monorepo root
docker build -f muninn/Dockerfile -t muninn:local .
docker run -p 8080:8085 -v muninn-data:/data -v muninn-backups:/backups muninn:local
```

Or with Compose from `muninn/`:

```sh
docker compose up -d --build
```

`deploy/` contains systemd units, backup timer and an environment example. `scripts/backup.sh` and `scripts/restore.sh` perform consistent SQLite + uploads backups.

## Tests

```sh
node tests/api_smoke.mjs ./build/app
node tests/theme_smoke.mjs ./build/app
node tests/storage_s3_test.mjs ./build/app
sh tests/backup_smoke.sh
node tests/telemetry_smoke.mjs ./build/app
node tests/analytics_smoke.mjs ./build/app
node tests/extensions_smoke.mjs ./build/app
node tests/ui_smoke.mjs ./build/app   # requires Helium or HELIUM_BIN=<chromium path>
scripts/visual_diff.sh --update tests/shots-baseline  # capture screenshot baseline
scripts/visual_diff.sh tests/shots-baseline           # compare current UI against baseline (2% RMSE default; auto-skips other platforms unless VISUAL_ALLOW_PLATFORM_DIFF=1)
scripts/release.sh                                    # build + visual regression before release
scripts/release.sh --deploy oulu0r                    # build + visual regression + Linux Docker deploy
```

## Repository layout

| Path | Purpose |
| --- | --- |
| `lib/` | Server-side app logic: SQLite schema, auth, stories, settings, themes, email, storage |
| `src/` | `.hg` routes: public pages, auth, workspace, API endpoints, fragments |
| `src/public/` | Client JS entrypoints; modular source fragments live under `src/js/` and are inlined at build time via `// @include` |
| `src/workspace/stories/` | `stories.hg` script fragments inlined via `// @include` |
| `themes/` | Built-in embedded template theme packages |
| `theme.css`, `styles/` | Shared public/base/editorial CSS compiled by Runes (`theme.css` stitches `styles/*.css` with `@import`); built-in theme CSS lives under `themes/<slug>/theme.css` |
| `packages/workspace/` | Workspace-only Runes theme package (CSS split under `styles/*.css`) |
| `deploy/`, `Dockerfile`, `docker-compose.yml` | Deployment artifacts |
| `scripts/` | Bootstrap, backup and restore scripts |
| `tests/` | API, theme, storage, backup and UI smoke tests |

## License

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE).

## Native TLS and certificates

Huginn's native server can terminate TLS directly (OpenSSL memory BIOs, no reverse proxy required):

- `HUGINN_TLS_CERT` / `HUGINN_TLS_KEY`: PEM fullchain and private key paths. When both are set the adapter serves HTTPS and keeps the OpenSSL context updated when the files change on disk (5-second mtime check, no restart).
- `HUGINN_HTTP_PORT`: optional plain HTTP listener that returns `301` to the HTTPS URL.
- Build/link dependency: `libssl-dev` at build time and `libssl3` at runtime.

Exound's `ext/certs` extension handles Let's Encrypt with a built-in in-process ACME v2 client (DNS-01 via Cloudflare API, OpenSSL + libcurl) as a background task, keeps state in SQLite, publishes live files under `MUNINN_CERTS_DIR/live/`, exports a fixed bundle under `MUNINN_CERTS_DIR/export/exound.com/` for manual QingCloud CDN upload, and exposes a workspace page at `/workspace/ext/certs`.
