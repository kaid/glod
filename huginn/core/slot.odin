// Named slot content passed to a component's SSR function.
package core

Slot_Content :: struct {
	name: string,
	html: string,
}

slot_get :: proc(slots: []Slot_Content, name: string) -> string {
	for s in slots {
		if s.name == name do return s.html
	}
	return ""
}
