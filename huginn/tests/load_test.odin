package tests

import "core:testing"
import hg "../core"

@(test)
test_load_request_params_and_query :: proc(t: ^testing.T) {
	req := hg.Load_Request{
		path   = "/post/42",
		params = []hg.Param{{name = "id", value = "42"}},
		query  = "tab=comments&sort=new",
	}
	testing.expect_value(t, hg.load_param(&req, "id"), "42")
	testing.expect_value(t, hg.load_param(&req, "missing"), "")
	testing.expect_value(t, hg.load_query(&req, "tab"), "comments")
	testing.expect_value(t, hg.load_query(&req, "sort"), "new")
	testing.expect_value(t, hg.load_query(&req, "nope"), "")
	encoded := hg.Load_Request{query = "q=Search%20Needle+here&empty=1"}
	testing.expect_value(t, hg.load_query(&encoded, "q"), "Search Needle here")
}
