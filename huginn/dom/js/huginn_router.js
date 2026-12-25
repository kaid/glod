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
