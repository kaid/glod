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

