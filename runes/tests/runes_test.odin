package tests

import "core:strings"
import "core:testing"
import rune "../rune"
import rbuild "../build"

@(test)
test_cx_merge_basics :: proc(t: ^testing.T) {
	testing.expect_value(t, rune.cx("p-2", "p-4"), "p-4")
	testing.expect_value(t, rune.cx("px-2", "p-4"), "p-4")
	testing.expect_value(t, rune.cx("p-4", "px-2"), "p-4 px-2")
	testing.expect_value(t, rune.cx("bg-red-500", "bg-primary"), "bg-primary")
	testing.expect_value(t, rune.cx("text-sm", "text-primary", "font-medium"), "text-sm text-primary font-medium")
	testing.expect_value(t, rune.cx("hover:bg-red-500", "bg-background", "hover:bg-primary"), "bg-background hover:bg-primary")
	testing.expect_value(t, rune.cx("  p-2   p-8 ", "", "rounded-md"), "p-8 rounded-md")
	testing.expect_value(t, rune.cx("shadow-md", "shadow-lg"), "shadow-lg")
	testing.expect_value(t, rune.cx("p-2", "!p-4"), "!p-4")
	testing.expect_value(t, rune.cx("w-4", "w-8"), "w-8")
	testing.expect_value(t, rune.cx("bg-primary/90", "bg-primary/50"), "bg-primary/50")
}

@(test)
test_scanner_extracts_literals_without_comments :: proc(t: ^testing.T) {
	src := `<div class="flex items-center p-4 hover:bg-primary/90 md:grid-cols-2"></div>
<script lang="odin">
import rune "runes:rune"
// "bg-red-500" in a comment should be ignored
cls := rune.cx("rounded-md", "bg-background", disabled ? "opacity-50" : "")
</script>`
	found := rbuild.scan_text(src)
	defer {
		for c in found do delete(c)
		delete(found)
	}
	contains :: proc(xs: []string, needle: string) -> bool {
		for x in xs do if x == needle do return true
		return false
	}
	testing.expect(t, contains(found, "flex"))
	testing.expect(t, contains(found, "p-4"))
	testing.expect(t, contains(found, "hover:bg-primary/90"))
	testing.expect(t, contains(found, "md:grid-cols-2"))
	testing.expect(t, contains(found, "bg-background"))
	testing.expect(t, contains(found, "opacity-50"))
	testing.expect(t, !contains(found, "bg-red-500"))
	html_src := `strings.write_string(&b, ` + "`" + `<div class="andvari-dialog-body mt-3 leading-[1.55]"><form action="/"><button class="tracking-tight">Search</button>` + "`" + `)`
	found2 := rbuild.scan_text(html_src)
	defer {
		for c in found2 do delete(c)
		delete(found2)
	}
	testing.expect(t, contains(found2, "leading-[1.55]"))
	testing.expect(t, contains(found2, "tracking-tight"))
	testing.expect(t, !contains(found2, "leading-[1.55]\"><form"))
	testing.expect(t, !contains(found2, "tracking-tight\">Search"))
}

@(test)
test_css_generation_shadcn_subset :: proc(t: ^testing.T) {
	cands := []string{
		"inline-flex", "items-center", "justify-center", "whitespace-nowrap", "rounded-md",
		"text-sm", "font-medium", "ring-offset-background", "transition-colors",
		"focus-visible:outline-none", "focus-visible:ring-2", "focus-visible:ring-ring", "focus-visible:ring-offset-2",
		"disabled:pointer-events-none", "disabled:opacity-50",
		"bg-primary", "text-primary-foreground", "hover:bg-primary/90",
		"h-10", "px-4", "py-2", "w-1/2", "border", "border-input", "rounded-full",
		"dark:bg-background", "md:grid-cols-2", "data-[state=open]:bg-accent",
		"bg-[#123456]", "-mt-2", "animate-pulse", "invisible", "not-a-real-class",
	}
	res := rbuild.generate_css(cands, rbuild.Generate_Options{preflight = true})
	css := res.css
	has :: proc(haystack, needle: string) -> bool {
		return strings.contains(haystack, needle)
	}
	testing.expect(t, res.rules >= 20)
	testing.expect(t, has(css, "@layer rune.theme, rune.base, rune.utilities;"))
	testing.expect(t, has(css, ".rounded-md {"))
	testing.expect(t, has(css, "border-radius: var(--radius-md, 0.375rem)"))
	testing.expect(t, has(css, ".hover\\:bg-primary\\/90:hover {"))
	testing.expect(t, has(css, "color-mix(in srgb, var(--primary) 90%, transparent)"))
	testing.expect(t, has(css, ".focus-visible\\:ring-2:focus-visible {"))
	testing.expect(t, has(css, "--rune-ring-w: 2px"))
	testing.expect(t, has(css, ".invisible { visibility: hidden; }"))
	testing.expect(t, has(css, ".dark .dark\\:bg-background {"))
	testing.expect(t, has(css, "@media (min-width: 48rem)"))
	testing.expect(t, has(css, "[data-state=\"open\"]"))
	testing.expect(t, has(css, "width: 50%"))
	testing.expect(t, has(css, "border-color: var(--input)"))
	testing.expect(t, has(css, "background-color: #123456"))
	testing.expect(t, has(css, "calc(-1 * (calc(var(--spacing) * 2)))"))
	testing.expect(t, !has(css, "not-a-real-class"))
}

@(test)
test_bindrune_recipes :: proc(t: ^testing.T) {
	button_variants := []rune.Recipe_Variant{
		{name = "variant", options = []rune.Recipe_Option{
			{value = "default", classes = "bg-primary text-primary-foreground"},
			{value = "outline", classes = "border border-input bg-background"},
			{value = "destructive", classes = "bg-destructive text-destructive-foreground"},
		}},
		{name = "size", options = []rune.Recipe_Option{
			{value = "sm", classes = "h-9 px-3 text-sm"},
			{value = "md", classes = "h-10 px-4 py-2"},
			{value = "lg", classes = "h-11 px-8"},
		}},
	}
	button_recipe := rune.Recipe{
		base = "inline-flex items-center justify-center rounded-md font-medium",
		variants = button_variants,
		defaults = []rune.Variant_Choice{
			{name = "variant", value = "default"},
			{name = "size", value = "md"},
		},
		compounds = []rune.Recipe_Compound{
			{conditions = []rune.Variant_Choice{{name = "variant", value = "outline"}, {name = "size", value = "sm"}}, classes = "rounded-sm"},
		},
	}

	base_class := rune.bindrune(button_recipe)
	testing.expect_value(t, base_class, "inline-flex items-center justify-center rounded-md font-medium bg-primary text-primary-foreground h-10 px-4 py-2")

	outline := rune.bindrune(button_recipe, rune.choice("variant", "outline"), rune.choice("size", "sm"))
	testing.expect_value(t, outline, "inline-flex items-center justify-center font-medium border border-input bg-background h-9 px-3 text-sm rounded-sm")

	override := rune.bindrune(button_recipe, rune.choice("variant", "destructive"), rune.choice("size", "lg"))
	testing.expect_value(t, override, "inline-flex items-center justify-center rounded-md font-medium bg-destructive text-destructive-foreground h-11 px-8")

	// Caller classes merged after the recipe override previous property groups.
	merged := rune.cx(outline, "bg-background px-6 rounded-md")
	testing.expect_value(t, merged, "inline-flex items-center justify-center font-medium border border-input h-9 text-sm bg-background px-6 rounded-md")
}

@(test)
test_unlayered_utilities_output :: proc(t: ^testing.T) {
	res := rbuild.generate_css([]string{"p-4", "hover:bg-primary/90", "md:flex"}, rbuild.Generate_Options{unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, "@layer rune.theme, rune.base;"))
	testing.expect(t, !strings.contains(res.css, "@layer rune.utilities"))
	testing.expect(t, strings.contains(res.css, ".p-4 {"))
	testing.expect(t, strings.contains(res.css, "@media (min-width: 48rem)"))
}

@(test)
test_dialog_and_utility_rules :: proc(t: ^testing.T) {
	cands := []string{
		"space-y-2", "divide-y", "divide-border", "max-w-lg", "overflow-y-auto",
		"fixed", "inset-0", "z-50", "top-1/2", "left-1/2", "-translate-x-1/2", "-translate-y-1/2",
		"scale-95", "rotate-45", "backdrop-blur-sm", "bg-black/80", "place-items-center",
		"rounded-lg", "shadow-lg", "border", "p-6", "gap-4", "duration-200",
	}
	res := rbuild.generate_css(cands, rbuild.Generate_Options{unlayered_utilities = true})
	css := res.css
	has :: proc(h, n: string) -> bool { return strings.contains(h, n) }
	testing.expect(t, has(css, ".space-y-2 > :not([hidden]) ~ :not([hidden]) {"))
	testing.expect(t, has(css, "margin-top: calc(var(--spacing) * 2)"))
	testing.expect(t, has(css, ".divide-y > :not([hidden]) ~ :not([hidden]) {"))
	testing.expect(t, has(css, ".divide-border > :not([hidden]) ~ :not([hidden]) {"))
	testing.expect(t, has(css, "border-color: var(--border)"))
	testing.expect(t, has(css, ".max-w-lg {"))
	testing.expect(t, has(css, "max-width: 32rem"))
	testing.expect(t, has(css, "overflow-y: auto"))
	testing.expect(t, has(css, "top: 50%"))
	testing.expect(t, has(css, "--rune-tx: calc(-1 * (50%))"))
	testing.expect(t, has(css, "translate: var(--rune-tx, 0) var(--rune-ty, 0)"))
	testing.expect(t, has(css, "--rune-scale: 0.95"))
	testing.expect(t, has(css, "rotate: 45deg"))
	testing.expect(t, has(css, "backdrop-filter: blur(4px)"))
	testing.expect(t, has(css, "color-mix(in srgb, #000000 80%, transparent)"))
	testing.expect(t, has(css, "place-items: center"))
	auto_res := rbuild.generate_css([]string{"ml-auto", "mt-auto", "mx-auto", "mr-auto"}, rbuild.Generate_Options{unlayered_utilities = true})
	auto_css := auto_res.css
	testing.expect(t, has(auto_css, ".ml-auto {"))
	testing.expect(t, has(auto_css, "margin-left: auto"))
	testing.expect(t, has(auto_css, "margin-top: auto"))
	testing.expect(t, has(auto_css, "margin-inline: auto"))
	testing.expect(t, has(auto_css, "margin-right: auto"))
	testing.expect(t, !has(auto_css, ".ml-auto {\n  margin: auto"))
}

@(test)
test_extra_variants_and_safelist :: proc(t: ^testing.T) {
	cands := []string{
		"max-md:flex", "motion-safe:animate-spin", "motion-reduce:hidden",
		"print:hidden", "group-focus-visible:underline", "rtl:ml-2",
		"selected:bg-primary", "aria-[expanded=true]:block", "group-open:block",
	}
	res := rbuild.generate_css(cands, rbuild.Generate_Options{unlayered_utilities = true})
	css := res.css
	has :: proc(h: string, n: string) -> bool { return strings.contains(h, n) }
	testing.expect(t, has(css, "@media (max-width: 47.999rem)"))
	testing.expect(t, has(css, "@media (prefers-reduced-motion: no-preference)"))
	testing.expect(t, has(css, "@media (prefers-reduced-motion: reduce)"))
	testing.expect(t, has(css, "@media print"))
	testing.expect(t, has(css, ".group:focus-visible"))
	testing.expect(t, has(css, "[dir=\"rtl\"]"))
	testing.expect(t, has(css, ":selected"))
	testing.expect(t, has(css, "[aria-expanded=\"true\"]"))
	testing.expect(t, has(css, ".group[open] .group-open\\:block"))

	expanded := rbuild.safelist_expand("p-*")
	defer {
		for e in expanded do delete(e)
		delete(expanded)
	}
	found4 := false
	found12 := false
	for e in expanded {
		if e == "p-4" do found4 = true
		if e == "p-12" do found12 = true
	}
	testing.expect(t, found4)
	testing.expect(t, found12)
	colors := rbuild.safelist_expand("bg-*")
	defer {
		for e in colors do delete(e)
		delete(colors)
	}
	foundPrimary := false
	for e in colors {
		if e == "bg-primary" do foundPrimary = true
	}
	testing.expect(t, foundPrimary)
	opac := rbuild.safelist_expand("opacity-*")
	defer {
		for e in opac do delete(e)
		delete(opac)
	}
	found50 := false
	for e in opac {
		if e == "opacity-50" do found50 = true
	}
	testing.expect(t, found50)
}

@(test)
test_arbitrary_selector_variants :: proc(t: ^testing.T) {
	cands := []string{
		"[&>svg]:size-4",
		"[&_svg]:size-4",
		"[&>summary::-webkit-details-marker]:hidden",
		"[&_[data-select-list]>*]:block",
		"[.parent_&]:block",
		"has-[>img]:block",
	}
	res := rbuild.generate_css(cands, rbuild.Generate_Options{unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, ">svg"))
	testing.expect(t, strings.contains(res.css, " svg"))
	testing.expect(t, strings.contains(res.css, ">summary::-webkit-details-marker"))
	testing.expect(t, strings.contains(res.css, " [data-select-list]>*"))
	testing.expect(t, strings.contains(res.css, ".parent "))
	testing.expect(t, strings.contains(res.css, ":has(>img)"))
	testing.expect(t, strings.contains(res.css, "display: none"))
}

@(test)
test_object_fit_utilities :: proc(t: ^testing.T) {
	res := rbuild.generate_css([]string{"object-cover", "object-center"}, rbuild.Generate_Options{unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, "object-fit: cover"))
	testing.expect(t, strings.contains(res.css, "object-position: center"))
}

@(test)
test_more_shadcn_variants :: proc(t: ^testing.T) {
	res := rbuild.generate_css([]string{
		"group-has-[>img]:block",
		"peer-has-[>img]:hidden",
		"not-last:mb-0",
		"not-hover:opacity-70",
		"not-data-[state=open]:hidden",
		"min-[600px]:flex",
		"max-[900px]:hidden",
	}, rbuild.Generate_Options{unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, ".group:has(>img) "))
	testing.expect(t, strings.contains(res.css, ".peer:has(>img) ~ "))
	testing.expect(t, strings.contains(res.css, ":not(:last-child)"))
	testing.expect(t, strings.contains(res.css, ":not(:hover)"))
	testing.expect(t, strings.contains(res.css, ":not([data-state=\"open\"])"))
	testing.expect(t, strings.contains(res.css, "@media (min-width: 600px)"))
	testing.expect(t, strings.contains(res.css, "@media (max-width: 900px)"))
}

@(test)
test_css_first_theme_tokens :: proc(t: ^testing.T) {
	theme := `@theme inline {
		--color-brand: #123456;
		--color-surface: var(--surface);
		--radius-md: 0.75rem;
	}
	@theme {
		--color-plain: #abcdef;
	}`
	res := rbuild.generate_css([]string{"bg-brand", "text-surface/50", "border-brand", "bg-plain"}, rbuild.Generate_Options{theme_css = theme, unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, ":root {"))
	testing.expect(t, strings.contains(res.css, "--color-brand: #123456;"))
	testing.expect(t, strings.contains(res.css, "--radius-md: 0.75rem;"))
	testing.expect(t, strings.contains(res.css, "background-color: #123456"))
	testing.expect(t, strings.contains(res.css, "color: color-mix(in srgb, var(--surface) 50%, transparent)"))
	testing.expect(t, strings.contains(res.css, "border-color: #123456"))
	testing.expect(t, strings.contains(res.css, "background-color: var(--color-plain)"))
}

@(test)
test_css_first_custom_utilities :: proc(t: ^testing.T) {
	theme := `@utility custom-scrollbar {
		scrollbar-width: thin;
		scrollbar-color: var(--border) transparent;
	}
	@utility quiet {
		opacity: 0.5;
	}`
	res := rbuild.generate_css([]string{"custom-scrollbar", "hover:quiet", "md:custom-scrollbar", "unused-custom"}, rbuild.Generate_Options{theme_css = theme, unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, ".custom-scrollbar { scrollbar-width: thin; scrollbar-color: var(--border) transparent; }"))
	testing.expect(t, strings.contains(res.css, ".hover\\:quiet:hover { opacity: 0.5; }"))
	testing.expect(t, strings.contains(res.css, "@media (min-width: 48rem)"))
	testing.expect(t, strings.contains(res.css, "scrollbar-width: thin"))
	testing.expect(t, !strings.contains(res.css, "@utility"))
	testing.expect(t, !strings.contains(res.css, "unused-custom"))
}

@(test)
test_scanner_supports_js_ts_sources :: proc(t: ^testing.T) {
	testing.expect(t, rbuild.scan_ext_supported("app.js"))
	testing.expect(t, rbuild.scan_ext_supported("app.mjs"))
	testing.expect(t, rbuild.scan_ext_supported("app.tsx"))
	testing.expect(t, rbuild.scan_ext_supported("component.hg"))
	testing.expect(t, !rbuild.scan_ext_supported("styles.css"))
	testing.expect(t, !rbuild.scan_ext_supported("payload.json"))
}

@(test)
test_css_first_theme_token_families :: proc(t: ^testing.T) {
	theme := `@theme inline {
		--radius-card: 1.25rem;
		--shadow-card: 0 10px 30px rgba(0, 0, 0, .2);
		--font-display: "Charter", Georgia, serif;
		--spacing-gutter: 1.5rem;
	}
	@theme {
		--radius-panel: 0.75rem;
	}`
	res := rbuild.generate_css([]string{"rounded-card", "rounded-panel", "shadow-card", "font-display", "p-gutter", "gap-gutter", "m-gutter"}, rbuild.Generate_Options{theme_css = theme, unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, "border-radius: 1.25rem"))
	testing.expect(t, strings.contains(res.css, "border-radius: var(--radius-panel)"))
	testing.expect(t, strings.contains(res.css, "box-shadow: 0 10px 30px rgba(0, 0, 0, .2)"))
	testing.expect(t, strings.contains(res.css, "font-family: \"Charter\", Georgia, serif"))
	testing.expect(t, strings.contains(res.css, "padding: 1.5rem"))
	testing.expect(t, strings.contains(res.css, "gap: 1.5rem"))
	testing.expect(t, strings.contains(res.css, "margin: 1.5rem"))
}

@(test)
test_theme_package_mode :: proc(t: ^testing.T) {
	theme := `.theme-demo { --background: #fff; }
.theme-demo .card { color: var(--background); }
@utility demo-badge { border-radius: 999px; }`
	res := rbuild.generate_css([]string{"flex", "p-4", "demo-badge", "hover:demo-badge"}, rbuild.Generate_Options{theme_css = theme, theme_package = true, unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, ".theme-demo .card"))
	testing.expect(t, strings.contains(res.css, ".demo-badge {"))
	testing.expect(t, strings.contains(res.css, ".hover\\:demo-badge:hover {"))
	testing.expect(t, !strings.contains(res.css, "THEME_DEFAULT"))
	testing.expect(t, !strings.contains(res.css, "@layer rune.theme"))
	testing.expect(t, !strings.contains(res.css, ".p-4 {"))
	testing.expect(t, !strings.contains(res.css, ".flex {"))
	testing.expect(t, !strings.contains(res.css, "@utility"))
}

@(test)
test_scoped_theme_blocks :: proc(t: ^testing.T) {
	theme := `@theme .theme-demo {
		--background: #101010;
		--color-accent: #ff6600;
	}
	@theme inline .theme-dark {
		--color-brand: #00ff88;
	}`
	res := rbuild.generate_css([]string{"bg-accent", "bg-brand"}, rbuild.Generate_Options{theme_css = theme, theme_package = true, unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, ".theme-demo {"))
	testing.expect(t, strings.contains(res.css, "--background: #101010;"))
	testing.expect(t, strings.contains(res.css, ".theme-dark {"))
	testing.expect(t, strings.contains(res.css, "--color-brand: #00ff88;"))
	testing.expect(t, strings.contains(res.css, "background-color: var(--color-accent)"))
	testing.expect(t, strings.contains(res.css, "background-color: #00ff88"))
}

@(test)
test_custom_variants_apply_and_supports :: proc(t: ^testing.T) {
	theme := `@custom-variant hocus (&:is(:hover, :focus));
@custom-variant darkish (&:is(.dark *, [data-theme="ink"] *));
@utility demo-card { @apply rounded-md p-4; }`
	res := rbuild.generate_css([]string{"hocus:bg-primary", "darkish:text-foreground", "demo-card", "supports-[display:grid]:grid"}, rbuild.Generate_Options{theme_css = theme, unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, ":is(:hover, :focus)"))
	testing.expect(t, strings.contains(res.css, ":is(.dark *, [data-theme=\"ink\"] *)"))
	testing.expect(t, strings.contains(res.css, "border-radius: var(--radius-md, 0.375rem)"))
	testing.expect(t, strings.contains(res.css, "padding: calc(var(--spacing) * 4)"))
	testing.expect(t, strings.contains(res.css, "@supports (display:grid)"))
	testing.expect(t, !strings.contains(res.css, "@custom-variant"))
	testing.expect(t, !strings.contains(res.css, "@apply"))
}

@(test)
test_theme_breakpoint_ease_animate_leading_tokens :: proc(t: ^testing.T) {
	theme := `@theme inline {
		--breakpoint-xs: 30rem;
		--ease-snappy: cubic-bezier(.2, .8, .2, 1);
		--animate-fade-up: fade-up .25s ease-out;
		--leading-tightish: 1.35;
	}
	@keyframes fade-up { from { opacity: 0; } to { opacity: 1; } }`
	res := rbuild.generate_css([]string{"xs:flex", "ease-snappy", "animate-fade-up", "leading-tightish"}, rbuild.Generate_Options{theme_css = theme, unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, "@media (min-width: 30rem)"))
	testing.expect(t, strings.contains(res.css, "transition-timing-function: cubic-bezier(.2, .8, .2, 1)"))
	testing.expect(t, strings.contains(res.css, "animation: fade-up .25s ease-out"))
	testing.expect(t, strings.contains(res.css, "line-height: 1.35"))
	testing.expect(t, strings.contains(res.css, "@keyframes fade-up"))
}

@(test)
test_container_queries_and_tokens :: proc(t: ^testing.T) {
	theme := `@theme {
		--container-sm: 24rem;
		--container-card: 32rem;
	}`
	res := rbuild.generate_css([]string{"@container", "@container/sidebar", "@sm:flex", "@card:block", "@sidebar/sm:grid", "@[400px]:hidden", "@max-sm:block", "@sidebar/max-[500px]:flex", "@sm:@card:grid", "@sidebar/sm:@sidebar/max-[500px]:grid", "@sidebar/sm:@card/sm:flex"}, rbuild.Generate_Options{theme_css = theme, unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, "container-type: inline-size"))
	testing.expect(t, strings.contains(res.css, "container: sidebar / inline-size"))
	testing.expect(t, strings.contains(res.css, "@container (min-width: 24rem)"))
	testing.expect(t, strings.contains(res.css, "@container (min-width: 32rem)"))
	testing.expect(t, strings.contains(res.css, "@container sidebar (min-width: 24rem)"))
	testing.expect(t, strings.contains(res.css, "@container (min-width: 400px)"))
	testing.expect(t, strings.contains(res.css, "@container (max-width: 24rem)"))
	testing.expect(t, strings.contains(res.css, "@container sidebar (max-width: 500px)"))
	testing.expect(t, strings.contains(res.css, "@container (min-width: 24rem) and (min-width: 32rem)"))
	testing.expect(t, strings.contains(res.css, "@container sidebar (min-width: 24rem) and (max-width: 500px)"))
	testing.expect(t, strings.contains(res.css, "@container sidebar (min-width: 24rem) {\n@container card (min-width: 24rem) {"))
}

@(test)
test_custom_variant_selector_lists :: proc(t: ^testing.T) {
	theme := `@custom-variant hocus (&:hover, &:focus);
@custom-variant interactive (&:hover, &:focus-visible, &:active);`
	res := rbuild.generate_css([]string{"hocus:bg-primary", "interactive:opacity-80"}, rbuild.Generate_Options{theme_css = theme, unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, ":is(:hover, :focus)"))
	testing.expect(t, strings.contains(res.css, ":is(:hover, :focus-visible, :active)"))
	testing.expect(t, !strings.contains(res.css, "@custom-variant"))
}

@(test)
test_preflight_hides_hidden_attr :: proc(t: ^testing.T) {
	res := rbuild.generate_css([]string{"flex"}, rbuild.Generate_Options{preflight = true, unlayered_utilities = true})
	testing.expect(t, strings.contains(res.css, "[hidden]:where(:not([hidden=\"until-found\"])) { display: none !important; }"))
}
