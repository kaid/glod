# Garden

Garden is the monorepo for a pure-Odin web stack:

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
garden/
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

## Theme packages

Muninn's built-in public themes (`neobrutalism`, `swiss`, `marathon`) are embedded template packages under `muninn/themes/`. Custom themes are template-only `.tar.gz` packages stored in SQLite and can be installed from the CLI or `/workspace/settings/themes`:

```sh
cd muninn
./build/app theme init my-theme --name "My Theme"
./build/app theme check my-theme
./build/app theme pack my-theme -o my-theme-0.1.0.tar.gz
./build/app theme install my-theme-0.1.0.tar.gz --activate
./build/app theme preview my-theme --port 8095
```

## License

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
