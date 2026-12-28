#+build !js
package app

import ext "../ext"
import "core:fmt"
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
		icon := item.icon
		if len(icon) == 0 do icon = "puzzle"
		out[i] = Workspace_Nav_Item{
			id = item.id,
			label = item.label,
			href = item.href,
			class = cls,
			ui_id = ui,
			icon = icon,
		}
	}
	return out
}

extension_workspace_view :: proc(id: string, req: ^server.Request, user_id: i64, role: string) -> (string, string, bool) {
	return ext.render_workspace_view(id, req, user_id, role)
}

Account_Ext_Link :: struct {
	id:    string,
	label: string,
	href:  string,
	ui_id: string,
	class: string,
}

account_extension_links :: proc(role, path: string) -> []Account_Ext_Link {
	items := ext.account_page_items(role)
	out := make([]Account_Ext_Link, len(items))
	for item, i in items {
		cls := "account-ext-link"
		if path == item.href do cls = "account-ext-link is-active"
		out[i] = Account_Ext_Link{
			id = item.id,
			label = item.label,
			href = item.href,
			ui_id = strings.concatenate([]string{"account.", item.id}, context.allocator),
			class = cls,
		}
	}
	return out
}

extension_account_page :: proc(id: string, req: ^server.Request, user_id: i64, role: string) -> (string, string, bool) {
	return ext.render_account_page(id, req, user_id, role)
}

workspace_extension_scripts :: proc() -> []Extension_Script {
	items := ext.list_workspace_scripts()
	out := make([]Extension_Script, len(items))
	for item, i in items {
		h := u64(1469598103934665603)
		for j in 0..<len(item.content) {
			h ~= u64(item.content[j])
			h *= 1099511628211
		}
		out[i] = Extension_Script{
			id = item.id,
			src = fmt.tprintf("/ext-assets/%s.js?v=%08x%08x", item.id, u32(h >> 32), u32(h & 0xffffffff)),
		}
	}
	return out
}
