package andvari

import rune "../../runes/rune"

Button_Variant :: enum {
	Default,
	Destructive,
	Outline,
	Secondary,
	Ghost,
	Link,
}

Button_Size :: enum {
	Default,
	Sm,
	Lg,
	Icon,
}

button_variant_key :: proc(v: Button_Variant) -> string {
	switch v {
	case .Default:     return "default"
	case .Destructive: return "destructive"
	case .Outline:     return "outline"
	case .Secondary:   return "secondary"
	case .Ghost:       return "ghost"
	case .Link:        return "link"
	}
	return "default"
}

button_size_key :: proc(s: Button_Size) -> string {
	switch s {
	case .Default: return "default"
	case .Sm:      return "sm"
	case .Lg:      return "lg"
	case .Icon:    return "icon"
	}
	return "default"
}

button_variant_from_name :: proc(name: string) -> string {
	switch name {
	case "destructive", "outline", "secondary", "ghost", "link": return name
	case: return "default"
	}
}

button_size_from_name :: proc(name: string) -> string {
	switch name {
	case "sm", "lg", "icon": return name
	case: return "default"
	}
}

button_recipe := rune.Recipe{
	base = "inline-flex items-center justify-center gap-2 whitespace-nowrap rounded-md text-sm font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 disabled:pointer-events-none disabled:opacity-50",
	variants = []rune.Recipe_Variant{
		{
			name = "variant",
			options = []rune.Recipe_Option{
				{value = "default", classes = "bg-primary text-primary-foreground hover:bg-primary/90"},
				{value = "destructive", classes = "bg-destructive text-destructive-foreground hover:bg-destructive/90"},
				{value = "outline", classes = "border border-input bg-background hover:bg-accent hover:text-accent-foreground"},
				{value = "secondary", classes = "bg-secondary text-secondary-foreground hover:bg-secondary/80"},
				{value = "ghost", classes = "hover:bg-accent hover:text-accent-foreground"},
				{value = "link", classes = "text-primary underline-offset-4 hover:underline"},
			},
		},
		{
			name = "size",
			options = []rune.Recipe_Option{
				{value = "default", classes = "h-10 px-4 py-2"},
				{value = "sm", classes = "h-9 rounded-md px-3"},
				{value = "lg", classes = "h-11 rounded-md px-8"},
				{value = "icon", classes = "h-10 w-10"},
			},
		},
	},
	defaults = []rune.Variant_Choice{
		{name = "variant", value = "default"},
		{name = "size", value = "default"},
	},
}

button_classes :: proc(variant := Button_Variant.Default, size := Button_Size.Default, extra := "") -> string {
	base := rune.bindrune(button_recipe,
		rune.choice("variant", button_variant_key(variant)),
		rune.choice("size", button_size_key(size)))
	return rune.cx(base, extra)
}

button_classes_by_name :: proc(variant: string, size: string, extra := "") -> string {
	base := rune.bindrune(button_recipe,
		rune.choice("variant", button_variant_from_name(variant)),
		rune.choice("size", button_size_from_name(size)))
	return rune.cx(base, extra)
}

INPUT_CLASS :: "flex h-10 w-full rounded-md border border-input bg-background px-3 py-2 text-sm ring-offset-background file:border-0 file:bg-transparent file:text-sm file:font-medium placeholder:text-muted-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 disabled:cursor-not-allowed disabled:opacity-50"

input_class :: proc(extra := "") -> string {
	return rune.cx(INPUT_CLASS, extra)
}

TEXTAREA_CLASS :: "flex min-h-[80px] w-full rounded-md border border-input bg-background px-3 py-2 text-sm ring-offset-background placeholder:text-muted-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 disabled:cursor-not-allowed disabled:opacity-50"

textarea_class :: proc(extra := "") -> string {
	return rune.cx(TEXTAREA_CLASS, extra)
}

label_class :: proc(extra := "") -> string {
	return rune.cx("text-sm font-medium leading-none", extra)
}

badge_classes :: proc(extra := "") -> string {
	return rune.cx("inline-flex items-center rounded-full border px-2.5 py-0.5 text-xs font-semibold transition-colors focus:outline-none focus:ring-2 focus:ring-ring focus:ring-offset-2", extra)
}

card_class :: proc(extra := "") -> string {
	return rune.cx("rounded-lg border border-border bg-card text-card-foreground shadow-sm", extra)
}

form_error_class :: proc(extra := "") -> string {
	return rune.cx("mb-3 rounded-md border border-red-200 bg-red-50 px-3 py-2 text-sm text-red-700", extra)
}

// ---------------------------------------------------------------------------
// Interactive primitives (Dialog / Dropdown / Tabs / Toast)
// ---------------------------------------------------------------------------

tabs_class :: proc(extra := "") -> string {
	return rune.cx("flex items-center gap-1.5 flex-wrap", extra)
}

tab_item_class :: proc(active := false, extra := "") -> string {
	base := "inline-flex items-center gap-1.5 rounded-full border px-3 py-1.5 text-sm transition-colors"
	if active {
		return rune.cx(base, "border-foreground bg-card font-semibold text-foreground", extra)
	}
	return rune.cx(base, "border-transparent text-muted-foreground hover:bg-muted hover:text-foreground", extra)
}

dropdown_class :: proc(extra := "") -> string {
	return rune.cx("group relative inline-block text-left", extra)
}

dropdown_trigger_class :: proc(extra := "") -> string {
	return rune.cx("inline-flex cursor-pointer select-none list-none items-center gap-1 rounded-md px-2 py-1 text-sm font-medium hover:bg-accent hover:text-accent-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring", extra)
}

dropdown_menu_class :: proc(extra := "") -> string {
	return rune.cx("andvari-dropdown-menu hidden group-open:block absolute right-0 z-50 mt-2 min-w-[11rem] rounded-md border border-border bg-popover p-1 text-popover-foreground shadow-md", extra)
}

toast_region_class :: proc(extra := "") -> string {
	return rune.cx("fixed bottom-4 right-4 z-50 flex flex-col items-end gap-2 pointer-events-none", extra)
}

dialog_panel_class :: proc(extra := "") -> string {
	return rune.cx("andvari-dialog-panel overflow-hidden rounded-lg border border-border bg-card text-card-foreground shadow-lg", extra)
}
