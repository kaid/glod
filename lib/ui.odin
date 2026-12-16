package app

import ui "../../ui/ui"

button_classes :: proc(variant := ui.Button_Variant.Default, size := ui.Button_Size.Default, extra := "") -> string {
	return ui.button_classes(variant, size, extra)
}

button_classes_by_name :: proc(variant: string, size: string, extra := "") -> string {
	return ui.button_classes_by_name(variant, size, extra)
}

input_class :: proc(extra := "") -> string {
	return ui.input_class(extra)
}

textarea_class :: proc(extra := "") -> string {
	return ui.textarea_class(extra)
}

label_class :: proc(extra := "") -> string {
	return ui.label_class(extra)
}

badge_classes :: proc(extra := "") -> string {
	return ui.badge_classes(extra)
}

card_class :: proc(extra := "") -> string {
	return ui.card_class(extra)
}

error_class :: proc(extra := "") -> string {
	return ui.form_error_class(extra)
}
