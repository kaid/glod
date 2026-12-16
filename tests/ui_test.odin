package tests

import "core:testing"
import "core:strings"
import ui "../ui"

@(test)
test_button_and_form_helpers :: proc(t: ^testing.T) {
	def := ui.button_classes()
	testing.expect(t, strings.contains(def, "bg-primary"))
	testing.expect(t, strings.contains(def, "h-10"))
	testing.expect(t, strings.contains(def, "text-primary-foreground"))

	outline := ui.button_classes_by_name("outline", "sm", "w-full")
	testing.expect(t, strings.contains(outline, "border-input"))
	testing.expect(t, strings.contains(outline, "h-9"))
	testing.expect(t, strings.contains(outline, "w-full"))
	testing.expect(t, !strings.contains(outline, "bg-primary"))

	destructive := ui.button_classes_by_name("destructive", "default", "")
	testing.expect(t, strings.contains(destructive, "bg-destructive"))
	testing.expect(t, strings.contains(destructive, "text-destructive-foreground"))

	input := ui.input_class()
	testing.expect(t, strings.contains(input, "border-input"))
	testing.expect(t, strings.contains(input, "h-10"))
	testing.expect(t, strings.contains(input, "ring-offset-background"))

	card := ui.card_class()
	testing.expect(t, strings.contains(card, "rounded-lg"))
	testing.expect(t, strings.contains(card, "shadow-sm"))
	badge := ui.badge_classes()
	testing.expect(t, strings.contains(badge, "rounded-full"))
	testing.expect(t, strings.contains(badge, "text-xs"))
	err_cls := ui.form_error_class()
	testing.expect(t, strings.contains(err_cls, "border-red-200"))
}
