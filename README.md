# Glod

Glod is the monorepo for a pure-Odin web stack:

| Project | Description |
| --- | --- |
| [`huginn/`](huginn) | Full-stack reactive web framework: signals, sans-I/O server, `.hg` SFC compiler, streaming SSR, lazy Wasm islands, routing, forms/sessions/RPC |
| [`runes/`](runes) | Atomic CSS engine with utility scanning, theme tokens and recipes |
| [`andvari/`](andvari) | shadcn-style component library built on Huginn and Runes |
| [`muninn/`](muninn) | Multi-user publishing platform (Medium-style blog/CMS) built with Huginn, Runes and Andvari |

Each project keeps its own README, tests and (where applicable) build files. The projects are developed together and consume each other through relative path dependencies inside the monorepo.

## Requirements

- [Odin](https://odin-lang.org/) `dev-2026-12` (or compatible newer dev build)
- `clang` / linker toolchain
- `sqlite3` and `libcurl` development headers (for Muninn)
- Node.js 22+ for smoke tests
- Optional: Chromium/Helium for UI smoke tests, Docker for container builds

On macOS with Homebrew:

```sh
brew install sqlite curl node
```

## Quick start

From the repository root:

```sh
# Build and run Muninn (builds huginc from huginn/ automatically)
cd muninn
sh scripts/bootstrap.sh build .
./build/app 8090
```

Open `http://127.0.0.1:8090/` and complete `/setup`.

To build the compiler and tools directly:

```sh
(cd runes && mkdir -p bin && odin build cli -out:bin/rune)
(cd huginn && odin build compiler/huginc -out:./huginc)
(cd muninn && ../huginn/huginc build .)
```

## Project layout

```text
glod/
  huginn/     framework + compiler + server + DOM runtime
  runes/      CSS engine + CLI
  andvari/    component library + sprite + client helper
  muninn/     publishing app, themes, deployment files
  .github/    CI workflow
```

`muninn/huginn.toml` declares sibling path dependencies:

```toml
[deps]
huginn = { source = "path:../huginn" }
runes = { source = "path:../runes" }
andvari = { source = "path:../andvari" }
```

There are no external Git dependencies or lockfiles to update for the monorepo.

## Testing

Run the full cross-project suite:

```sh
bash huginn/scripts/ci.sh
```

It runs Huginn Odin tests, Runes tests + CLI, Andvari tests, builds Huginn compiler + Muninn, LSP smoke, Wasm size budget, Muninn API/theme/S3/backup/UI smokes. Set `HELIUM_BIN` to a Chromium/Chrome executable if it is not at the default macOS Helium path.

Individual suites:

```sh
(cd huginn && odin test tests -vet)
(cd runes && odin test tests -vet)
(cd andvari && odin test tests -vet -collection:runes=../runes)
(cd muninn && node tests/api_smoke.mjs ./build/app)
(cd muninn && node tests/theme_smoke.mjs ./build/app)
```

## Docker

The production image builds from the repository root so all four projects are available:

```sh
docker build -f muninn/Dockerfile -t muninn:local .
docker run -p 8080:8085 -v muninn-data:/data -v muninn-backups:/backups muninn:local
```

Or from `muninn/`:

```sh
docker compose up -d --build
```

## Themes

Muninn's public themes are compile-time packages: built-in themes (`neobrutalism`, `swiss`, `marathon`) live under `muninn/themes/`, and external projects register additional themes from compile-time extension packages via `register_embedded_theme`. A theme package may ship `theme.toml`, `theme.hg`, `theme.css` and a theme-owned `theme.js` asset. There is no runtime theme upload, SQLite theme storage, theme-pack CLI, or filesystem dev override; activate a compiled theme from `/workspace/settings/themes`. For S3/QingStor + CDN delivery, set `MUNINN_THEME_CDN_BASE` (or rely on the object-storage public base) and run `./build/app assets sync` to upload content-versioned theme CSS/JS/assets before serving. For S3/QingStor + CDN delivery, set `MUNINN_THEME_CDN_BASE` (or rely on the object-storage public base) and run `./build/app assets sync` to upload content-versioned theme CSS/JS/assets before serving.

## License

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
