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

