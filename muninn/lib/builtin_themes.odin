#+build !js
package app

import "core:strings"

// Built-in public themes ship as template packages embedded in the binary.
// Their visual styling remains in Muninn's theme.css (.theme-<slug>), compiled
// into the fingerprinted runes.css asset; swiss and marathon extend the
// neobrutalism template and only differ by theme class/CSS.

BUILTIN_NEOBRUTALISM_MANIFEST :: #load("../themes/neobrutalism/theme.toml")
BUILTIN_NEOBRUTALISM_TEMPLATE :: #load("../themes/neobrutalism/theme.hg")
BUILTIN_SWISS_MANIFEST :: #load("../themes/swiss/theme.toml")
BUILTIN_SWISS_TEMPLATE :: #load("../themes/swiss/theme.hg")
BUILTIN_MARATHON_MANIFEST :: #load("../themes/marathon/theme.toml")
BUILTIN_MARATHON_TEMPLATE :: #load("../themes/marathon/theme.hg")

theme_builtin_source :: proc(slug: string) -> (manifest_text, template_source: string, ok: bool) {
	switch strings.trim_space(slug) {
	case "neobrutalism":
		return string(BUILTIN_NEOBRUTALISM_MANIFEST), string(BUILTIN_NEOBRUTALISM_TEMPLATE), true
	case "swiss":
		return string(BUILTIN_SWISS_MANIFEST), string(BUILTIN_SWISS_TEMPLATE), true
	case "marathon":
		return string(BUILTIN_MARATHON_MANIFEST), string(BUILTIN_MARATHON_TEMPLATE), true
	}
	return "", "", false
}
