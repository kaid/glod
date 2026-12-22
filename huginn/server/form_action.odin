// Structured result for page-level form actions.
//
// Actions may return server.Form_Result instead of writing the response
// directly. Slices held by Form_Result (errors/values) must stay alive across
// the return, e.g. allocate with make(...) under the request arena (the handler's
// context.allocator) or use static/package-level arrays. The generated wrapper
// applies it:
//   - redirect non-empty -> respond_redirect (default 303, or result.status)
//   - otherwise write locals/status and return false so the route's load()
//     re-renders the page with field/form errors and submitted values.
package server

import "core:strings"

Form_Field_Error :: struct {
	field:   string,
	message: string,
}

Form_Value :: struct {
	name:  string,
	value: string,
}

Form_Result :: struct {
	status:   int,
	redirect: string,
	message:  string,
	errors:   []Form_Field_Error,
	values:   []Form_Value,
}

@(private = "file")
_set_prefixed_local :: proc(req: ^Request, prefix, name, value: string) {
	b := strings.builder_make()
	strings.write_string(&b, prefix)
	strings.write_string(&b, name)
	set_local(req, strings.to_string(b), value)
}

// Apply a Form_Result. Returns true when the action fully handled the response
// (redirect); false means the route should continue and re-render SSR.
apply_form_result :: proc(req: ^Request, res: ^Response, result: Form_Result) -> bool {
	if len(result.redirect) > 0 {
		status := result.status > 0 ? result.status : 303
		respond_redirect(res, result.redirect, status)
		return true
	}
	if result.status > 0 do res.status = result.status
	if len(result.message) > 0 do set_local(req, "form_error", result.message)
	for e in result.errors {
		if len(e.field) == 0 {
			set_local(req, "form_error", e.message)
		} else {
			_set_prefixed_local(req, "form_error:", e.field, e.message)
		}
	}
	for v in result.values {
		if len(v.name) > 0 do _set_prefixed_local(req, "form_value:", v.name, v.value)
	}
	return false
}
