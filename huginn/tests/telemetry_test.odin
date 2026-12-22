package tests

import "core:strings"
import "core:testing"
import telemetry "../telemetry"

@(test)
test_telemetry_records_spans_and_edges :: proc(t: ^testing.T) {
	telemetry.configure(true)
	telemetry.reset()
	op_root := telemetry.register_op("GET /test")
	op_db := telemetry.register_op("db.query")
	root := telemetry.begin_trace(op_root)
	child := telemetry.begin(op_db)
	telemetry.span_end(child, 0, false)
	telemetry.span_end(root, 200, false)
	json := telemetry.snapshot_json(16)
	defer delete(json)
	testing.expect(t, strings.contains(json, `"total_spans":2`))
	testing.expect(t, strings.contains(json, `"GET /test"`))
	testing.expect(t, strings.contains(json, `"db.query"`))
	testing.expect(t, strings.contains(json, `"edges":[{`))
	// Interaction origin/context labels are bounded fixed-size fields on the root span.
	telemetry.reset()
	op_post := telemetry.register_op("POST /story/4")
	root2 := telemetry.begin_trace(op_post)
	telemetry.set_trace_origin("click:editor.publish", "story=4")
	telemetry.append_trace_context("story=4")
	telemetry.append_trace_context("comment=9")
	telemetry.span_end(root2, 200, false)
	json2 := telemetry.snapshot_json(8)
	defer delete(json2)
	testing.expect(t, strings.contains(json2, `"origin":"click:editor.publish"`))
	testing.expect(t, strings.contains(json2, `"context":"story=4,comment=9"`))
	telemetry.configure(false)
	telemetry.reset()
}
