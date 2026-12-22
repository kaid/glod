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
	telemetry.configure(false)
	telemetry.reset()
}
