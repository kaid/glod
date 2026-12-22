#+build !js
package app

import "core:strings"

theme_exists :: proc(slug: string) -> bool {
	s := strings.to_lower(strings.trim_space(slug), context.allocator)
	return s == "blogware" || s == "swiss" || s == "marathon"
}
