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

