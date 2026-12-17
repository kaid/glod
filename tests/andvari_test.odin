package tests

import "core:testing"
import "core:strings"
import andvari "../andvari"

@(test)
test_button_and_form_helpers :: proc(t: ^testing.T) {
	def := andvari.button_classes()
	testing.expect(t, strings.contains(def, "bg-primary"))
	testing.expect(t, strings.contains(def, "h-10"))
	testing.expect(t, strings.contains(def, "text-primary-foreground"))

	outline := andvari.button_classes_by_name("outline", "sm", "w-full")
	testing.expect(t, strings.contains(outline, "border-input"))
	testing.expect(t, strings.contains(outline, "h-9"))
	testing.expect(t, strings.contains(outline, "w-full"))
	testing.expect(t, !strings.contains(outline, "bg-primary"))

	destructive := andvari.button_classes_by_name("destructive", "default", "")
	testing.expect(t, strings.contains(destructive, "bg-destructive"))
	testing.expect(t, strings.contains(destructive, "text-destructive-foreground"))

	input := andvari.input_class()
	testing.expect(t, strings.contains(input, "border-input"))
	testing.expect(t, strings.contains(input, "h-10"))
	testing.expect(t, strings.contains(input, "ring-offset-background"))

	card := andvari.card_class()
	testing.expect(t, strings.contains(card, "rounded-lg"))
	testing.expect(t, strings.contains(card, "shadow-sm"))
	badge := andvari.badge_classes()
	testing.expect(t, strings.contains(badge, "rounded-full"))
	testing.expect(t, strings.contains(badge, "text-xs"))
	err_cls := andvari.form_error_class()
	testing.expect(t, strings.contains(err_cls, "border-red-200"))

	tabs := andvari.tabs_class()
	testing.expect(t, strings.contains(tabs, "flex"))
	active_tab := andvari.tab_item_class(true)
	testing.expect(t, strings.contains(active_tab, "border-foreground"))
	testing.expect(t, strings.contains(active_tab, "font-semibold"))
	inactive_tab := andvari.tab_item_class(false)
	testing.expect(t, strings.contains(inactive_tab, "text-muted-foreground"))
	trigger := andvari.dropdown_trigger_class()
	testing.expect(t, strings.contains(trigger, "cursor-pointer"))
	menu := andvari.dropdown_menu_class()
	testing.expect(t, strings.contains(menu, "andvari-dropdown-menu"))
	testing.expect(t, strings.contains(menu, "bg-popover"))
	toast := andvari.toast_region_class()
	testing.expect(t, strings.contains(toast, "fixed"))
	testing.expect(t, strings.contains(toast, "pointer-events-none"))
	panel := andvari.dialog_panel_class()
	testing.expect(t, strings.contains(panel, "andvari-dialog-panel"))
	testing.expect(t, strings.contains(panel, "bg-card"))
}
