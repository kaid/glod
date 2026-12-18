package core

import "core:fmt"

@(private="file")
_text_fmt :: proc(v: any) -> string {
	return fmt.tprintf("%v", v)
}

// Minimal value-to-string bridge used by generated hydration/SSR code.
// String and bool fast paths avoid pulling core:fmt into wasm modules that only
// hydrate string-valued bindings/attributes; richer types fall back to fmt.
text :: proc(v: $T) -> string {
	when T == string {
		return v
	} else when T == cstring {
		return string(v)
	} else when T == bool {
		return v ? "true" : "false"
	} else {
		return _text_fmt(v)
	}
}
