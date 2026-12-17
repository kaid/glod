package app

import andvari "../../andvari/andvari"

button_classes :: proc(variant := andvari.Button_Variant.Default, size := andvari.Button_Size.Default, extra := "") -> string {
	return andvari.button_classes(variant, size, extra)
}

button_classes_by_name :: proc(variant: string, size: string, extra := "") -> string {
	return andvari.button_classes_by_name(variant, size, extra)
}

input_class :: proc(extra := "") -> string {
	return andvari.input_class(extra)
}

textarea_class :: proc(extra := "") -> string {
	return andvari.textarea_class(extra)
}

label_class :: proc(extra := "") -> string {
	return andvari.label_class(extra)
}

badge_classes :: proc(extra := "") -> string {
	return andvari.badge_classes(extra)
}

card_class :: proc(extra := "") -> string {
	return andvari.card_class(extra)
}

error_class :: proc(extra := "") -> string {
	return andvari.form_error_class(extra)
}

tabs_class :: proc(extra := "") -> string {
	return andvari.tabs_class(extra)
}

tab_item_class :: proc(active := false, extra := "") -> string {
	return andvari.tab_item_class(active, extra)
}
