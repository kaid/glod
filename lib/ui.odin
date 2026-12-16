package app

import "core:strings"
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

// keep strings import used for future helpers even if unused in this slice
_keep_strings :: proc(s: string) -> string { return strings.trim_space(s) }
