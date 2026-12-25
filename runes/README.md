# Runes

Runes is a small atomic CSS engine written in Odin for the Huginn ecosystem. It scans source files for utility class candidates, generates only the rules that are used, supports theme tokens and shadcn-style recipes, and can be embedded in the Huginn build pipeline or run as a standalone CLI.

## Features

- Utility-first CSS generation from source candidates (`.odin`, `.hg`, `.html`)
- Theme token presets (default shadcn-style tokens + `themes/shadcn.css`)
- Recipe system for composing variant-based component classes (`rune.Recipe`, `rune.cx`)
- Safe candidate scanning that ignores comments and handles HTML/attribute fragments
- CSS-first `@theme` / `@theme inline` / `@theme <selector>` tokens (color / radius / shadow / font / spacing / breakpoint / ease / animate / leading / container families), `@utility <name> { ... }` (including `@apply`), `@custom-variant <name> <selector>;`, and `supports-[...]` variants and container query variants (`@container`, `@sm:flex`)
- Arbitrary values, arbitrary selector variants (`[&>svg]:size-4`, `[&_svg]:size-4`), `has-[...]`/`group-has-[...]`/`peer-has-[...]`, `not-*`, arbitrary `min-[...]`/`max-[...]` breakpoints, responsive prefixes and layered output
- CSS source stitching: local `@import "./partial.css";` is expanded relative to the theme file before token/utility extraction (missing/cyclic/malformed imports fail the build)
- No runtime dependency; the output is a plain CSS file

## Requirements

- [Odin](https://odin-lang.org/) `dev-2026-12` or compatible

## Build and test

```sh
mkdir -p bin
odin build cli -out:bin/rune
odin test tests -vet
```

## CLI

```sh
bin/rune build \
  --content ../andvari/components \
  --content ../andvari/andvari \
  --theme themes/shadcn.css \
  --out runes.css
```

Options:

```text
rune build [--content <dir>]... [--safelist <file>]... [--out <file>]
           [--theme <css>] [--no-preflight] [--unlayered-utilities]
           [--theme-package]
```

- `--content` / `-c` — directory to scan for class candidates (repeatable; defaults to `.`)
- `--safelist` / `-s` — file with additional class names or prefix wildcards
- `--out` / `-o` — output CSS path (default `runes.css`)
- `--theme` — append/override theme tokens from a CSS file
- `--no-preflight` — omit base preflight
- `--unlayered-utilities` — emit utilities outside the CSS layer
- `--theme-package` — compile a theme package stylesheet (no preflight/THEME_DEFAULT/core utilities)

## Odin API

Import Runes as a collection (for example `-collection:runes=../runes`):

```odin
import rune "runes:rune"

cls := rune.cx("p-2", "p-4", active ? "bg-primary" : "bg-muted")
```

See `rune/` for `cx`, recipes and merge helpers, and `build/` for the scanner and CSS generator.

## Repository layout

| Path | Purpose |
| --- | --- |
| `rune/` | Runtime merge/recipe API |
| `build/` | Scanner, rule generator, theme imports, theme tokens and CSS emitter |
| `cli/` | `rune` command-line tool |
| `themes/` | Theme token presets |
| `tests/` | Odin unit tests |

## License

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE).
