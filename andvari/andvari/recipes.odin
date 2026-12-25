package andvari

import rune "runes:rune"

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
	case "destructive", "outline", "secondary", "ghost", "link", "menu", "menu-danger": return name
	case: return "default"
	}
}

button_size_from_name :: proc(name: string) -> string {
	switch name {
	case "sm", "lg", "icon", "menu": return name
	case: return "default"
	}
}

button_recipe := rune.Recipe{
	base = "inline-flex shrink-0 items-center justify-center gap-2 whitespace-nowrap rounded-md text-sm font-medium transition-colors focus-visible:outline-none focus-visible:ring-1 focus-visible:ring-ring disabled:pointer-events-none disabled:opacity-50",
	variants = []rune.Recipe_Variant{
		{
			name = "variant",
			options = []rune.Recipe_Option{
				{value = "default", classes = "bg-primary text-primary-foreground shadow hover:bg-primary/90"},
				{value = "destructive", classes = "bg-destructive text-destructive-foreground shadow-sm hover:bg-destructive/90"},
				{value = "outline", classes = "border border-input bg-background shadow-sm hover:bg-accent hover:text-accent-foreground"},
				{value = "secondary", classes = "bg-secondary text-secondary-foreground shadow-sm hover:bg-secondary/80"},
				{value = "ghost", classes = "hover:bg-accent hover:text-accent-foreground"},
				{value = "link", classes = "text-primary underline-offset-4 hover:underline"},
				{value = "menu", classes = "w-full justify-start bg-transparent text-left hover:bg-accent hover:text-accent-foreground"},
				{value = "menu-danger", classes = "w-full justify-start bg-transparent text-left text-destructive hover:bg-destructive/10"},
			},
		},
		{
			name = "size",
			options = []rune.Recipe_Option{
				{value = "default", classes = "h-9 px-4 py-2"},
				{value = "sm", classes = "h-8 rounded-md px-3 text-xs"},
				{value = "lg", classes = "h-10 rounded-md px-8"},
				{value = "icon", classes = "h-9 w-9"},
				{value = "menu", classes = "h-auto min-h-8 px-0 py-0 text-[13px]"},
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

INPUT_CLASS :: "flex h-9 w-full min-w-0 rounded-md border border-input bg-transparent px-3 py-1 text-base shadow-sm transition-colors file:border-0 file:bg-transparent file:text-sm file:font-medium file:text-foreground placeholder:text-muted-foreground focus-visible:outline-none focus-visible:ring-1 focus-visible:ring-ring disabled:cursor-not-allowed disabled:opacity-50 md:text-sm"

input_class :: proc(extra := "") -> string {
	return rune.cx(INPUT_CLASS, extra)
}

TEXTAREA_CLASS :: "flex min-h-[60px] w-full rounded-md border border-input bg-transparent px-3 py-2 text-base shadow-sm placeholder:text-muted-foreground focus-visible:outline-none focus-visible:ring-1 focus-visible:ring-ring disabled:cursor-not-allowed disabled:opacity-50 md:text-sm"

textarea_class :: proc(extra := "") -> string {
	return rune.cx(TEXTAREA_CLASS, extra)
}

label_class :: proc(extra := "") -> string {
	return rune.cx("text-sm font-medium leading-none peer-disabled:cursor-not-allowed peer-disabled:opacity-70", extra)
}

badge_variant_from_name :: proc(name: string) -> string {
	switch name {
	case "secondary", "destructive", "outline": return name
	case: return "default"
	}
}

badge_classes :: proc(extra := "") -> string {
	return badge_classes_by_name("default", extra)
}

badge_classes_by_name :: proc(variant: string, extra := "") -> string {
	base := "inline-flex items-center rounded-md border px-2.5 py-0.5 text-xs font-semibold transition-colors focus:outline-none focus:ring-2 focus:ring-ring focus:ring-offset-2"
	switch badge_variant_from_name(variant) {
	case "secondary":
		return rune.cx(base, "border-transparent bg-secondary text-secondary-foreground shadow hover:bg-secondary/80", extra)
	case "destructive":
		return rune.cx(base, "border-transparent bg-destructive text-destructive-foreground shadow hover:bg-destructive/80", extra)
	case "outline":
		return rune.cx(base, "text-foreground", extra)
	}
	return rune.cx(base, "border-transparent bg-primary text-primary-foreground shadow hover:bg-primary/80", extra)
}

card_class :: proc(extra := "") -> string {
	return rune.cx("rounded-xl border border-border bg-card text-card-foreground shadow", extra)
}

empty_state_class :: proc(extra := "", compact := false) -> string {
	if compact {
		return rune.cx("andvari-empty block border border-dashed border-border rounded-[14px] bg-card px-5 py-7 text-center my-3.5", extra)
	}
	return rune.cx("andvari-empty block border border-dashed border-border rounded-2xl bg-card px-7 py-11 text-center my-[18px]", extra)
}

tag_input_class :: proc(extra := "") -> string {
	return rune.cx("andvari-tag-input flex flex-wrap items-center gap-1.5 w-full min-h-9 px-2 py-1 border border-input rounded-md bg-background cursor-text focus-within:border-ring focus-within:ring-3 focus-within:ring-ring/14", extra)
}

date_time_picker_class :: proc(extra := "") -> string {
	return rune.cx("andvari-datetime-picker relative inline-block", extra)
}

date_time_range_picker_class :: proc(extra := "") -> string {
	return rune.cx("andvari-datetime-range relative inline-block", extra)
}

search_input_class :: proc(extra := "") -> string {
	return rune.cx("andvari-search-input flex items-center gap-1.5 w-full h-9 p-[3px] pl-2.5 border border-input rounded-md bg-background text-foreground shadow-sm transition-colors focus-within:border-ring focus-within:ring-3 focus-within:ring-ring/12", extra)
}

SEARCH_INPUT_FIELD_CLASS :: "andvari-search-input-field flex-1 min-w-0 h-full p-0 border-0 outline-none bg-transparent text-inherit text-[13px] font-sans shadow-none placeholder:text-muted-foreground"

search_input_field_class :: proc(extra := "") -> string {
	return rune.cx(SEARCH_INPUT_FIELD_CLASS, extra)
}

SEARCH_INPUT_BUTTON_CLASS :: "andvari-search-input-button shrink-0 h-7 px-3 border-0 rounded-md bg-primary text-primary-foreground text-[12px] font-semibold cursor-pointer whitespace-nowrap hover:opacity-88 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/25"

search_input_button_class :: proc(extra := "") -> string {
	return rune.cx(SEARCH_INPUT_BUTTON_CLASS, extra)
}

input_group_class :: proc(extra := "") -> string {
	return rune.cx("andvari-input-group flex items-center gap-1.5 w-full h-9 p-[3px] pl-2.5 border border-input rounded-md bg-background text-foreground shadow-sm transition-colors focus-within:border-ring focus-within:ring-3 focus-within:ring-ring/12", extra)
}

INPUT_GROUP_FIELD_CLASS :: "andvari-input-group-field flex-1 min-w-0 h-full p-0 border-0 outline-none bg-transparent text-inherit text-[13px] font-sans shadow-none placeholder:text-muted-foreground"

input_group_field_class :: proc(extra := "") -> string {
	return rune.cx(INPUT_GROUP_FIELD_CLASS, extra)
}

INPUT_GROUP_BUTTON_CLASS :: "andvari-input-group-button shrink-0 h-7 px-2.5 border-0 rounded-md bg-primary text-primary-foreground text-[12px] font-semibold cursor-pointer whitespace-nowrap hover:opacity-88 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/25"

input_group_button_class :: proc(extra := "") -> string {
	return rune.cx(INPUT_GROUP_BUTTON_CLASS, extra)
}

form_error_class :: proc(extra := "") -> string {
	return rune.cx("mb-3 rounded-md border border-red-200 bg-red-50 px-3 py-2 text-sm text-red-700", extra)
}

// ---------------------------------------------------------------------------
// Interactive primitives (Dialog / Dropdown / Tabs / Toast)
// ---------------------------------------------------------------------------

tabs_class :: proc(extra := "") -> string {
	return rune.cx("inline-flex h-9 items-center justify-center rounded-lg bg-muted p-1 text-muted-foreground", extra)
}

tab_item_class :: proc(active := false, extra := "") -> string {
	base := "inline-flex items-center justify-center gap-2 whitespace-nowrap rounded-md px-3 py-1 text-sm font-medium transition-all disabled:pointer-events-none disabled:opacity-50"
	if active {
		return rune.cx(base, "bg-background text-foreground shadow-sm", extra)
	}
	return rune.cx(base, "hover:text-foreground", extra)
}

dropdown_class :: proc(extra := "") -> string {
	return rune.cx("group relative inline-block text-left [&>summary::-webkit-details-marker]:hidden", extra)
}

dropdown_trigger_class :: proc(extra := "") -> string {
	return rune.cx("inline-flex cursor-pointer select-none list-none items-center gap-1 rounded-md px-2 py-1 text-sm font-medium hover:bg-accent hover:text-accent-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring", extra)
}

dropdown_menu_class :: proc(extra := "") -> string {
	return rune.cx("andvari-dropdown-menu hidden group-data-[state=open]:block absolute right-0 z-50 mt-2 min-w-[8rem] rounded-md border border-border bg-popover p-1 text-popover-foreground shadow-md [&>a]:w-full [&>a]:text-left [&>button]:w-full [&>button]:text-left [&>form>button]:w-full [&>form>button]:text-left [&>form>span>button]:w-full [&>form>span>button]:text-left", extra)
}

toast_region_class :: proc(extra := "") -> string {
	return rune.cx("fixed bottom-4 right-4 z-50 flex flex-col items-end gap-2 pointer-events-none", extra)
}

dialog_panel_class :: proc(extra := "") -> string {
	return rune.cx("andvari-dialog-panel relative rounded-xl border border-border bg-background p-6 text-foreground shadow-lg", extra)
}

// ---------------------------------------------------------------------------
// shadcn new-york aligned primitives (Badge / Alert / Avatar / Skeleton)
// ---------------------------------------------------------------------------

alert_classes :: proc(variant := "default", extra := "") -> string {
	base := "relative w-full rounded-lg border px-4 py-3 text-sm"
	if variant == "destructive" {
		return rune.cx(base, "border-destructive/50 text-destructive", extra)
	}
	return rune.cx(base, "bg-background text-foreground", extra)
}

alert_title_class :: proc(extra := "") -> string {
	return rune.cx("mb-1 font-medium leading-none tracking-tight", extra)
}

alert_description_class :: proc(extra := "") -> string {
	return rune.cx("text-sm leading-relaxed", extra)
}

avatar_class :: proc(size := "default", extra := "") -> string {
	base := "relative flex shrink-0 overflow-hidden rounded-full bg-muted select-none"
	switch size {
	case "sm": return rune.cx(base, "h-8 w-8 text-xs", extra)
	case "lg": return rune.cx(base, "h-12 w-12 text-base", extra)
	case "xl": return rune.cx(base, "h-20 w-20 text-2xl", extra)
	}
	return rune.cx(base, "h-10 w-10 text-sm", extra)
}

avatar_fallback_class :: proc(extra := "") -> string {
	return rune.cx("flex h-full w-full items-center justify-center rounded-full bg-muted font-medium text-muted-foreground", extra)
}

skeleton_class :: proc(extra := "") -> string {
	return rune.cx("animate-pulse rounded-md bg-primary/10", extra)
}

select_class :: proc(extra := "") -> string {
	return rune.cx("flex h-9 w-full items-center justify-between whitespace-nowrap rounded-md border border-input bg-transparent px-3 py-2 text-sm shadow-sm ring-offset-background placeholder:text-muted-foreground focus:outline-none focus:ring-1 focus:ring-ring disabled:cursor-not-allowed disabled:opacity-50", extra)
}

select_root_class :: proc(extra := "") -> string {
	return rune.cx("group relative w-full text-left [&>summary::-webkit-details-marker]:hidden [&_[data-select-list]>*]:block [&_[data-select-list]>*]:w-full", extra)
}

select_content_class :: proc(extra := "") -> string {
	return rune.cx("absolute left-0 z-50 mt-1 w-full min-w-[8rem] rounded-md border border-border bg-popover p-1 text-popover-foreground shadow-md outline-none", extra)
}

select_item_class :: proc(extra := "") -> string {
	return rune.cx("relative flex w-full cursor-pointer select-none items-center rounded-sm py-1.5 pl-8 pr-2 text-sm outline-none hover:bg-accent hover:text-accent-foreground focus:bg-accent focus:text-accent-foreground", extra)
}

select_check_class :: proc(extra := "", selected := false) -> string {
	base := "andvari-select-check absolute left-2 h-4 w-4 inline-flex items-center justify-center opacity-0 pointer-events-none"
	if selected do return rune.cx(base, "opacity-100", extra)
	return rune.cx(base, extra)
}

checkbox_root_class :: proc(extra := "") -> string {
	return rune.cx("group inline-flex items-center gap-2", extra)
}

checkbox_box_class :: proc(extra := "") -> string {
	return rune.cx("relative flex h-4 w-4 shrink-0 items-center justify-center rounded-sm border border-primary shadow text-transparent group-data-[state=checked]:bg-primary group-data-[state=checked]:text-primary-foreground peer-focus-visible:ring-1 peer-focus-visible:ring-ring peer-disabled:cursor-not-allowed peer-disabled:opacity-50", extra)
}

switch_root_class :: proc(extra := "") -> string {
	return rune.cx("group inline-flex items-center gap-2", extra)
}

switch_track_class :: proc(extra := "") -> string {
	return rune.cx("andvari-switch-track peer inline-flex h-5 w-9 shrink-0 cursor-pointer items-center rounded-full border-2 border-transparent bg-input shadow-sm transition-colors group-data-[state=checked]:bg-primary peer-focus-visible:ring-2 peer-focus-visible:ring-ring peer-focus-visible:ring-offset-2 peer-disabled:cursor-not-allowed peer-disabled:opacity-50", extra)
}

switch_thumb_class :: proc(extra := "") -> string {
	return rune.cx("andvari-switch-thumb pointer-events-none block h-4 w-4 rounded-full bg-background shadow-lg ring-0 transition-transform group-data-[state=checked]:translate-x-4", extra)
}

table_class :: proc(extra := "") -> string {
	return rune.cx("w-full caption-bottom text-sm", extra)
}

pagination_class :: proc(extra := "") -> string {
	return rune.cx("flex w-full items-center justify-center gap-1", extra)
}

popover_class :: proc(extra := "") -> string {
	return rune.cx("group relative inline-block text-left [&>summary::-webkit-details-marker]:hidden", extra)
}

popover_trigger_class :: proc(extra := "") -> string {
	return rune.cx("inline-flex h-8 cursor-pointer list-none items-center gap-1 rounded-md px-2 text-xs font-medium text-muted-foreground hover:bg-accent hover:text-accent-foreground focus-visible:outline-none focus-visible:ring-1 focus-visible:ring-ring", extra)
}

popover_content_class :: proc(extra := "") -> string {
	return rune.cx("andvari-popover-content absolute left-0 z-50 mt-2 w-72 rounded-md border border-border bg-popover p-4 text-popover-foreground shadow-md outline-none", extra)
}

table_header_class :: proc(extra := "") -> string { return rune.cx("w-full", extra) }
table_body_class :: proc(extra := "") -> string { return rune.cx("w-full", extra) }
table_footer_class :: proc(extra := "") -> string { return rune.cx("w-full border-t bg-muted/50 font-medium", extra) }
table_row_class :: proc(extra := "") -> string { return rune.cx("border-b border-border transition-colors hover:bg-muted/50", extra) }
table_head_class :: proc(extra := "") -> string { return rune.cx("h-10 px-2 text-left align-middle font-medium text-muted-foreground", extra) }
table_cell_class :: proc(extra := "") -> string { return rune.cx("p-2 align-middle", extra) }

sheet_panel_class :: proc(extra := "") -> string {
	return rune.cx("andvari-sheet-panel flex h-full flex-col gap-4 border-l border-border bg-background p-6 text-foreground shadow-lg", extra)
}

command_class :: proc(extra := "") -> string {
	return rune.cx("flex h-full w-full flex-col overflow-hidden rounded-md border border-border bg-popover p-0 text-popover-foreground shadow-sm", extra)
}

command_item_class :: proc(extra := "") -> string {
	return rune.cx("relative flex cursor-default select-none items-center gap-2 rounded-sm px-2 py-1.5 text-sm outline-none", extra)
}

command_active_class :: proc(extra := "") -> string {
	return rune.cx("bg-accent text-accent-foreground", extra)
}

command_group_class :: proc(extra := "") -> string {
	return rune.cx("py-1", extra)
}

combobox_class :: proc(extra := "") -> string {
	return rune.cx("group relative inline-block text-left [&>summary::-webkit-details-marker]:hidden", extra)
}

combobox_trigger_class :: proc(extra := "") -> string {
	return rune.cx("flex h-9 w-full items-center justify-between whitespace-nowrap rounded-md border border-input bg-transparent px-3 py-2 text-sm shadow-sm ring-offset-background focus:outline-none focus:ring-1 focus:ring-ring", extra)
}

combobox_content_class :: proc(extra := "") -> string {
	return rune.cx("absolute left-0 z-50 mt-2 w-72 rounded-md border border-border bg-popover p-0 text-popover-foreground shadow-md outline-none", extra)
}

tooltip_class :: proc(extra := "") -> string {
	return rune.cx("andvari-tooltip group relative inline-flex", extra)
}
