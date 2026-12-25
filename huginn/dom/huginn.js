// Huginn minimal Wasm island loader / DOM bridge.
//
// - instantiates a js_wasm32 Odin module with the `env` DOM imports
// - provides the small `odin_env` subset the Odin runtime needs
// - owns a DOM node handle table (JS object refs stay here, never in Wasm)
// - scans <huginn-island name="..."> elements and calls the Wasm hydrate export
(function (global) {
	"use strict";

	const encoder = new TextEncoder();
	const decoder = new TextDecoder();
	const ISLAND_TAG = "huginn-island";
	const SVG_NS = "http://www.w3.org/2000/svg";
	// Elements that must be created in the SVG namespace, otherwise they render as
	// inert HTMLUnknownElements (e.g. icons built inside {#each} blocks).
	const SVG_TAGS = new Set([
		"svg", "g", "defs", "symbol", "use", "path", "rect", "circle", "ellipse",
		"line", "polyline", "polygon", "text", "tspan", "title", "desc",
		"linearGradient", "radialGradient", "stop", "clipPath", "mask", "pattern",
		"marker", "image", "foreignObject",
	]);

	function b64ToBytes(b64) {
		if (!b64) return new Uint8Array(0);
		if (typeof atob === "function") {
			const bin = atob(b64);
			const out = new Uint8Array(bin.length);
			for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
			return out;
		}
		if (typeof Buffer !== "undefined") {
			return new Uint8Array(Buffer.from(b64, "base64"));
		}
		return new Uint8Array(0);
	}

	async function load(wasm, options) {
		const opts = options || {};
		const documentRef = opts.document || (typeof document !== "undefined" ? document : null);
		const windowRef = opts.window || (typeof window !== "undefined" ? window : null);
		// Link prefetch defaults on; it can be disabled by Huginn.load options,
		// window.__HUGINN_CONFIG__.prefetch, or a [data-huginn-prefetch="off"]
		// element in the document (SSR pages use that for a per-site switch).
		const normalizePrefetch = value => {
			if (value === false || value === 0) return false;
			if (typeof value === "string") {
				const v = value.trim().toLowerCase();
				if (v === "off" || v === "false" || v === "0" || v === "no") return false;
			}
			return true;
		};
		let prefetchValue = opts.prefetch;
		if (prefetchValue === undefined || prefetchValue === null) {
			const globalCfg = global.__HUGINN_CONFIG__ || (windowRef && windowRef.__HUGINN_CONFIG__);
			if (globalCfg && globalCfg.prefetch !== undefined && globalCfg.prefetch !== null) {
				prefetchValue = globalCfg.prefetch;
			}
		}
		if ((prefetchValue === undefined || prefetchValue === null) && documentRef && typeof documentRef.querySelector === "function") {
			const marker = documentRef.querySelector("[data-huginn-prefetch]");
			if (marker && typeof marker.getAttribute === "function") {
				const attr = marker.getAttribute("data-huginn-prefetch");
				if (attr !== null && attr !== undefined && String(attr).trim() !== "") prefetchValue = attr;
			}
		}
		const prefetch = normalizePrefetch(prefetchValue);
		const handles = [null];
		const freeIds = [];
		const nodeIds = typeof WeakMap !== "undefined" ? new WeakMap() : null;
		const netControllers = new Map();
		const eventListeners = typeof WeakMap !== "undefined" ? new WeakMap() : null;
		let exports = null;
		let wasmLoading = null;
		const interactive = Array.isArray(opts.interactive) ? new Set(opts.interactive) : null;
		const islandRegistry = new Map();

		function registryAdd(name, el) {
			if (!name || !el) return;
			let list = islandRegistry.get(name);
			if (!list) { list = []; islandRegistry.set(name, list); }
			if (list.indexOf(el) < 0) list.push(el);
		}

		function registryRemove(el) {
			for (const [name, list] of islandRegistry) {
				const idx = list.indexOf(el);
				if (idx >= 0) list.splice(idx, 1);
			}
		}

		function islandsNamed(name) {
			const live = [];
			const seen = new Set();
			if (documentRef && typeof documentRef.querySelectorAll === "function") {
				const safe = String(name || "").replace(/"/g, '\\"');
				for (const el of documentRef.querySelectorAll('huginn-island[name="' + safe + '"]')) {
					seen.add(el); live.push(el); registryAdd(name, el);
				}
			}
			const cached = islandRegistry.get(name) || [];
			for (const el of cached) {
				if (el && el.isConnected !== false && !seen.has(el)) live.push(el);
			}
			return live;
		}

		function isInteractiveName(name) {
			return !interactive || interactive.has(name);
		}

		function dispatchIslandEvent(el, type, detail) {
			if (!el || typeof el.dispatchEvent !== "function") return;
			if (typeof CustomEvent === "function") {
				try { el.dispatchEvent(new CustomEvent(type, { bubbles: true, detail: detail || {} })); } catch (err) {}
			}
		}

		function needsWasmNow() {
			if (!interactive) return true;
			if (!documentRef || typeof documentRef.querySelectorAll !== "function") return false;
			const islands = documentRef.querySelectorAll(ISLAND_TAG);
			for (let i = 0; i < islands.length; i++) {
				const name = islands[i].getAttribute("name") || islands[i].getAttribute("data-name") || "";
				if (interactive.has(name)) return true;
			}
			return false;
		}

		function register(node) {
			if (!node) return 0;
			let id;
			if (freeIds.length > 0) {
				id = freeIds.pop();
				handles[id] = node;
			} else {
				handles.push(node);
				id = handles.length - 1;
			}
			if (nodeIds) {
				let ids = nodeIds.get(node);
				if (!ids) {
					ids = new Set();
					nodeIds.set(node, ids);
				}
				ids.add(id);
			}
			return id;
		}

		function releaseNode(node) {
			if (!node) return;
			if (nodeIds) {
				const ids = nodeIds.get(node);
				if (ids) {
					for (const id of ids) {
						handles[id] = null;
						freeIds.push(id);
					}
					nodeIds.delete(node);
				}
			}
			if (node.childNodes && node.childNodes.length) {
				const children = Array.from(node.childNodes);
				for (const c of children) releaseNode(c);
			}
		}

		function memoryBytes() {
			if (!exports || !exports.memory) return new Uint8Array(0);
			return new Uint8Array(exports.memory.buffer);
		}

		function readString(ptr, len) {
			if (!ptr || !len) return "";
			return decoder.decode(memoryBytes().slice(ptr, ptr + len));
		}

		function writeBytes(ptr, bytes) {
			if (!ptr || !bytes.length) return;
			memoryBytes().set(bytes, ptr);
		}

		function invokeEvent(id) {
			if (exports && typeof exports.huginn_event === "function") {
				exports.huginn_event(id);
			}
		}

		function findClosestForm(el) {
			let p = el;
			while (p) {
				if (p.nodeType === 1 && String(p.tagName || "").toLowerCase() === "form") return p;
				p = p.parentNode || p.parent || null;
			}
			return null;
		}

		function findFormField(el, name) {
			const form = findClosestForm(el);
			if (!form) return null;
			let field = null;
			if (form.elements && typeof form.elements.namedItem === "function") {
				field = form.elements.namedItem(name);
				if (field && field.value === undefined && field.length) field = field[0];
			}
			if (!field && typeof form.querySelectorAll === "function") {
				for (const f of form.querySelectorAll("[name]")) {
					if (f.getAttribute("name") === name) {
						field = f;
						break;
					}
				}
			}
			if (!field && Array.isArray(form.childNodes)) {
				const walk = (n) => {
					if (n.nodeType === 1 && typeof n.getAttribute === "function" && n.getAttribute("name") === name) return n;
					for (const c of n.childNodes || []) {
						const f = walk(c);
						if (f) return f;
					}
					return null;
				};
				field = walk(form);
			}
			return field;
		}

		function formFieldValue(field) {
			if (!field) return "";
			const kind = String(field.type || "").toLowerCase();
			if (kind === "checkbox" || kind === "radio") {
				return field.checked ? String(field.value != null ? field.value : "on") : "";
			}
			return field.value != null ? String(field.value) : "";
		}

		function writeOut(outPtr, outCap, raw) {
			const bytes = encoder.encode(raw);
			const cap = outCap | 0;
			const n = Math.min(bytes.length, cap > 0 ? cap : 0);
			if (n > 0) writeBytes(outPtr, bytes.subarray(0, n));
			return n;
		}

		function nodeParent(node) {
			return node ? (node.parentNode || node.parent || null) : null;
		}

		function detachNode(node) {
			const p = nodeParent(node);
			if (!p) return;
			if (typeof p.removeChild === "function") {
				try { p.removeChild(node); } catch (err) {}
			} else if (Array.isArray(p.childNodes)) {
				const i = p.childNodes.indexOf(node);
				if (i >= 0) p.childNodes.splice(i, 1);
			}
			if (node.parentNode === p) node.parentNode = null;
			if (node.parent === p) node.parent = null;
		}

		function attachNode(parent, node, ref) {
			if (!parent || !node) return;
			if (nodeParent(node)) detachNode(node);
			if (ref && typeof parent.insertBefore === "function") {
				parent.insertBefore(node, ref);
				return;
			}
			if (ref && Array.isArray(parent.childNodes)) {
				const i = parent.childNodes.indexOf(ref);
				if (i >= 0) parent.childNodes.splice(i, 0, node);
				else parent.childNodes.push(node);
				node.parentNode = parent;
				node.parent = parent;
				return;
			}
			if (typeof parent.appendChild === "function") {
				parent.appendChild(node);
				return;
			}
			if (Array.isArray(parent.childNodes)) {
				parent.childNodes.push(node);
				node.parentNode = parent;
				node.parent = parent;
			}
		}

		function walkDom(node, visit) {
			if (!node) return null;
			const hit = visit(node);
			if (hit) return hit;
			const kids = node.childNodes || [];
			for (const c of kids) {
				const found = walkDom(c, visit);
				if (found) return found;
			}
			return null;
		}

		function parseHtmlNodes(html) {
			if (!html) return [];
			if (documentRef && typeof documentRef.createElement === "function") {
				const tpl = documentRef.createElement("template");
				if (tpl && tpl.content && tpl.content.childNodes) {
					try { tpl.innerHTML = html; } catch (err) {}
					const nodes = Array.from(tpl.content.childNodes || []);
					if (nodes.length) return nodes;
				}
				const div = documentRef.createElement("div");
				if (div) {
					try { div.innerHTML = html; } catch (err) {}
					if (Array.isArray(div.childNodes) && div.childNodes.length) return Array.from(div.childNodes);
				}
			}
			if (documentRef && typeof documentRef.createTextNode === "function") {
				return [documentRef.createTextNode(html)];
			}
			return [];
		}

		function makeFragment() {
			if (documentRef && typeof documentRef.createDocumentFragment === "function") {
				return documentRef.createDocumentFragment();
			}
			const frag = {
				nodeType: 11,
				tagName: "#fragment",
				childNodes: [],
				parentNode: null,
				get firstChild() { return this.childNodes[0] || null; },
				get lastChild() { return this.childNodes[this.childNodes.length - 1] || null; },
				appendChild(child) {
					if (nodeParent(child)) detachNode(child);
					this.childNodes.push(child);
					child.parentNode = this;
					child.parent = this;
					return child;
				},
				insertBefore(child, ref) {
					if (nodeParent(child)) detachNode(child);
					const i = ref ? this.childNodes.indexOf(ref) : -1;
					if (i >= 0) this.childNodes.splice(i, 0, child);
					else this.childNodes.push(child);
					child.parentNode = this;
					child.parent = this;
					return child;
				},
				removeChild(child) {
					const i = this.childNodes.indexOf(child);
					if (i >= 0) this.childNodes.splice(i, 1);
					if (child.parentNode === this) child.parentNode = null;
					if (child.parent === this) child.parent = null;
					return child;
				},
			};
			return frag;
		}

		const imports = {
			env: {
				dom_first_child(node) {
					const el = handles[node];
					const child = el ? el.firstChild : null;
					return child ? register(child) : 0;
				},
				dom_next_sibling(node) {
					const el = handles[node];
					const sib = el ? el.nextSibling : null;
					return sib ? register(sib) : 0;
				},
				dom_find_slot(node, namePtr, nameLen) {
					const root = handles[node];
					if (!root) return 0;
					const want = readString(namePtr, nameLen);
					const walk = (el) => {
						const kids = el.childNodes || [];
						for (const c of kids) {
							if (c.nodeType === 1 && String(c.tagName || "").toLowerCase() === "huginn-slot") {
								const got = typeof c.getAttribute === "function" ? (c.getAttribute("data-slot") || "") : "";
								if (got === want) return c;
							}
							const found = walk(c);
							if (found) return found;
						}
						return null;
					};
					const found = walk(root);
					if (!found) return 0;
					const kids = found.childNodes || [];
					for (const k of kids) {
						if (k.nodeType === 1 && String(k.tagName || "").toLowerCase() === "huginn-slot-content") {
							return register(k);
						}
					}
					return register(found);
				},
				dom_set_text(node, ptr, len) {
					const el = handles[node];
					if (!el) return;
					const text = readString(ptr, len);
					if (el.nodeType === 3) {
						el.nodeValue = text;
					} else {
						el.textContent = text;
					}
				},
				dom_set_html(node, ptr, len) {
					const el = handles[node];
					if (!el) return;
					const html = readString(ptr, len);
					if (typeof el.innerHTML === "string") el.innerHTML = html;
					else if (el.attrs) el.attrs.innerHTML = html;
				},
				dom_set_value(node, ptr, len) {
					const el = handles[node];
					if (!el) return;
					const value = readString(ptr, len);
					if (typeof el.value === "string" || /^(input|textarea|select|option)$/i.test(el.tagName || "")) {
						el.value = value;
					} else if (typeof el.setAttribute === "function") {
						el.setAttribute("value", value);
					}
				},
				dom_set_bool_attr(node, namePtr, nameLen, on) {
					const el = handles[node];
					if (!el) return;
					const name = readString(namePtr, nameLen);
					const flag = !!on;
					if (flag && typeof el.setAttribute === "function") el.setAttribute(name, "");
					if (!flag && typeof el.removeAttribute === "function") el.removeAttribute(name);
					const key = name === "readonly" ? "readOnly" : name;
					if (key in el || /^(checked|disabled|hidden|selected|required|multiple|open)$/.test(name)) {
						el[key] = flag;
					} else if (!flag && el.attrs) {
						delete el.attrs[name];
					}
				},
				dom_get_checked(node) {
					const el = handles[node];
					return (el && el.checked) ? 1 : 0;
				},
				dom_get_value(node, outPtr, outCap) {
					const el = handles[node];
					const raw = (el && el.value != null) ? String(el.value) : "";
					const bytes = encoder.encode(raw);
					const cap = outCap | 0;
					const n = Math.min(bytes.length, cap > 0 ? cap : 0);
					if (n > 0) writeBytes(outPtr, bytes.subarray(0, n));
					return n;
				},
				dom_form_get(node, namePtr, nameLen, outPtr, outCap) {
					const el = handles[node];
					if (!el) return 0;
					const name = readString(namePtr, nameLen);
					const field = findFormField(el, name);
					return writeOut(outPtr, outCap, formFieldValue(field));
				},
				dom_form_checked(node, namePtr, nameLen) {
					const el = handles[node];
					if (!el) return 0;
					const name = readString(namePtr, nameLen);
					const field = findFormField(el, name);
					return field && field.checked ? 1 : 0;
				},
				dom_form_serialize(node, outPtr, outCap) {
					const el = handles[node];
					if (!el) return 0;
					const form = findClosestForm(el);
					if (!form) return 0;
					const parts = [];
					const add = (name, value) => {
						parts.push(
							encodeURIComponent(name).replace(/%20/g, "+") +
							"=" +
							encodeURIComponent(value).replace(/%20/g, "+")
						);
					};
					const controls = [];
					if (form.elements && form.elements.length !== undefined) {
						for (let i = 0; i < form.elements.length; i++) controls.push(form.elements[i]);
					} else if (typeof form.querySelectorAll === "function") {
						for (const f of form.querySelectorAll("input,textarea,select,button")) controls.push(f);
					} else if (Array.isArray(form.childNodes)) {
						const walk = (n) => {
							if (n.nodeType === 1 && ["input", "textarea", "select", "button"].includes(String(n.tagName || "").toLowerCase())) controls.push(n);
							for (const c of n.childNodes || []) walk(c);
						};
						walk(form);
					}
					for (const c of controls) {
						const name = typeof c.getAttribute === "function" ? c.getAttribute("name") : c.name;
						if (!name || c.disabled) continue;
						const tag = String(c.tagName || "").toLowerCase();
						if (tag === "button") continue;
						const kind = String(c.type || "").toLowerCase();
						if ((kind === "checkbox" || kind === "radio") && !c.checked) continue;
						if (kind === "submit" || kind === "image" || kind === "reset") continue;
						const value = c.value != null ? String(c.value) : "";
						add(name, value);
					}
					return writeOut(outPtr, outCap, parts.join("&"));
				},
				dom_set_attr(node, namePtr, nameLen, valPtr, valLen) {
					const el = handles[node];
					if (!el) return;
					const name = readString(namePtr, nameLen);
					const value = readString(valPtr, valLen);
					if (typeof el.setAttribute === "function") {
						el.setAttribute(name, value);
					} else {
						el.attrs = el.attrs || {};
						el.attrs[name] = value;
					}
				},
				dom_set_display(node, visible) {
					const el = handles[node];
					if (!el) return;
					if (!el.style) el.style = {};
					el.style.display = visible ? "contents" : "none";
				},
				dom_create_element(tagPtr, tagLen) {
					if (!documentRef) return 0;
					const raw = readString(tagPtr, tagLen);
					const tag = raw.toLowerCase();
					if (SVG_TAGS.has(raw) || SVG_TAGS.has(tag)) {
						if (typeof documentRef.createElementNS === "function") {
							return register(documentRef.createElementNS(SVG_NS, raw));
						}
					}
					if (typeof documentRef.createElement !== "function") return 0;
					return register(documentRef.createElement(raw));
				},
				dom_create_text(ptr, len) {
					if (!documentRef || typeof documentRef.createTextNode !== "function") return 0;
					const text = readString(ptr, len);
					return register(documentRef.createTextNode(text));
				},
				dom_create_comment(ptr, len) {
					const text = readString(ptr, len);
					if (documentRef && typeof documentRef.createComment === "function") {
						return register(documentRef.createComment(text));
					}
					return register({ nodeType: 8, nodeValue: text, parentNode: null, childNodes: [] });
				},
				dom_create_fragment() {
					return register(makeFragment());
				},
				dom_find_attr(node, namePtr, nameLen, valPtr, valLen) {
					const root = handles[node];
					if (!root) return 0;
					const name = readString(namePtr, nameLen);
					const value = readString(valPtr, valLen);
					const found = walkDom(root, (el) => {
						if (el && el.nodeType === 1 && typeof el.getAttribute === "function" && el.getAttribute(name) === value) return el;
						return null;
					});
					return found ? register(found) : 0;
				},
				dom_find_comment(node, textPtr, textLen) {
					const root = handles[node];
					if (!root) return 0;
					const text = readString(textPtr, textLen);
					const found = walkDom(root, (el) => {
						if (el && el.nodeType === 8 && String(el.nodeValue || el.textContent || "") === text) return el;
						return null;
					});
					return found ? register(found) : 0;
				},
				dom_branch_clear(start, end) {
					const s = handles[start];
					const e = handles[end];
					if (!s || !e) return 0;
					let n = s.nextSibling;
					while (n && n !== e) {
						const next = n.nextSibling;
						releaseNode(n);
						detachNode(n);
						n = next;
					}
					return 1;
				},
				dom_range_set_html(start, end, ptr, len) {
					const s = handles[start];
					const e = handles[end];
					if (!s || !e) return 0;
					const parent = nodeParent(e);
					if (!parent) return 0;
					let n = s.nextSibling;
					while (n && n !== e) {
						const next = n.nextSibling;
						releaseNode(n);
						detachNode(n);
						n = next;
					}
					const html = readString(ptr, len);
					if (!html) return 1;
					for (const node of parseHtmlNodes(html)) {
						attachNode(parent, node, e);
					}
					return 1;
				},
				dom_branch_capture(start, end, frag) {
					const s = handles[start];
					const e = handles[end];
					const f = handles[frag];
					if (!s || !e || !f) return 0;
					let n = s.nextSibling;
					while (n && n !== e) {
						const next = n.nextSibling;
						attachNode(f, n, null);
						n = next;
					}
					return 1;
				},
				dom_branch_restore(start, end, frag) {
					const s = handles[start];
					const e = handles[end];
					const f = handles[frag];
					if (!s || !e || !f) return 0;
					const parent = nodeParent(e);
					if (!parent) return 0;
					while (f.firstChild) {
						const n = f.firstChild;
						attachNode(parent, n, e);
					}
					return 1;
				},
				dom_insert_before(ref, child) {
					const r = handles[ref];
					const c = handles[child];
					if (!r || !c) return 0;
					const parent = nodeParent(r);
					if (!parent) return 0;
					attachNode(parent, c, r);
					return 1;
				},
				dom_detach_node(node) {
					const n = handles[node];
					if (!n) return 0;
					detachNode(n);
					releaseNode(n);
					return 1;
				},
				dom_reorder_between(start, end, idsPtr, len) {
					const s = handles[start];
					const e = handles[end];
					const parent = nodeParent(e);
					if (!s || !e || !parent || len < 0) return 0;
					if (len === 0) return 1;
					const mem = memoryBytes();
					for (let i = 0; i < len; i++) {
						const off = idsPtr + i * 4;
						const id = (mem[off] | (mem[off + 1] << 8) | (mem[off + 2] << 16) | (mem[off + 3] << 24)) >>> 0;
						const node = handles[id];
						if (node) attachNode(parent, node, e);
					}
					return 1;
				},
				dom_append_child(parent, child) {
					const p = handles[parent];
					const c = handles[child];
					if (!p || !c) return 0;
					if (typeof p.appendChild === "function") {
						p.appendChild(c);
					} else if (Array.isArray(p.childNodes)) {
						c.parent = p;
						p.childNodes.push(c);
					} else {
						return 0;
					}
					return 1;
				},
				dom_move_children(dst, src) {
					const d = handles[dst];
					const s = handles[src];
					if (!d || !s) return 0;
					let child = s.firstChild;
					while (child) {
						detachNode(child);
						attachNode(d, child, null);
						child = s.firstChild;
					}
					return 1;
				},
				dom_remove_child(parent, child) {
					const p = handles[parent];
					const c = handles[child];
					if (!p || !c) return 0;
					if (typeof p.removeChild === "function") {
						if (c.parentNode === p || (p.childNodes && Array.prototype.indexOf.call(p.childNodes, c) >= 0)) {
							p.removeChild(c);
						}
					} else if (Array.isArray(p.childNodes)) {
						const idx = p.childNodes.indexOf(c);
						if (idx >= 0) p.childNodes.splice(idx, 1);
						if (c.parent === p) c.parent = null;
					}
					releaseNode(c);
					return 1;
				},
				dom_reorder_children(parent, idsPtr, len) {
					const p = handles[parent];
					if (!p || !idsPtr || len <= 0) return;
					const mem = memoryBytes();
					const nodes = [];
					for (let i = 0; i < len; i++) {
						const off = idsPtr + i * 4;
						const id = (mem[off] | (mem[off + 1] << 8) | (mem[off + 2] << 16) | (mem[off + 3] << 24)) >>> 0;
						nodes.push(handles[id]);
					}
					if (typeof p.insertBefore === "function" && p.childNodes) {
						for (let i = 0; i < nodes.length; i++) {
							const desired = nodes[i];
							if (!desired) continue;
							const current = p.childNodes[i] || null;
							if (current !== desired) {
								p.insertBefore(desired, current);
							}
						}
					} else if (Array.isArray(p.childNodes)) {
						p.childNodes = nodes.filter(Boolean);
						for (const c of p.childNodes) c.parent = p;
					}
				},
				dom_clear_children(parent) {
					const p = handles[parent];
					if (!p) return;
					const children = p.childNodes ? Array.from(p.childNodes) : [];
					for (const c of children) releaseNode(c);
					if (typeof p.replaceChildren === "function") {
						p.replaceChildren();
					} else if (Array.isArray(p.childNodes)) {
						for (const c of p.childNodes) c.parent = null;
						p.childNodes.length = 0;
					}
				},
				js_net_fetch(handle, urlPtr, urlLen, method, headersPtr, headersLen, bodyPtr, bodyLen) {
					const url = readString(urlPtr, urlLen);
					const methodName = ["GET", "POST", "PUT", "DELETE", "PATCH"][method] || "GET";
					const headers = {};
					const headerText = readString(headersPtr, headersLen);
					if (headerText) {
						for (const line of headerText.split("\n")) {
							const idx = line.indexOf(":");
							if (idx > 0) {
								headers[line.slice(0, idx).trim()] = line.slice(idx + 1).trim();
							}
						}
					}
					const body = (bodyLen > 0) ? memoryBytes().slice(bodyPtr, bodyPtr + bodyLen) : undefined;
					const controller = new AbortController();
					netControllers.set(handle, controller);
					const fetchImpl = opts.fetchImpl || (typeof fetch !== "undefined" ? fetch : null);
					const finishError = (msg) => {
						const bytes = encoder.encode(msg);
						const ptr = bytes.length ? exports.huginn_alloc(bytes.length) : 0;
						if (ptr) writeBytes(ptr, bytes);
						if (typeof exports.huginn_net_done === "function") {
							exports.huginn_net_done(handle, 0, 0, 0, ptr, bytes.length);
						}
						if (ptr) exports.huginn_free(ptr, bytes.length);
						netControllers.delete(handle);
					};
					if (!fetchImpl) {
						Promise.resolve().then(() => finishError("fetch unavailable"));
						return;
					}
					Promise.resolve()
						.then(() => fetchImpl(url, {
							method: methodName,
							headers: headers,
							body: body,
							signal: controller.signal,
						}))
						.then(async (resp) => {
							const raw = (resp && typeof resp.arrayBuffer === "function")
								? new Uint8Array(await resp.arrayBuffer())
								: encoder.encode(String((resp && resp.body) || ""));
							if (resp && resp.ok === false) {
								const msg = encoder.encode("HTTP " + resp.status);
								const eptr = msg.length ? exports.huginn_alloc(msg.length) : 0;
								if (eptr) writeBytes(eptr, msg);
								const bptr = raw.length ? exports.huginn_alloc(raw.length) : 0;
								if (bptr) writeBytes(bptr, raw);
								if (typeof exports.huginn_net_done === "function") {
									exports.huginn_net_done(handle, 0, bptr, raw.length, eptr, msg.length);
								}
								if (bptr) exports.huginn_free(bptr, raw.length);
								if (eptr) exports.huginn_free(eptr, msg.length);
								netControllers.delete(handle);
								return;
							}
							const bptr = raw.length ? exports.huginn_alloc(raw.length) : 0;
							if (bptr) writeBytes(bptr, raw);
							if (typeof exports.huginn_net_done === "function") {
								exports.huginn_net_done(handle, 1, bptr, raw.length, 0, 0);
							}
							if (bptr) exports.huginn_free(bptr, raw.length);
							netControllers.delete(handle);
						})
						.catch((err) => {
							finishError(String((err && err.message) || err || "fetch failed"));
						});
				},
				js_net_cancel(handle) {
					const controller = netControllers.get(handle);
					if (controller && typeof controller.abort === "function") controller.abort();
				},
				js_rpc_call(callId, namePtr, nameLen, bodyPtr, bodyLen) {
					const name = readString(namePtr, nameLen);
					const body = (bodyLen > 0)
						? memoryBytes().slice(bodyPtr, bodyPtr + bodyLen)
						: new Uint8Array(0);
					const url = (opts.baseUrl || "") + "/__huginn/action/" + encodeURIComponent(name);
					const fetchImpl = opts.fetchImpl || (typeof fetch !== "undefined" ? fetch : null);
					const finishError = (msg) => {
						const bytes = encoder.encode(msg);
						const ptr = bytes.length ? exports.huginn_alloc(bytes.length) : 0;
						if (ptr) writeBytes(ptr, bytes);
						if (typeof exports.huginn_rpc_done === "function") {
							exports.huginn_rpc_done(callId, 0, 0, 0, ptr, bytes.length);
						}
						if (ptr) exports.huginn_free(ptr, bytes.length);
					};
					if (!fetchImpl) {
						Promise.resolve().then(() => finishError("fetch unavailable"));
						return;
					}
					Promise.resolve()
						.then(() => fetchImpl(url, {
							method: "POST",
							headers: { "Content-Type": "application/octet-stream" },
							body: body,
						}))
						.then(async (resp) => {
							const raw = (resp && typeof resp.arrayBuffer === "function")
								? new Uint8Array(await resp.arrayBuffer())
								: new Uint8Array(0);
							const bptr = raw.length ? exports.huginn_alloc(raw.length) : 0;
							if (bptr) writeBytes(bptr, raw);
							if (resp && resp.ok === false) {
								const msg = encoder.encode("HTTP " + resp.status);
								const eptr = msg.length ? exports.huginn_alloc(msg.length) : 0;
								if (eptr) writeBytes(eptr, msg);
								if (typeof exports.huginn_rpc_done === "function") {
									exports.huginn_rpc_done(callId, 0, bptr, raw.length, eptr, msg.length);
								}
								if (eptr) exports.huginn_free(eptr, msg.length);
							} else {
								if (typeof exports.huginn_rpc_done === "function") {
									exports.huginn_rpc_done(callId, 1, bptr, raw.length, 0, 0);
								}
							}
							if (bptr) exports.huginn_free(bptr, raw.length);
						})
						.catch((err) => {
							finishError(String((err && err.message) || err || "rpc failed"));
						});
				},
				dom_hydrate_island(node) {
					const el = handles[node];
					if (!el) return 0;
					return hydrateElement(el) ? 1 : 0;
				},
				dom_destroy_island(node) {
					const el = handles[node];
					if (el) destroyIsland(el);
				},
				dom_dispatch_event(node, evPtr, evLen, detailPtr, detailLen) {
					const el = handles[node];
					if (!el || typeof el.dispatchEvent !== "function") return;
					const name = readString(evPtr, evLen);
					const detail = readString(detailPtr, detailLen);
					try {
						const ev = typeof CustomEvent === "function"
							? new CustomEvent(name, { bubbles: true, detail })
							: { type: name, detail, bubbles: true };
						el.dispatchEvent(ev);
					} catch (err) {}
				},
				dom_add_event(node, evPtr, evLen, callbackId, flags) {
					const el = handles[node];
					if (!el || typeof el.addEventListener !== "function") return;
					const name = readString(evPtr, evLen);
					const prevent = (flags & 1) !== 0;
					const stop = (flags & 2) !== 0;
					const listener = function (ev) {
						if (prevent && ev && typeof ev.preventDefault === "function") ev.preventDefault();
						if (stop && ev && typeof ev.stopPropagation === "function") ev.stopPropagation();
						let dptr = 0, dlen = 0;
						try {
							const detail = (ev && ev.detail !== undefined && ev.detail !== null) ? String(ev.detail) : "";
							if (detail && exports && typeof exports.huginn_alloc === "function") {
								const bytes = encoder.encode(detail);
								dptr = exports.huginn_alloc(bytes.length);
								writeBytes(dptr, bytes);
								dlen = bytes.length;
							}
							if (exports && typeof exports.huginn_event_detail === "function") {
								exports.huginn_event_detail(dptr, dlen);
							}
						} catch (err) {}
						invokeEvent(callbackId);
						if (dptr && exports && typeof exports.huginn_free === "function") {
							exports.huginn_free(dptr, dlen);
						}
					};
					el.addEventListener(name, listener);
					if (eventListeners) {
						let map = eventListeners.get(el);
						if (!map) {
							map = new Map();
							eventListeners.set(el, map);
						}
						let list = map.get(name);
						if (!list) {
							list = [];
							map.set(name, list);
						}
						list.push({ fn: listener, id: callbackId });
					}
				},
			},
			odin_env: {
				write(fd, ptr, len) {
					const text = readString(ptr, len);
					if (fd === 2) {
						if (typeof console !== "undefined") console.error(text);
					} else {
						if (typeof console !== "undefined") console.log(text);
					}
				},
				trap() { throw new Error("Odin wasm trap"); },
				abort() { throw new Error("Odin wasm abort"); },
				rand_bytes(ptr, len) {
					const view = memoryBytes().subarray(ptr, ptr + len);
					if (typeof crypto !== "undefined" && crypto.getRandomValues) {
						crypto.getRandomValues(view);
					} else {
						for (let i = 0; i < view.length; i++) view[i] = (Math.random() * 256) | 0;
					}
				},
				time_now() { return BigInt(Date.now()); },
				tick_now() {
					return (typeof performance !== "undefined" && performance.now)
						? performance.now()
						: Date.now();
				},
				time_sleep() {},
			},
		};

		async function loadWasmBytes() {
			let bytes;
			if (typeof wasm === "string") {
				const response = await fetch(wasm);
				if (!response.ok) throw new Error("failed to load wasm: HTTP " + response.status);
				bytes = await response.arrayBuffer();
			} else if (wasm instanceof ArrayBuffer) {
				bytes = wasm;
			} else if (ArrayBuffer.isView(wasm)) {
				bytes = wasm.buffer.slice(wasm.byteOffset, wasm.byteOffset + wasm.byteLength);
			} else {
				throw new TypeError("load: wasm must be a URL string, ArrayBuffer, or typed array");
			}
			const instantiated = await WebAssembly.instantiate(bytes, imports);
			exports = instantiated.instance.exports;
			if (exports._start) exports._start();
		}

		async function ensureWasm() {
			if (exports) return true;
			if (wasmLoading) return wasmLoading;
			wasmLoading = loadWasmBytes().catch((err) => {
				wasmLoading = null;
				throw err;
			});
			return wasmLoading;
		}

		function alloc(bytes) {
			if (!bytes || bytes.length === 0) return 0;
			const ptr = exports.huginn_alloc(bytes.length);
			writeBytes(ptr, bytes);
			return ptr;
		}

		function free(ptr, len) {
			if (ptr && len > 0 && typeof exports.huginn_free === "function") {
				exports.huginn_free(ptr, len);
			}
		}

		function islandScopeKind(el) {
			const attr = (node, name) => node && typeof node.hasAttribute === "function" && node.hasAttribute(name);
			if (attr(el, "data-huginn-layout")) return 1;
			if (attr(el, "data-huginn-route")) return 0;
			let p = el ? (el.parentNode || el.parent || null) : null;
			while (p) {
				if (p.nodeType === 1 && p.tagName && String(p.tagName).toLowerCase() === ISLAND_TAG) {
					if (attr(p, "data-huginn-route")) return 0;
					if (attr(p, "data-huginn-layout")) return 1;
				}
				p = p.parentNode || p.parent || null;
			}
			return 0;
		}

		function hydrateElement(el) {
			const name = el.getAttribute("name") || el.getAttribute("data-name") || "";
			registryAdd(name, el);
			if (!isInteractiveName(name)) {
				if (typeof el.setAttribute === "function") el.setAttribute("data-huginn-hydrated", "static");
				return 0;
			}
			if (!exports) {
				hydrateLater(el);
				return 0;
			}
			const props = b64ToBytes(el.getAttribute("data-props") || "");
			const nameBytes = encoder.encode(name);
			dispatchIslandEvent(el, "huginn:hydrate", { name });
			const namePtr = alloc(nameBytes);
			const propsPtr = alloc(props);
			const root = register(el);
			const scopeKind = islandScopeKind(el);
			let ok = 0;
			try {
				if (typeof exports.huginn_hydrate === "function") {
					ok = exports.huginn_hydrate(root, namePtr, nameBytes.length, propsPtr, props.length, scopeKind);
				}
			} catch (err) {
				if (typeof console !== "undefined" && console.error) console.error("Huginn hydrate failed:", err);
			}
			// Expose hydration state for tests, debugging and progressive enhancement.
			if (typeof el.setAttribute === "function") {
				el.setAttribute("data-huginn-hydrated", ok ? "1" : "error");
			}
			free(namePtr, nameBytes.length);
			free(propsPtr, props.length);
			if (ok) {
				dispatchIslandEvent(el, "huginn:hydrated", { name });
			} else {
				if (typeof console !== "undefined" && console.warn) console.warn("Huginn: island did not hydrate:", name || "(unnamed)");
				dispatchIslandEvent(el, "huginn:hydration-error", { name });
			}
			return ok;
		}

		function hydrateLater(el) {
			if (!el || el.__huginnPending) return;
			el.__huginnPending = true;
			if (typeof el.setAttribute === "function") el.setAttribute("data-huginn-hydrated", "pending");
			ensureWasm().then(() => {
				el.__huginnPending = false;
				if (el.isConnected === false) return;
				if (el.getAttribute("data-huginn-hydrated") === "pending") hydrateElement(el);
			}).catch((err) => {
				el.__huginnPending = false;
				if (typeof el.setAttribute === "function") el.setAttribute("data-huginn-hydrated", "error");
				if (typeof console !== "undefined" && console.warn) console.warn("Huginn: wasm load failed:", err);
				dispatchIslandEvent(el, "huginn:hydration-error", { name: el.getAttribute("name") || "", error: String((err && err.message) || err) });
			});
		}

		function notifyDestroy(root) {
			if (!root || root.nodeType !== 1) return;
			const islands = [];
			if (String(root.tagName || "").toLowerCase() === ISLAND_TAG) islands.push(root);
			if (typeof root.querySelectorAll === "function") {
				const nested = root.querySelectorAll(ISLAND_TAG);
				for (let i = 0; i < nested.length; i++) islands.push(nested[i]);
			}
			for (let i = 0; i < islands.length; i++) {
				dispatchIslandEvent(islands[i], "huginn:destroy", { name: islands[i].getAttribute("name") || "" });
			}
		}

		const hydrationQueue = [];
		let hydrationFlushScheduled = false;

		function islandInViewport(el) {
			if (!el || typeof el.getBoundingClientRect !== "function") return true;
			try {
				const rect = el.getBoundingClientRect();
				const height = (windowRef && windowRef.innerHeight) || 800;
				return rect.bottom >= -120 && rect.top <= height + 200;
			} catch (err) {
				return true;
			}
		}

		function hydrateWhenIdle(el) {
			if (!el || hydrationQueue.indexOf(el) >= 0) return;
			hydrationQueue.push(el);
			if (hydrationFlushScheduled) return;
			hydrationFlushScheduled = true;
			const flush = () => {
				hydrationFlushScheduled = false;
				// Bounded batches keep long pages responsive between island hydrations.
				for (let i = 0; i < 2 && hydrationQueue.length > 0; i++) {
					const next = hydrationQueue.shift();
					if (next && next.isConnected !== false) hydrateElement(next);
				}
				if (hydrationQueue.length > 0) hydrateWhenIdleNext();
			};
			hydrationWhenIdleNext(flush);
		}

		function hydrationWhenIdleNext(flush) {
			if (typeof requestIdleCallback === "function") {
				requestIdleCallback(flush || (() => { hydrationFlushScheduled = false; if (hydrationQueue.length) hydrateWhenIdle(hydrationQueue.shift()); }), { timeout: 200 });
			} else {
				setTimeout(flush || (() => { hydrationFlushScheduled = false; if (hydrationQueue.length) hydrateWhenIdle(hydrationQueue.shift()); }), 16);
			}
		}

		function scheduleHydration(el) {
			if (!el || el.nodeType !== 1) return;
			const name = el.getAttribute("name") || el.getAttribute("data-name") || "";
			if (!isInteractiveName(name)) {
				hydrateElement(el);
				return;
			}
			const state = el.getAttribute("data-huginn-hydrated");
			if (state === "1" || state === "pending" || state === "error") return;
			if (islandInViewport(el)) {
				hydrateElement(el);
				return;
			}
			if (!el.__huginnObserved && typeof IntersectionObserver === "function") {
				el.__huginnObserved = true;
				try {
					const io = new IntersectionObserver((entries) => {
						for (let i = 0; i < entries.length; i++) {
							if (entries[i].isIntersecting) {
								io.disconnect();
								el.__huginnObserved = false;
								hydrateElement(el);
								break;
							}
						}
					}, { rootMargin: "200px" });
					io.observe(el);
					return;
				} catch (err) {
					el.__huginnObserved = false;
				}
			}
			hydrateWhenIdle(el);
		}

		function hydrateAll() {
			if (!documentRef) return;
			const islands = documentRef.querySelectorAll(ISLAND_TAG);
			for (let i = 0; i < islands.length; i++) scheduleHydration(islands[i]);
		}

		function hydrateSubtree(rootEl) {
			if (!rootEl || rootEl.nodeType !== 1) return;
			if (String(rootEl.tagName || "").toLowerCase() === ISLAND_TAG) {
				scheduleHydration(rootEl);
			}
			if (typeof rootEl.querySelectorAll === "function") {
				const islands = rootEl.querySelectorAll(ISLAND_TAG);
				for (let i = 0; i < islands.length; i++) scheduleHydration(islands[i]);
			}
		}

		const pageCache = new Map();
		const inflightPages = new Map();
		const scrollPositions = new Map();
		const PAGE_CACHE_TTL = 5000;
		const PAGE_CACHE_LIMIT = 32;
		let currentKey = "";
		let navSeq = 0;
		if (windowRef && windowRef.location) {
			currentKey = windowRef.location.pathname + windowRef.location.search;
		}

		function setNavigating(on) {
			if (!documentRef || !documentRef.documentElement) return;
			const de = documentRef.documentElement;
			if (on) {
				if (typeof de.setAttribute === "function") de.setAttribute("data-huginn-navigating", "1");
			} else if (typeof de.removeAttribute === "function") {
				de.removeAttribute("data-huginn-navigating");
			}
		}

		function pageBase() {
			return (windowRef && windowRef.location && windowRef.location.href) ||
				(documentRef && documentRef.baseURI) || "http://localhost/";
		}

		const INTERACTION_TTL_MS = 1500;
		let lastInteraction = null;

		function cleanInteraction(value, limit) {
			if (!value) return "";
			const raw = String(value);
			let out = "";
			for (let i = 0; i < raw.length && out.length < limit; i++) {
				const ch = raw[i];
				if (/[A-Za-z0-9_.:\/@\-,=+]/.test(ch)) out += ch;
			}
			return out;
		}

		function nodeAttr(el, name) {
			if (!el || el.nodeType !== 1 || typeof el.getAttribute !== "function") return "";
			const v = el.getAttribute(name);
			return v == null ? "" : String(v);
		}

		function closestAttr(el, name) {
			let node = el;
			while (node && node.nodeType === 1) {
				if (typeof node.hasAttribute === "function" && node.hasAttribute(name)) return node;
				node = node.parentNode;
			}
			return null;
		}

		function interactionPath(raw) {
			const src = String(raw || "").trim();
			if (!src) return "";
			try {
				const u = new URL(src, pageBase());
				const baseUrl = new URL(pageBase());
				if (u.origin !== baseUrl.origin) return "";
				return cleanInteraction(u.pathname, 80);
			} catch (err) {
				return cleanInteraction(src.split(/[?#]/)[0], 80);
			}
		}

		function describeInteraction(el, kind, form, submitter) {
			if (!el && !form) return null;
			const tag = el && el.tagName ? String(el.tagName).toLowerCase() : "";
			const anchor = tag === "a" ? el : null;
			const idEl = closestAttr(el || form, "data-ui-id");
			const id = cleanInteraction(idEl ? nodeAttr(idEl, "data-ui-id") : "", 56);
			const fallback = kind === "submit" ? "form" : kind === "change" ? "control" : (anchor || kind === "prefetch" ? "link" : "button");
			const origin = cleanInteraction(kind + ":" + (id || fallback), 64);
			if (!origin) return null;
			const parts = [];
			const ctxEl = closestAttr(el || form, "data-ui-context");
			const ctx = cleanInteraction(ctxEl ? nodeAttr(ctxEl, "data-ui-context") : "", 96);
			if (ctx) parts.push(ctx);
			if (kind === "submit" && form) {
				const action = nodeAttr(form, "action") || (windowRef && windowRef.location ? windowRef.location.pathname : "/");
				const actionPath = interactionPath(action);
				if (actionPath) parts.push("action=" + actionPath);
				if (submitter) {
					const n = cleanInteraction(nodeAttr(submitter, "name"), 20);
					const v = cleanInteraction(nodeAttr(submitter, "value"), 24);
					if (n && v && n.indexOf("=") < 0 && v.indexOf("=") < 0) parts.push("field=" + n + ":" + v);
				}
			} else if (kind === "change") {
				const n = cleanInteraction(nodeAttr(el, "name"), 24);
				if (n) parts.push("field=" + n);
			} else {
				if (anchor) {
					const href = interactionPath(nodeAttr(anchor, "href"));
					if (href) parts.push("href=" + href);
				}
				const formEl = el && typeof el.closest === "function" ? el.closest("form") : null;
				const actionPath = formEl ? interactionPath(nodeAttr(formEl, "action")) : "";
				if (actionPath) parts.push("action=" + actionPath);
			}
			return { origin: origin, context: cleanInteraction(parts.join(","), 128) };
		}

		function rememberInteraction(desc) {
			if (!desc || !desc.origin) { lastInteraction = null; return; }
			const loc = windowRef && windowRef.location ? windowRef.location : null;
			lastInteraction = { origin: desc.origin, context: desc.context || "", at: Date.now(), path: loc ? loc.pathname + loc.search : "" };
		}

		function currentInteractionHeaders() {
			if (!lastInteraction) return null;
			if (Date.now() - lastInteraction.at > INTERACTION_TTL_MS) { lastInteraction = null; return null; }
			const loc = windowRef && windowRef.location ? windowRef.location : null;
			if (loc && lastInteraction.path && loc.pathname + loc.search !== lastInteraction.path) return null;
			return { origin: lastInteraction.origin, context: lastInteraction.context };
		}

		function withInteractionHeaders(base) {
			const out = Object.assign({}, base || {});
			const ih = currentInteractionHeaders();
			if (ih) {
				out["X-Huginn-Interaction"] = ih.origin;
				if (ih.context) out["X-Huginn-Interaction-Context"] = ih.context;
			}
			return out;
		}

		function installInteractionCapture() {
			if (!documentRef || typeof documentRef.addEventListener !== "function") return;
			if (documentRef.__huginnInteractionCapture) return;
			documentRef.__huginnInteractionCapture = true;
			documentRef.addEventListener("click", (ev) => {
				if (!ev) return;
				const target = ev.target;
				let actionEl = closestAttr(target, "data-ui-id");
				if (!actionEl) {
					let node = target;
					while (node && node.nodeType === 1) {
						const tag = String(node.tagName || "").toLowerCase();
						if (tag === "a" || tag === "button" || tag === "summary" || tag === "label" || nodeAttr(node, "role") === "button" || (typeof node.hasAttribute === "function" && (node.hasAttribute("data-dialog-open") || node.hasAttribute("data-command-item")))) {
							actionEl = node;
							break;
						}
						node = node.parentNode;
					}
				}
				if (!actionEl) { lastInteraction = null; return; }
				rememberInteraction(describeInteraction(actionEl, "click"));
			}, true);
			documentRef.addEventListener("submit", (ev) => {
				if (!ev) return;
				const form = ev.target;
				if (!form || !form.tagName || String(form.tagName).toLowerCase() !== "form") return;
				const submitter = ev.submitter || null;
				rememberInteraction(describeInteraction(submitter || form, "submit", form, submitter));
			}, true);
			documentRef.addEventListener("change", (ev) => {
				if (!ev) return;
				const target = ev.target;
				if (!target) return;
				if (!closestAttr(target, "data-ui-id")) return;
				rememberInteraction(describeInteraction(target, "change"));
			}, true);
		}

		function installFetchAttribution() {
			if (!windowRef || typeof windowRef.fetch !== "function" || windowRef.__huginnFetchAttributed) return;
			const origFetch = windowRef.fetch;
			windowRef.fetch = function(input, init) {
				let nextInit = init;
				try {
					if (typeof input === "string") {
						const url = new URL(input, pageBase());
						const baseUrl = new URL(pageBase());
						if (url.origin === baseUrl.origin && url.pathname !== "/workspace/settings/telemetry/data") {
							const ih = currentInteractionHeaders();
							if (ih) {
								const src = init || {};
								const h = src.headers;
								const has = (name) => {
									if (!h) return false;
									if (typeof h.has === "function") return h.has(name);
									if (Array.isArray(h)) return h.some((p) => String(p[0]).toLowerCase() === name.toLowerCase());
									if (typeof h === "object") return Object.keys(h).some((k) => k.toLowerCase() === name.toLowerCase());
									return false;
								};
								if (!has("X-Huginn-Interaction")) {
									if (typeof Headers !== "undefined" && h instanceof Headers) {
										const nh = new Headers(h);
										nh.set("X-Huginn-Interaction", ih.origin);
										if (ih.context) nh.set("X-Huginn-Interaction-Context", ih.context);
										nextInit = Object.assign({}, src, { headers: nh });
									} else if (Array.isArray(h)) {
										const extra = [["X-Huginn-Interaction", ih.origin]];
										if (ih.context) extra.push(["X-Huginn-Interaction-Context", ih.context]);
										nextInit = Object.assign({}, src, { headers: h.concat(extra) });
									} else {
										const out = {};
										if (h && typeof h === "object") for (const k of Object.keys(h)) out[k] = h[k];
										out["X-Huginn-Interaction"] = ih.origin;
										if (ih.context) out["X-Huginn-Interaction-Context"] = ih.context;
										nextInit = Object.assign({}, src, { headers: out });
									}
								}
							}
						}
					}
				} catch (err) {}
				return nextInit === init ? origFetch.apply(this, arguments) : origFetch.call(this, input, nextInit);
			};
			windowRef.__huginnFetchAttributed = true;
		}

		function fetchPage(key, prefetchOnly = false) {
			const cached = pageCache.get(key);
			if (cached && Date.now() - cached.ts < PAGE_CACHE_TTL) {
				return Promise.resolve(cached);
			}
			if (inflightPages.has(key)) return inflightPages.get(key);
			const fetchImpl = opts.fetchImpl || (typeof fetch !== "undefined" ? fetch : null);
			if (!fetchImpl) return Promise.reject(new Error("no fetch for navigation"));
			const p = (async () => {
				const navHeaders = { "X-Huginn-Navigation": "1", "X-Huginn-Fragment": "1" };
				if (prefetchOnly) navHeaders["X-Huginn-Prefetch"] = "1";
				const resp = await fetchImpl(key, {
					headers: withInteractionHeaders(navHeaders),
				});
				if (!resp || resp.ok === false) throw new Error("navigation fetch failed");
				const ctype = resp.headers && typeof resp.headers.get === "function"
					? (resp.headers.get("content-type") || "").toLowerCase()
					: "";
				if (ctype && !ctype.includes("text/html")) throw new Error("not an HTML document");
				const html = await resp.text();
				let finalKey = key;
				if (resp.url) {
					try {
						const u = new URL(resp.url, pageBase());
						finalKey = u.pathname + u.search;
					} catch (err) {}
				}
				const fragment = !!(resp.headers && typeof resp.headers.get === "function" && resp.headers.get("x-huginn-fragment") === "1");
				const entry = { html, ts: Date.now(), url: finalKey, fragment };
				pageCache.set(key, entry);
				while (pageCache.size > PAGE_CACHE_LIMIT) {
					const oldest = pageCache.keys().next().value;
					pageCache.delete(oldest);
				}
				return entry;
			})();
			inflightPages.set(key, p);
			p.catch(() => {}).then(() => {
				if (inflightPages.get(key) === p) inflightPages.delete(key);
			});
			return p;
		}

		function prefetchHref(href) {
			if (!prefetch || !href || href[0] !== "/" || href.startsWith("//")) return;
			try {
				const url = new URL(href, pageBase());
				const key = url.pathname + url.search;
				const cached = pageCache.get(key);
				if (cached && Date.now() - cached.ts < PAGE_CACHE_TTL) return;
				fetchPage(key, true).catch(() => {});
			} catch (err) {}
		}

		function prefetchFromEvent(ev) {
			if (!ev) return;
			let el = ev.target;
			while (el && !(el.tagName && String(el.tagName).toLowerCase() === "a")) el = el.parentNode;
			if (!el) return;
			const href = typeof el.getAttribute === "function" ? el.getAttribute("href") : null;
			if (!href || href[0] !== "/" || href.startsWith("//")) return;
			if (el.target && el.target !== "_self") return;
			rememberInteraction(describeInteraction(el, "prefetch"));
			prefetchHref(href);
		}

		function clearManagedHead() {
			if (!documentRef || !documentRef.head || typeof documentRef.head.querySelectorAll !== "function") return;
			const oldTags = documentRef.head.querySelectorAll("[data-huginn-head]");
			for (const el of Array.from(oldTags)) {
				if (el && typeof el.remove === "function") el.remove();
				else if (el && el.parentNode) el.parentNode.removeChild(el);
			}
		}

		function appendManagedHeadTags(tags) {
			if (!documentRef || !documentRef.head || !tags) return;
			for (const el of Array.from(tags)) {
				const node = typeof documentRef.importNode === "function" ? documentRef.importNode(el, true) : el;
				documentRef.head.appendChild(node);
			}
		}

		function syncHeadStyles(newDoc) {
			if (!documentRef || !documentRef.head || typeof documentRef.head.querySelectorAll !== "function") return;
			if (!newDoc || !newDoc.head || typeof newDoc.head.querySelectorAll !== "function") return;
			const oldStyle = documentRef.head.querySelector("style[data-huginn-styles]");
			const newStyle = newDoc.head.querySelector("style[data-huginn-styles]");
			if (newStyle) {
				if (oldStyle) {
					if (oldStyle.textContent !== newStyle.textContent) oldStyle.textContent = newStyle.textContent;
				} else {
					const node = typeof documentRef.importNode === "function" ? documentRef.importNode(newStyle, true) : newStyle.cloneNode(true);
					documentRef.head.appendChild(node);
				}
			} else if (oldStyle && oldStyle.parentNode) {
				oldStyle.parentNode.removeChild(oldStyle);
			}
			const collectLinks = (root) => Array.from(root.querySelectorAll("link[rel=stylesheet]"))
				.filter((l) => !l.hasAttribute("data-huginn-head"));
			const oldLinks = collectLinks(documentRef.head);
			const newLinks = collectLinks(newDoc.head);
			const nextHrefs = new Set(newLinks.map((l) => l.getAttribute("href") || ""));
			for (const l of oldLinks) {
				if (!nextHrefs.has(l.getAttribute("href") || "")) {
					if (l.parentNode) l.parentNode.removeChild(l);
				}
			}
			for (const nl of newLinks) {
				const href = nl.getAttribute("href") || "";
				const exists = Array.from(documentRef.head.querySelectorAll("link[rel=stylesheet]"))
					.some((l) => (l.getAttribute("href") || "") === href);
				if (!exists) {
					const node = typeof documentRef.importNode === "function" ? documentRef.importNode(nl, true) : nl.cloneNode(true);
					documentRef.head.appendChild(node);
				}
			}
		}

		function syncManagedHead(newDoc) {
			if (!documentRef || !documentRef.head || typeof documentRef.head.querySelectorAll !== "function") return;
			clearManagedHead();
			if (!newDoc || !newDoc.head || typeof documentRef.head.querySelectorAll !== "function") return;
			const nextTags = newDoc.head.querySelectorAll("[data-huginn-head]");
			appendManagedHeadTags(nextTags);
			syncHeadStyles(newDoc);
		}

		function fragmentHeadInfo(newDoc) {
			if (!newDoc) return null;
			const tpl = newDoc.querySelector ? newDoc.querySelector("template[data-huginn-head]") : null;
			if (!tpl) return newDoc.title ? { title: newDoc.title, tags: newDoc.head && newDoc.head.querySelectorAll ? newDoc.head.querySelectorAll("[data-huginn-head]") : [], fragments: null } : null;
			const holder = tpl.content || tpl, tags = [];
			let title = "";
			let fragments = null;
			let style = null;
			for (const n of Array.from(holder.children || [])) {
				const tag = String(n.tagName || "").toLowerCase();
				if (tag === "title") title = n.textContent || "";
				else if (tag === "meta" && n.getAttribute("name") === "huginn-theme-fragments") fragments = n.getAttribute("content") || "";
				else if (tag === "style" && n.hasAttribute && n.hasAttribute("data-huginn-styles")) style = n.textContent || "";
				else if (n.hasAttribute && n.hasAttribute("data-huginn-head")) tags.push(n);
			}
			return { title, tags, fragments, style };
		}
		function applyFragmentHead(newDoc) {
			const info = fragmentHeadInfo(newDoc);
			if (!info) return;
			if (info.title && documentRef) documentRef.title = info.title;
			clearManagedHead();
			appendManagedHeadTags(info.tags);
			if (info.fragments === null && info.style !== null && documentRef && documentRef.head) {
				const oldStyle = documentRef.head.querySelector("style[data-huginn-styles]");
				if (info.style && oldStyle) oldStyle.textContent = info.style;
				else if (info.style) {
					const st = documentRef.createElement("style");
					st.setAttribute("data-huginn-styles", "");
					st.textContent = info.style;
					documentRef.head.appendChild(st);
				} else if (oldStyle && oldStyle.parentNode) oldStyle.parentNode.removeChild(oldStyle);
			}
			if (info.fragments !== null) {
				if (documentRef && documentRef.body) documentRef.body.setAttribute("data-theme-fragments", info.fragments);
				// Theme fragments bring their own stylesheet; drop the SFC component
				// style tag so theme pages are not affected by workspace/component CSS.
				if (documentRef && documentRef.head) {
					const oldStyle = documentRef.head.querySelector("style[data-huginn-styles]");
					if (oldStyle && oldStyle.parentNode) oldStyle.parentNode.removeChild(oldStyle);
				}
			}
		}

		function scrollToSaved(key) {
			if (!windowRef || typeof windowRef.scrollTo !== "function") return;
			const pos = scrollPositions.get(key);
			if (pos) {
				windowRef.scrollTo(pos.x || 0, pos.y || 0);
			} else {
				windowRef.scrollTo(0, 0);
			}
		}

		function findRouteIsland(root) {
			if (!root || typeof root.querySelector !== "function") return null;
			return root.querySelector("huginn-island[data-huginn-route]");
		}

		function collectLayoutIslands(root) {
			if (!root || typeof root.querySelectorAll !== "function") return [];
			return Array.from(root.querySelectorAll("huginn-island[data-huginn-layout]"));
		}

		function tryPreserveLayouts(newDoc) {
			if (!documentRef || !documentRef.body) return null;
			const oldRoute = findRouteIsland(documentRef.body);
			const newRoute = findRouteIsland(newDoc.body);
			if (!oldRoute || !newRoute) return null;
			const oldLayouts = collectLayoutIslands(documentRef.body);
			const newLayouts = collectLayoutIslands(newDoc.body);
			if (oldLayouts.length !== newLayouts.length) return null;
			for (let i = 0; i < oldLayouts.length; i++) {
				const a = oldLayouts[i];
				const b = newLayouts[i];
				if ((a.getAttribute("name") || "") !== (b.getAttribute("name") || "")) return null;
				if ((a.getAttribute("data-props") || "") !== (b.getAttribute("data-props") || "")) return null;
			}
			return { oldRoute, newRoute };
		}

		function stripScripts(root) {
			if (!root || typeof root.querySelectorAll !== "function") return;
			const scripts = root.querySelectorAll("script");
			for (const s of Array.from(scripts)) {
				if (typeof s.remove === "function") s.remove();
				else if (s.parentNode) s.parentNode.removeChild(s);
			}
		}

		function clearEventListeners(root) {
			if (!eventListeners || !root) return;
			const clearNode = (el) => {
				if (!el || el.nodeType !== 1) return;
				const map = eventListeners.get(el);
				if (!map) return;
				for (const [name, list] of map) {
					for (const item of list) {
						if (typeof el.removeEventListener === "function") {
							el.removeEventListener(name, item.fn);
						}
					}
				}
				map.clear();
			};
			clearNode(root);
			if (typeof root.querySelectorAll === "function") {
				for (const el of root.querySelectorAll("*")) clearNode(el);
			}
		}

		function patchIsland(name, html, index = 0) {
			if (!documentRef || !documentRef.body) return false;
			const matches = islandsNamed(name);
			let target = matches[index || 0] || matches[0] || null;
			if (!target) target = documentRef.querySelector("huginn-island[data-huginn-route]");
			if (!target) return false;
			const doc = typeof html === "string" ? parseHTMLDoc(html) : html;
			if (!doc || !doc.body) return false;
			const src = doc.body.firstElementChild || doc.body.firstChild;
			if (!src || src.nodeType !== 1) return false;
			const next = typeof documentRef.importNode === "function" ? documentRef.importNode(src, true) : src.cloneNode(true);
			stripScripts(next);
			registryRemove(target);
			notifyDestroy(target);
			clearEventListeners(target);
			releaseNode(target);
			if (target.parentNode) target.parentNode.replaceChild(next, target);
			registryAdd(next.getAttribute("name") || name, next);
			hydrateSubtree(next);
			if (typeof next.dispatchEvent === "function" && typeof CustomEvent === "function") {
				try { next.dispatchEvent(new CustomEvent("huginn:patched", { bubbles: true, detail: { name: next.getAttribute("name") || name } })); } catch (err) {}
			}
			return true;
		}

		const patchBuffers = new Map();

		function patchKey(name, index) {
			return String(name) + "\u0000" + String(index || 0);
		}

		function beginIslandPatch(name, index = 0) {
			patchBuffers.set(patchKey(name, index), []);
			return true;
		}

		function islandPatchChunk(name, chunk, index = 0) {
			const key = patchKey(name, index);
			let list = patchBuffers.get(key);
			if (!list) {
				list = [];
				patchBuffers.set(key, list);
			}
			list.push(String(chunk == null ? "" : chunk));
			return true;
		}

		function finishIslandPatch(name, index = 0) {
			const key = patchKey(name, index);
			const list = patchBuffers.get(key) || [];
			patchBuffers.delete(key);
			return patchIsland(name, list.join(""), index);
		}

		function abortIslandPatch(name, index = 0) {
			return patchBuffers.delete(patchKey(name, index));
		}

		function patchIslandError(name, message, index = 0) {
			if (!documentRef || !documentRef.body) return false;
			const matches = islandsNamed(name);
			let target = matches[index || 0] || matches[0] || null;
			if (!target) target = documentRef.querySelector("huginn-island[data-huginn-route]");
			if (!target) return false;
			const doc = documentRef;
			let next;
			if (typeof doc.createElement === "function") {
				next = doc.createElement("huginn-island");
			} else {
				next = { nodeType: 1, tagName: "HUGINN-ISLAND", attrs: {}, childNodes: [], setAttribute(k, v) { this.attrs[k] = String(v); }, getAttribute(k) { return this.attrs[k] || null; }, appendChild(c) { this.childNodes.push(c); } };
			}
			next.setAttribute("name", name);
			if (target.getAttribute && target.getAttribute("data-huginn-route")) next.setAttribute("data-huginn-route", "1");
			next.setAttribute("data-huginn-error", "1");
			let box = null;
			if (typeof doc.createElement === "function") {
				box = doc.createElement("div");
				box.setAttribute("class", "huginn-error-boundary");
				box.setAttribute("role", "alert");
				box.setAttribute("style", "padding:16px;border:1px solid #f0b4ae;background:#fff1ef;color:#b91c1c;border-radius:10px;font:14px/1.5 var(--font-sans, sans-serif);");
				box.textContent = String(message || "Something went wrong.");
				if (typeof next.appendChild === "function") next.appendChild(box);
			}
			registryRemove(target);
			notifyDestroy(target);
			clearEventListeners(target);
			releaseNode(target);
			if (target.parentNode) target.parentNode.replaceChild(next, target);
			registryAdd(next.getAttribute("name") || name, next);
			if (typeof next.dispatchEvent === "function" && typeof CustomEvent === "function") {
				try { next.dispatchEvent(new CustomEvent("huginn:patch-error", { bubbles: true, detail: { name, message: String(message || "") } })); } catch (err) {}
				try { next.dispatchEvent(new CustomEvent("huginn:patched", { bubbles: true, detail: { name } })); } catch (err) {}
			}
			return true;
		}

		function destroyIsland(el) {
			if (!el || el.nodeType !== 1) return;
			registryRemove(el);
			notifyDestroy(el);
			clearEventListeners(el);
			releaseNode(el);
			if (typeof el.removeAttribute === "function") el.removeAttribute("data-huginn-hydrated");
			el.__huginnObserved = false;
			el.__huginnPending = false;
		}

		function elementTag(node) {
			return node && node.nodeType === 1 ? String(node.tagName || "").toLowerCase() : "";
		}

		function compatibleMorphNode(a, b) {
			if (!a || !b) return false;
			if (a.nodeType !== b.nodeType) return false;
			if (a.nodeType === 1) return elementTag(a) === elementTag(b);
			return true;
		}

		function importMorphNode(node) {
			if (typeof documentRef.importNode === "function") return documentRef.importNode(node, true);
			return node.cloneNode(true);
		}

		function samePreservedIsland(a, b) {
			if (elementTag(a) !== "huginn-island" || elementTag(b) !== "huginn-island") return false;
			if ((a.getAttribute("name") || "") !== (b.getAttribute("name") || "")) return false;
			if ((a.getAttribute("data-props") || "") !== (b.getAttribute("data-props") || "")) return false;
			return true;
		}

		function attributeNames(el) {
			if (typeof el.getAttributeNames === "function") return Array.from(el.getAttributeNames());
			return Array.from(el.attributes || []).map((a) => a.name);
		}

		function syncMorphAttrs(oldEl, newEl) {
			const oldNames = attributeNames(oldEl);
			const newNames = attributeNames(newEl);
			const wanted = new Set(newNames);
			for (const name of newNames) {
				const value = newEl.getAttribute(name);
				if (oldEl.getAttribute(name) !== value && typeof oldEl.setAttribute === "function") {
					oldEl.setAttribute(name, value);
				}
			}
			for (const name of oldNames) {
				if (!wanted.has(name) && typeof oldEl.removeAttribute === "function") {
					oldEl.removeAttribute(name);
				}
			}
		}

		function syncMorphProperties(oldEl, newEl, oldValueAttr, newValueAttr, oldChecked, newChecked) {
			const tag = elementTag(oldEl);
			if (tag === "input" || tag === "textarea") {
				if (newValueAttr !== oldValueAttr && newValueAttr !== null) {
					const v = newValueAttr;
					if (oldEl.value !== v) oldEl.value = v;
				}
			}
			if (tag === "input") {
				const type = String(oldEl.getAttribute("type") || "text").toLowerCase();
				if ((type === "checkbox" || type === "radio") && oldChecked !== newChecked) {
					oldEl.checked = newChecked;
				}
			}
		}

		function morphChildren(oldParent, newParent, preserveIslands) {
			const oldChildren = Array.from(oldParent.childNodes);
			const keyed = new Map();
			const unkeyed = [];
			for (const c of oldChildren) {
				let key = null;
				if (c.nodeType === 1 && typeof c.getAttribute === "function") {
					key = c.getAttribute("data-key") || c.getAttribute("id") || null;
				}
				if (key && !keyed.has(key)) keyed.set(key, c);
				else unkeyed.push(c);
			}
			let ui = 0;
			let index = 0;
			const newChildren = Array.from(newParent.childNodes);
			for (const nc of newChildren) {
				let key = null;
				if (nc.nodeType === 1 && typeof nc.getAttribute === "function") {
					key = nc.getAttribute("data-key") || nc.getAttribute("id") || null;
				}
				let match = null;
				if (key && keyed.has(key)) {
					match = keyed.get(key);
					keyed.delete(key);
				} else {
					while (ui < unkeyed.length) {
						const cand = unkeyed[ui++];
						if (compatibleMorphNode(cand, nc)) {
							match = cand;
							break;
						}
					}
				}
				let node;
				if (match && compatibleMorphNode(match, nc)) {
					node = morphNode(match, nc, preserveIslands);
				} else {
					node = importMorphNode(nc);
				}
				const current = oldParent.childNodes[index] || null;
				if (current !== node) oldParent.insertBefore(node, current);
				index++;
			}
			while (oldParent.childNodes.length > index) {
				oldParent.removeChild(oldParent.lastChild);
			}
		}

		function morphNode(oldNode, newNode, preserveIslands = true) {
			if (!oldNode) return importMorphNode(newNode);
			if (!newNode) return oldNode;
			if (!compatibleMorphNode(oldNode, newNode)) return importMorphNode(newNode);
			if (oldNode.nodeType === 3 || oldNode.nodeType === 8) {
				if (oldNode.nodeValue !== newNode.nodeValue) oldNode.nodeValue = newNode.nodeValue;
				return oldNode;
			}
			if (oldNode.nodeType !== 1) return oldNode;
			if (preserveIslands && samePreservedIsland(oldNode, newNode)) return oldNode;
			const oldValueAttr = oldNode.getAttribute("value");
			const newValueAttr = newNode.getAttribute("value");
			const oldChecked = oldNode.getAttribute("checked") !== null;
			const newChecked = newNode.getAttribute("checked") !== null;
			syncMorphAttrs(oldNode, newNode);
			syncMorphProperties(oldNode, newNode, oldValueAttr, newValueAttr, oldChecked, newChecked);
			morphChildren(oldNode, newNode, preserveIslands);
			return oldNode;
		}

		function fragmentLayoutNames(newDoc) {
			const tpl = newDoc && newDoc.querySelector ? newDoc.querySelector("template[data-huginn-head]") : null;
			const content = tpl && tpl.content ? tpl.content : tpl;
			const meta = content && content.querySelector ? content.querySelector('meta[name="huginn-fragment-layouts"]') : null;
			if (!meta) return null;
			const raw = (meta.getAttribute("content") || "").trim();
			if (!raw) return [];
			return raw.split(",").map((s) => s.trim()).filter((s) => s.length > 0);
		}

		function applyRouteFragment(newDoc, opts) {
			if (!documentRef || !documentRef.body || !newDoc || !newDoc.body) return false;
			const oldRoute = findRouteIsland(documentRef.body);
			const newRoute = findRouteIsland(newDoc.body);
			if (!oldRoute || !newRoute) return false;
			if (!(opts && opts.preserveLayout)) {
				const head = documentRef.head;
				const hasSfcStyle = !!(head && typeof head.querySelector === "function" && head.querySelector("style[data-huginn-styles]"));
				if (!hasSfcStyle) {
					// A theme-rendered document has no SFC style tag (and fragment
					// responses do not carry one). Only theme fragments can apply in
					// place; SFC fragments need a full navigation so syncHeadStyles
					// restores the component stylesheet.
					const info = fragmentHeadInfo(newDoc);
					if (!info || info.fragments === null) return false;
				}
			}
			const oldLayouts = collectLayoutIslands(documentRef.body);
			const newLayouts = collectLayoutIslands(newDoc.body);
			if (newLayouts.length === 0) {
				if (!(opts && opts.preserveLayout)) {
					const expected = fragmentLayoutNames(newDoc);
					if (expected !== null) {
						const oldNames = oldLayouts.map((el) => el.getAttribute("name") || "");
						if (expected.length !== oldNames.length) return false;
						for (let i = 0; i < expected.length; i++) {
							if (expected[i] !== oldNames[i]) return false;
						}
					}
				}
			} else {
				if (oldLayouts.length === 0) return false;
				let diff = 0;
				while (diff < oldLayouts.length && diff < newLayouts.length
					&& (oldLayouts[diff].getAttribute("name") || "") === (newLayouts[diff].getAttribute("name") || "")
					&& (oldLayouts[diff].getAttribute("data-props") || "") === (newLayouts[diff].getAttribute("data-props") || "")) {
					diff++;
				}
				if (diff < oldLayouts.length || diff < newLayouts.length) {
					if (diff >= oldLayouts.length || diff >= newLayouts.length) return false;
					const oldTarget = oldLayouts[diff];
					const newTarget = newLayouts[diff];
					if (!oldTarget.parentNode) return false;
					const imported = typeof documentRef.importNode === "function" ? documentRef.importNode(newTarget, true) : newTarget.cloneNode(true);
					stripScripts(imported);
					notifyDestroy(oldTarget);
					clearEventListeners(oldTarget);
					if (exports && typeof exports.huginn_reset_route === "function") {
						exports.huginn_reset_route();
					}
					releaseNode(oldTarget);
					oldTarget.parentNode.replaceChild(imported, oldTarget);
					applyFragmentHead(newDoc);
					hydrateSubtree(imported);
					return true;
				}
			}
			notifyDestroy(oldRoute);
			clearEventListeners(oldRoute);
			if (exports && typeof exports.huginn_reset_route === "function") {
				exports.huginn_reset_route();
			}
			releaseNode(oldRoute);
			morphNode(oldRoute, newRoute, false);
			hydrateSubtree(oldRoute);
			applyFragmentHead(newDoc);
			return true;
		}

		function parseHTMLDoc(text) {
			if (opts.parseHTML) return opts.parseHTML(text);
			if (typeof DOMParser !== "undefined") return new DOMParser().parseFromString(text, "text/html");
			return null;
		}

		function applyDocument(newDoc) {
			if (!newDoc || !newDoc.body) throw new Error("no HTML parser for navigation");
			const preserved = tryPreserveLayouts(newDoc);
			if (preserved) {
				if (exports && typeof exports.huginn_reset_route === "function") {
					exports.huginn_reset_route();
				}
				let imported = null;
				if (typeof documentRef.importNode === "function") {
					imported = documentRef.importNode(preserved.newRoute, true);
				} else if (typeof preserved.newRoute.cloneNode === "function") {
					imported = preserved.newRoute.cloneNode(true);
				}
				if (!imported) throw new Error("cannot import route island");
				stripScripts(imported);
				const oldParent = preserved.oldRoute.parentNode;
				if (!oldParent) throw new Error("old route island has no parent");
				notifyDestroy(preserved.oldRoute);
				releaseNode(preserved.oldRoute);
				oldParent.replaceChild(imported, preserved.oldRoute);
				if (newDoc.title && documentRef) documentRef.title = newDoc.title;
				syncManagedHead(newDoc);
				hydrateSubtree(imported);
			} else {
				if (exports && typeof exports.huginn_reset_page === "function") {
					exports.huginn_reset_page();
				}
				if (documentRef.body) notifyDestroy(documentRef.body);
				if (documentRef.body) releaseNode(documentRef.body);
				stripScripts(newDoc.body);
				if (documentRef.body) documentRef.body.innerHTML = newDoc.body.innerHTML || "";
				if (newDoc.title && documentRef) documentRef.title = newDoc.title;
				syncManagedHead(newDoc);
				hydrateAll();
			}
		}

		function showFormError(form, message) {
			if (!form || !documentRef || typeof documentRef.createElement !== "function") return;
			let box = typeof form.querySelector === "function" ? form.querySelector(".huginn-form-error") : null;
			if (!box) {
				box = documentRef.createElement("div");
				box.className = "huginn-form-error";
				if (typeof box.setAttribute === "function") box.setAttribute("role", "alert");
				if (form.parentNode) form.parentNode.insertBefore(box, form);
			}
			box.textContent = message || "form submission failed";
		}

		function clearFormError(form) {
			if (!form || typeof form.querySelector !== "function") return;
			const box = form.querySelector(".huginn-form-error");
			if (box && box.parentNode) box.parentNode.removeChild(box);
		}

		function installFormEnhancement() {
			if (opts.forms === false || !documentRef || typeof documentRef.addEventListener !== "function") return;
			documentRef.addEventListener("submit", (ev) => {
				if (!ev || ev.defaultPrevented) return;
				const form = ev.target;
				if (!form || !form.tagName || String(form.tagName).toLowerCase() !== "form") return;
				if (typeof form.getAttribute !== "function") return;
				if (form.hasAttribute && (form.hasAttribute("data-huginn-no-enhance") || form.hasAttribute("data-huginn-native"))) return;
				const method = String(form.getAttribute("method") || "GET").toUpperCase();
				if (method !== "POST") return;
				if (form.target && form.target !== "_self") return;
				const action = form.getAttribute("action") || ((windowRef && windowRef.location) ? (windowRef.location.pathname + windowRef.location.search) : "/");
				let url;
				try { url = new URL(action, pageBase()); } catch (err) { return; }
				const origin = new URL(pageBase()).origin;
				if (url.origin !== origin) return;
				if (typeof FormData === "undefined") return;
				if (typeof form.querySelector === "function" && form.querySelector('input[type="file"]')) return;
				let formData;
				try {
					formData = ev.submitter ? new FormData(form, ev.submitter) : new FormData(form);
				} catch (err) {
					try { formData = new FormData(form); } catch (err2) { return; }
				}
				if (typeof ev.preventDefault === "function") ev.preventDefault();
				const seq = ++navSeq;
				const fromKey = currentKey;
				if (fromKey && windowRef && typeof windowRef.pageYOffset === "number") {
					scrollPositions.set(fromKey, { x: windowRef.pageXOffset || 0, y: windowRef.pageYOffset || 0 });
				}
				setNavigating(true);
				(async () => {
					try {
						const fetchImpl = opts.fetchImpl || (typeof fetch !== "undefined" ? fetch : null);
						if (!fetchImpl) throw new Error("no fetch for form submission");
						const body = new URLSearchParams();
						for (const [k, v] of formData.entries()) {
							if (typeof v === "string") body.append(k, v);
						}
						const fragmentRequested = opts.fragments !== false;
						const postHeaders = { "X-Huginn-Form": "1" };
						if (fragmentRequested) postHeaders["X-Huginn-Fragment"] = "1";
						const resp = await fetchImpl(url.pathname + url.search, {
							method: "POST",
							body,
							headers: withInteractionHeaders(postHeaders),
						});
						if (seq !== navSeq) return;
						const ctype = resp.headers && typeof resp.headers.get === "function"
							? (resp.headers.get("content-type") || "").toLowerCase()
							: "";
						let finalUrl = url;
						if (resp.url) {
							try { finalUrl = new URL(resp.url, pageBase()); } catch (err) {}
						}
						if (ctype.includes("text/html")) {
							const html = await resp.text();
							if (seq !== navSeq) return;
							let newDoc = parseHTMLDoc(html);
							if (!newDoc || !newDoc.body) throw new Error("no HTML parser for form response");
							const finalKey = finalUrl.pathname + finalUrl.search;
							if (fragmentRequested && finalKey === currentKey && applyRouteFragment(newDoc, { preserveLayout: true })) {
								clearFormError(form);
								pageCache.clear();
								return;
							}
							if (fragmentRequested) {
								// Redirected (or the fragment could not be applied in place): fetch the
								// destination as a full document without the fragment header.
								const fullResp = await fetchImpl(finalKey, {
									headers: withInteractionHeaders({ "X-Huginn-Navigation": "1" }),
								});
								if (seq !== navSeq) return;
								const fullType = fullResp.headers && typeof fullResp.headers.get === "function"
									? (fullResp.headers.get("content-type") || "").toLowerCase()
									: "";
								const fullHtml = await fullResp.text();
								if (seq !== navSeq) return;
								if (fullType.includes("text/html")) {
									newDoc = parseHTMLDoc(fullHtml);
									if (!newDoc || !newDoc.body) throw new Error("no HTML parser for form destination");
									if (fullResp.url) {
										try { finalUrl = new URL(fullResp.url, pageBase()); } catch (err) {}
									}
								} else {
									throw new Error((fullHtml || ("HTTP " + (fullResp.status || "error"))).trim());
								}
							}
							const appliedKey = finalUrl.pathname + finalUrl.search;
							clearFormError(form);
							pageCache.clear();
							applyDocument(newDoc);
							if (windowRef && windowRef.history) {
								if (appliedKey === currentKey && typeof windowRef.history.replaceState === "function") {
									windowRef.history.replaceState({}, "", appliedKey + finalUrl.hash);
								} else if (typeof windowRef.history.pushState === "function") {
									windowRef.history.pushState({}, "", appliedKey + finalUrl.hash);
								}
							}
							currentKey = appliedKey;
							if (windowRef && typeof windowRef.scrollTo === "function") windowRef.scrollTo(0, 0);
						} else {
							const text = await resp.text();
							if (seq !== navSeq) return;
							showFormError(form, text || ("HTTP " + (resp.status || "error")));
						}
					} catch (err) {
						if (seq === navSeq) showFormError(form, (err && err.message) || "form submission failed");
					} finally {
						if (seq === navSeq) setNavigating(false);
					}
				})();
			});
		}

		async function navigate(href, push = true) {
			if (!documentRef) return false;
			const seq = ++navSeq;
			const fromKey = currentKey;
			const fromScroll = windowRef && typeof windowRef.pageYOffset === "number"
				? { x: windowRef.pageXOffset || 0, y: windowRef.pageYOffset || 0 }
				: null;
			try {
				const url = new URL(href, pageBase());
				const targetKey = url.pathname + url.search;
				const samePath = !!(windowRef && windowRef.location && url.pathname === windowRef.location.pathname);
				const preserveScroll = !!(push && samePath && !url.hash && fromScroll);
				if (fromKey && fromScroll) scrollPositions.set(fromKey, fromScroll);
				setNavigating(true);
				const fetchImpl = opts.fetchImpl || (typeof fetch !== "undefined" ? fetch : null);
				const page = await fetchPage(targetKey);
				if (seq !== navSeq) return false;
				let text = page && typeof page === "object" ? page.html : page;
				let finalKey = page && typeof page === "object" && page.url ? page.url : targetKey;
				let isFragment = !!(page && typeof page === "object" && page.fragment);
				let newDoc = parseHTMLDoc(text);
				if (!newDoc || !newDoc.body) throw new Error("no HTML parser for navigation");
				let appliedFragment = false;
				if (isFragment && finalKey === targetKey) {
					appliedFragment = applyRouteFragment(newDoc);
				}
				if (!appliedFragment) {
					if (isFragment) {
						if (!fetchImpl) throw new Error("no fetch for full navigation");
						const fullResp = await fetchImpl(finalKey, {
							headers: withInteractionHeaders({ "X-Huginn-Navigation": "1" }),
						});
						if (seq !== navSeq) return false;
						if (!fullResp || fullResp.ok === false) throw new Error("full navigation fetch failed");
						if (fullResp.url) {
							try {
								const fullUrl = new URL(fullResp.url, pageBase());
								finalKey = fullUrl.pathname + fullUrl.search;
							} catch (err) {}
						}
						text = await fullResp.text();
						if (seq !== navSeq) return false;
						newDoc = parseHTMLDoc(text);
						if (!newDoc || !newDoc.body) throw new Error("no HTML parser for navigation");
						pageCache.set(finalKey, { html: text, ts: Date.now(), url: finalKey, fragment: false });
					}
					applyDocument(newDoc);
				}
				if (push && windowRef && windowRef.history && typeof windowRef.history.pushState === "function") {
					windowRef.history.pushState({}, "", finalKey + url.hash);
				}
				currentKey = finalKey;
				if (documentRef && typeof documentRef.dispatchEvent === "function") {
					try {
						const CustomEventCtor = (typeof CustomEvent !== "undefined" && CustomEvent) || (windowRef && windowRef.CustomEvent);
						if (CustomEventCtor) {
							documentRef.dispatchEvent(new CustomEventCtor("huginn:navigate", { detail: { url: finalKey + url.hash, path: finalKey.split("?")[0], push } }));
						}
					} catch (err) {}
				}
				if (url.hash && typeof documentRef.getElementById === "function") {
					const id = decodeURIComponent(url.hash.slice(1));
					const target = documentRef.getElementById(id);
					if (target && typeof target.scrollIntoView === "function") {
						target.scrollIntoView();
						return true;
					}
				}
				if (!push) {
					scrollToSaved(finalKey);
				} else if (preserveScroll && windowRef && typeof windowRef.scrollTo === "function") {
					windowRef.scrollTo(fromScroll.x || 0, fromScroll.y || 0);
				} else if (!samePath && windowRef && typeof windowRef.scrollTo === "function") {
					windowRef.scrollTo(0, 0);
				}
				return true;
			} catch (err) {
				if (seq === navSeq && windowRef && windowRef.location) {
					windowRef.location.href = href;
				}
				return false;
			} finally {
				if (seq === navSeq) setNavigating(false);
			}
		}

		function installRouter() {
			if (opts.router === false || !documentRef || typeof documentRef.addEventListener !== "function") return;
			if (windowRef && windowRef.history && "scrollRestoration" in windowRef.history) {
				try { windowRef.history.scrollRestoration = "manual"; } catch (err) {}
			}
			documentRef.addEventListener("click", (ev) => {
				if (!ev || ev.defaultPrevented) return;
				if (ev.button !== undefined && ev.button !== 0) return;
				if (ev.metaKey || ev.ctrlKey || ev.shiftKey || ev.altKey) return;
				let el = ev.target;
				while (el && !(el.tagName && String(el.tagName).toLowerCase() === "a")) el = el.parentNode;
				if (!el) return;
				const href = typeof el.getAttribute === "function" ? el.getAttribute("href") : null;
				if (!href || href[0] !== "/" || href.startsWith("//")) return;
				if (el.target && el.target !== "_self") return;
				if (typeof ev.preventDefault === "function") ev.preventDefault();
				navigate(href);
			});
			if (prefetch) {
				documentRef.addEventListener("mouseover", prefetchFromEvent);
				documentRef.addEventListener("focusin", prefetchFromEvent);
			}
			if (windowRef && typeof windowRef.addEventListener === "function") {
				windowRef.addEventListener("popstate", () => {
					if (windowRef.location) {
						navigate(windowRef.location.pathname + windowRef.location.search, false);
					}
				});
			}
		}
		function autoHydrate() {
			if (needsWasmNow()) {
				ensureWasm().then(() => hydrateAll()).catch((err) => {
					if (typeof console !== "undefined" && console.warn) console.warn("Huginn: wasm load failed:", err);
					dispatchIslandEvent(documentRef && documentRef.body, "huginn:hydration-error", { error: String((err && err.message) || err) });
				});
			} else {
				hydrateAll();
			}
		}
		if (opts.auto !== false && documentRef) {
			if (documentRef.readyState === "loading") {
				documentRef.addEventListener("DOMContentLoaded", autoHydrate);
			} else {
				autoHydrate();
			}
		}
		installInteractionCapture();
		installFetchAttribution();
		installRouter();
		function applyFragment(input) {
			const doc = typeof input === "string" ? parseHTMLDoc(input) : input;
			return applyRouteFragment(doc);
		}

		function parseFragmentRoot(input) {
			const doc = typeof input === "string" ? parseHTMLDoc(input) : input;
			if (!doc || !doc.body) return null;
			let root = doc.body.firstElementChild || doc.body.firstChild;
			while (root && root.nodeType === 1 && String(root.tagName || "").toLowerCase() === ISLAND_TAG) {
				root = root.firstElementChild || root.firstChild;
			}
			return root;
		}

		function morphFragment(target, input, morphOpts = {}) {
			const el = typeof target === "string"
				? (documentRef && typeof documentRef.querySelector === "function" ? documentRef.querySelector(target) : null)
				: target;
			if (!el) return false;
			const newRoot = parseFragmentRoot(input);
			if (!newRoot) return false;
			const preserveIslands = morphOpts.preserveIslands !== false;
			const result = morphNode(el, newRoot, preserveIslands);
			if (result !== el && el.parentNode) el.parentNode.replaceChild(result, el);
			if (morphOpts.hydrate !== false) hydrateSubtree(result || el);
			return true;
		}

		function morph(target, input, morphOpts = {}) {
			const el = typeof target === "string"
				? (documentRef && typeof documentRef.querySelector === "function" ? documentRef.querySelector(target) : null)
				: target;
			if (!el) return false;
			const doc = typeof input === "string" ? parseHTMLDoc(input) : input;
			if (!doc || !doc.body) return false;
			const newRoot = doc.body.firstElementChild || doc.body.firstChild;
			if (!newRoot) return false;
			const preserveIslands = morphOpts.preserveIslands !== false;
			const result = morphNode(el, newRoot, preserveIslands);
			if (result !== el && el.parentNode) el.parentNode.replaceChild(result, el);
			return true;
		}

		installFormEnhancement();

		global.Huginn.hydrateIsland = hydrateElement;
		global.Huginn.destroyIsland = destroyIsland;
		global.Huginn.patchIsland = patchIsland;
		global.Huginn.patchIslandError = patchIslandError;
		global.Huginn.beginIslandPatch = beginIslandPatch;
		global.Huginn.islandPatchChunk = islandPatchChunk;
		global.Huginn.finishIslandPatch = finishIslandPatch;
		global.Huginn.abortIslandPatch = abortIslandPatch;
		global.Huginn.islands = islandsNamed;
		global.Huginn.parseFragment = parseFragmentRoot;
		global.Huginn.morphFragment = morphFragment;
		return {
			exports,
			ensureWasm,
			handles,
			hydrateElement,
			destroyIsland,
			patchIsland,
			patchIslandError,
			beginIslandPatch,
			islandPatchChunk,
			finishIslandPatch,
			abortIslandPatch,
			islandsNamed,
			hydrateAll,
			register,
			navigate,
			morph,
			morphFragment,
			parseFragment: parseFragmentRoot,
			applyFragment,
		};
	}

	global.Huginn = { load, ISLAND_TAG };
	if (typeof module !== "undefined" && module.exports) {
		module.exports = global.Huginn;
	}
})(typeof globalThis !== "undefined" ? globalThis : window);
