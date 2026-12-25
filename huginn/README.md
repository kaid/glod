# Huginn

Huginn is a pure-Odin full-stack reactive web framework. It combines a fine-grained signals runtime, a sans-I/O server core, a native HTTP adapter, a `.hg` single-file component compiler, file-system routing, streaming SSR, lazy WebAssembly islands, RPC/form actions, assets, and an optional CSS pipeline through [Runes](../runes).

## Highlights

- **Pure Odin** runtime, server, compiler and native adapter
- **Signals** with scope-owned arena memory and capability-style dependency injection
- **Sans-I/O core**: HTTP parser/serializer, router, middleware, cookies, sessions and static assets
- **`.hg` SFC compiler**: `<script lang="odin">`, `<template>`, `<style>`, scoped styles, slots, forms, `{#if}` / `{#each}` / `{#await}`
- **Islands**: SSR with hydration, streaming patches, lazy Wasm loading and a strict size budget
- **GET route fragments**: soft navigation with opt-in layout refresh and layout-chain validation
- **Forms, CSRF, sessions, RPC, SSE HMR**, gzip, ETag/fingerprinted assets and link prefetch
- **Project CLI** (`huginc`): `init`, `build`, `dev`, `lsp`, `vendor`, dependency manifest/lock/local overrides
- **Build-time source includes**: JS assets support `// @include "./partial.js"` (kept as one classic script, inlined before minify/gzip); `.hg` files support `// @include` in `<script>` and `<!-- @include -->` in `<template>`
- **Runes + Andvari integration** for utility CSS and shadcn-style components
- **In-process telemetry** (`huginn:telemetry` + optional `telemetry/middleware`): fixed IDs, span ring, edge histograms, traceparent-ready request middleware

## Requirements

- [Odin](https://odin-lang.org/) `dev-2026-12` (or a compatible newer development build)
- `clang` / linker toolchain
- `sqlite3` and `libcurl` development headers when building the Muninn example app

## Build and test

```sh
odin build compiler/huginc -out:./huginc
odin test tests -vet
```

The compiler is a single native binary. In the full monorepo, `huginn/scripts/ci.sh` runs Huginn, Runes, Andvari and Muninn checks together.

## Quick start

A minimal project manifest (`huginn.toml`):

```toml
[project]
name = "myapp"
src = "src"
gen = "gen"
bin = "build/app"
port = 8085

[huginn]
collection = "huginn"
app_collection = "myapp"
app_path = "."

[runes]
content = "lib"
theme = "theme.css"
```

Build and run:

```sh
./huginc build .
./build/app 8085
```

Or use the compiler commands:

```sh
./huginc init myapp
./huginc dev .
./huginc build .
./huginc lsp
```

See `examples/` for complete example projects and `docs/` for design notes (the design document is kept out of version control in this repository).

## Repository layout

| Path | Purpose |
| --- | --- |
| `core/` | Signals, resources, binary/env helpers, form parsing, SFC-facing runtime API |
| `dom/` | Client runtime (`huginn.js` entrypoint + `dom/js/` source fragments), hydration, morphing, forms, navigation |
| `telemetry/` | Fixed-size in-process telemetry core and optional HTTP middleware |
| `runtime/` | Sans-I/O runtime loop and drivers |
| `server/` | HTTP, router, middleware, SSR, assets, sessions, RPC, form actions |
| `compiler/` | `huginc` project compiler, SFC compiler, LSP, dependency resolver |
| `drivers/` | JS and native platform drivers |
| `tests/` | Odin and Node smoke tests |
| `examples/` | Example projects and Wasm counter demo |
| `scripts/` | CI and Wasm size report helpers |

## Related projects

- **Runes** — atomic CSS engine used by Huginn's utility and theme pipeline
- **Andvari** — shadcn-style component library built on Runes
- **Muninn** — full multi-user publishing app built with Huginn, Runes and Andvari

## License

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE).
