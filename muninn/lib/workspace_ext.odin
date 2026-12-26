#+build !js
package app

import ext "../ext"
import "core:strings"
import server "huginn:server"

workspace_extension_nav :: proc(role, path: string) -> []Workspace_Nav_Item {
	items := ext.workspace_nav_items(role)
	out := make([]Workspace_Nav_Item, len(items))
	for item, i in items {
		cls := "admin-nav-link"
		if path == item.href || strings.has_prefix(path, strings.concatenate([]string{item.href, "/"}, context.allocator)) {
			cls = "admin-nav-link is-active"
		}
		ui := strings.concatenate([]string{"nav.", item.id}, context.allocator)
		out[i] = Workspace_Nav_Item{
			id = item.id,
			label = item.label,
			href = item.href,
			class = cls,
			ui_id = ui,
		}
	}
	return out
}

extension_workspace_view :: proc(id: string, req: ^server.Request, user_id: i64, role: string) -> (string, string, bool) {
	return ext.render_workspace_view(id, req, user_id, role)
}
