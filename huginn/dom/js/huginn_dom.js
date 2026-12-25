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

