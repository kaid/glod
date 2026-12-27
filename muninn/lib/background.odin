#+build !js
package app

import "base:runtime"
import "core:sync"
import "core:thread"
import "core:time"
import "../ext"

@(private = "file")
g_bg_started: bool
@(private = "file")
g_bg_stop: u32

@(private = "file")
background_worker :: proc(_: rawptr) {
	context = runtime.default_context()
	tasks := ext.list_background_tasks()
	next_due := make([]i64, len(tasks))
	defer delete(next_due)
	for sync.atomic_load(&g_bg_stop) == 0 {
		now := time.time_to_unix(time.now())
		for task, i in tasks {
			if task.run == nil do continue
			if now >= next_due[i] {
				next_due[i] = now + i64(task.interval_seconds)
				task.run()
			}
		}
		time.sleep(800 * time.Millisecond)
	}
}

ensure_background_worker :: proc() {
	if g_bg_started do return
	if len(ext.list_background_tasks()) == 0 do return
	g_bg_started = true
	if thread.create_and_start_with_poly_data(nil, background_worker) == nil {
		g_bg_started = false
	}
}
