# Andvari

Andvari is a shadcn-style component library for Huginn, built with [Runes](../runes) utility classes and recipes. Components are `.hg` single-file components with server-rendered markup, progressive hydration and a small vanilla JS helper for interactive primitives.

## Components

`alert`, `avatar`, `badge`, `button`, `card`, `checkbox`, `combobox`, `command`, `date_time_picker`, `date_time_range_picker`, `dialog`, `dropdown`, `empty_state`, `icon`, `input`, `input_group`, `label`, `pagination`, `popover`, `search_input`, `select`, `select_item`, `sheet`, `skeleton`, `switch`, `table` + table parts, `tabs`, `tag_input`, `textarea`, `toast`, `tooltip`.

## Features

- Component styling expressed as Runes utility classes and recipes (`andvari/recipes.odin`)
- Minimal component `<style>` blocks only for things utilities cannot express (dialog backdrop/keyframes, details markers, hidden panels, sibling selectors)
- Inline SVG sprite (`icons/andvari.svg`) with a small `Icon` component
- Progressive enhancement script `ui/andvari.js` (modular fragments under `ui/partials/`, inlined by Huginc `// @include`) for dialogs, sheets, selects, comboboxes, dropdowns, date pickers, command palette and tooltips
- No native `<select>` elements; custom shadcn-style Select/Combobox

## Requirements

- [Odin](https://odin-lang.org/) `dev-2026-12` or compatible
- [Runes](../runes) available as a `runes` collection
- [Huginn](../huginn) for `.hg` compilation and runtime

## Build and test

```sh
odin test tests -vet -collection:runes=../runes
```

Use Andvari from a Huginn project by adding it to `huginn.toml`:

```toml
[deps]
andvari = { source = "path:../andvari" }
```

Huginn's dependency resolver registers `components/` as a component path, `andvari/` for Runes content scanning, and `andvari` as a collection.

## Usage

```hg
<Button label="Publish" type="submit" />
<Input name="email" placeholder="you@example.com" />
<Select id="theme" name="public_theme" value={ctx.theme} label={ctx.theme_label}>
	<SelectItem value="neobrutalism" selected={ctx.theme == "neobrutalism"}>Neobrutalism</SelectItem>
</Select>
```

Interactive primitives rely on the sprite and JS helper. In Muninn these are served as versioned static assets; for a custom app, copy or serve `ui/andvari.js` and `icons/andvari.svg` and include the script on pages that use them.

## Repository layout

| Path | Purpose |
| --- | --- |
| `components/` | `.hg` component implementations |
| `andvari/recipes.odin` | Class recipe helpers |
| `ui/andvari.js` | Client-side behavior for interactive components |
| `icons/andvari.svg` | Icon sprite |
| `tools/` | Sprite build helper |
| `tests/` | Odin tests |

## License

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE).
