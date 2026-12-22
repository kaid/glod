// Bindrune: typed-by-convention component variant recipes (base + variants +
// defaults + compound variants) with deterministic class merging. Pure runtime,
// no OS dependencies; usable from SSR and Wasm.
package rune

Variant_Choice :: struct {
	name:  string,
	value: string,
}

Recipe_Option :: struct {
	value:   string,
	classes: string,
}

Recipe_Variant :: struct {
	name:    string,
	options: []Recipe_Option,
}

Recipe_Compound :: struct {
	conditions: []Variant_Choice,
	classes:    string,
}

Recipe :: struct {
	base:      string,
	variants:  []Recipe_Variant,
	defaults:  []Variant_Choice,
	compounds: []Recipe_Compound,
}

// bindrune resolves defaults + caller choices, collects base/variant/compound
// class fragments, and merges them with cx (later caller choices win conflicts).
bindrune :: proc(recipe: Recipe, choices: ..Variant_Choice) -> string {
	selected := make([dynamic]Variant_Choice, 0, len(recipe.defaults) + len(choices), context.temp_allocator)
	defer delete(selected)

	for d in recipe.defaults {
		found := false
		for i in 0..<len(selected) {
			if selected[i].name == d.name {
				selected[i].value = d.value
				found = true
				break
			}
		}
		if !found do append(&selected, d)
	}
	for ch in choices {
		if len(ch.name) == 0 do continue
		found := false
		for i in 0..<len(selected) {
			if selected[i].name == ch.name {
				selected[i].value = ch.value
				found = true
				break
			}
		}
		if !found do append(&selected, ch)
	}

	parts := make([dynamic]string, 0, 2 + len(recipe.variants) + len(recipe.compounds), context.temp_allocator)
	defer delete(parts)
	if len(recipe.base) > 0 do append(&parts, recipe.base)

	for v in recipe.variants {
		value := ""
		for s in selected {
			if s.name == v.name {
				value = s.value
				break
			}
		}
		for opt in v.options {
			if opt.value == value && len(opt.classes) > 0 {
				append(&parts, opt.classes)
				break
			}
		}
	}

	for comp in recipe.compounds {
		match := len(comp.conditions) > 0
		for cond in comp.conditions {
			matched := false
			for s in selected {
				if s.name == cond.name && s.value == cond.value {
					matched = true
					break
				}
			}
			if !matched {
				match = false
				break
			}
		}
		if match && len(comp.classes) > 0 do append(&parts, comp.classes)
	}

	return cx(..parts[:])
}

// Convenience helper for call sites that build a single choice conditionally.
choice :: proc(name, value: string) -> Variant_Choice {
	return Variant_Choice{name = name, value = value}
}
