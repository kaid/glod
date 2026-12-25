#+build !js
package app

import "core:strings"

// Built-in public themes ship as embedded packages. Each package owns its
// manifest, template and stylesheet; only the active theme's CSS is linked by
// theme_render (shared base/editorial styles stay in Muninn's theme.css).

BUILTIN_NEOBRUTALISM_MANIFEST :: #load("../themes/neobrutalism/theme.toml")
BUILTIN_NEOBRUTALISM_TEMPLATE :: #load("../themes/neobrutalism/theme.hg")
BUILTIN_NEOBRUTALISM_CSS :: #load("../themes/neobrutalism/theme.css")
BUILTIN_SWISS_MANIFEST :: #load("../themes/swiss/theme.toml")
BUILTIN_SWISS_TEMPLATE :: #load("../themes/swiss/theme.hg")
BUILTIN_SWISS_CSS :: #load("../themes/swiss/theme.css")
BUILTIN_MARATHON_MANIFEST :: #load("../themes/marathon/theme.toml")
BUILTIN_MARATHON_TEMPLATE :: #load("../themes/marathon/theme.hg")
BUILTIN_MARATHON_CSS :: #load("../themes/marathon/theme.css")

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

theme_builtin_css :: proc(slug: string) -> (css: string, ok: bool) {
	switch strings.trim_space(slug) {
	case "neobrutalism":
		return string(BUILTIN_NEOBRUTALISM_CSS), true
	case "swiss":
		return string(BUILTIN_SWISS_CSS), true
	case "marathon":
		return string(BUILTIN_MARATHON_CSS), true
	}
	return "", false
}
