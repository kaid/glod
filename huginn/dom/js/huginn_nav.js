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
			// Plain inline <style> blocks (e.g. extension/plugin full pages) are
			// also part of the document stylesheet and must travel with full
			// soft navigations, not only data-huginn-styles SFC blocks.
			const collectPlainStyles = (root) => Array.from(root.querySelectorAll("style"))
				.filter((el) => !el.hasAttribute("data-huginn-styles") && !el.hasAttribute("data-huginn-head"));
			const oldPlainStyles = collectPlainStyles(documentRef.head);
			const newPlainStyles = collectPlainStyles(newDoc.head);
			for (const st of oldPlainStyles) {
				if (st.parentNode) st.parentNode.removeChild(st);
			}
			for (const st of newPlainStyles) {
				const node = typeof documentRef.importNode === "function" ? documentRef.importNode(st, true) : st.cloneNode(true);
				documentRef.head.appendChild(node);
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

