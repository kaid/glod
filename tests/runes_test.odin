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
		"bg-[#123456]", "-mt-2", "animate-pulse", "not-a-real-class",
	}
	res := rbuild.generate_css(cands, rbuild.Generate_Options{preflight = true})
	css := res.css
	has :: proc(haystack, needle: string) -> bool {
		return strings.contains(haystack, needle)
	}
	testing.expect(t, res.rules >= 20)
	testing.expect(t, has(css, "@layer rune.theme, rune.base, rune.utilities;"))
	testing.expect(t, has(css, ".rounded-md {"))
	testing.expect(t, has(css, "border-radius: 0.375rem"))
	testing.expect(t, has(css, ".hover\\:bg-primary\\/90:hover {"))
	testing.expect(t, has(css, "color-mix(in srgb, var(--primary) 90%, transparent)"))
	testing.expect(t, has(css, ".focus-visible\\:ring-2:focus-visible {"))
	testing.expect(t, has(css, "--rune-ring-w: 2px"))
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
