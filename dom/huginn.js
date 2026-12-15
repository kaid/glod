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
		const handles = [null];
		let exports = null;

		function register(node) {
			if (!node) return 0;
			handles.push(node);
			return handles.length - 1;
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
					if (!documentRef || typeof documentRef.createElement !== "function") return 0;
					const tag = readString(tagPtr, tagLen);
					return register(documentRef.createElement(tag));
				},
				dom_create_text(ptr, len) {
					if (!documentRef || typeof documentRef.createTextNode !== "function") return 0;
					const text = readString(ptr, len);
					return register(documentRef.createTextNode(text));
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
				dom_clear_children(parent) {
					const p = handles[parent];
					if (!p) return;
					if (typeof p.replaceChildren === "function") {
						p.replaceChildren();
					} else if (Array.isArray(p.childNodes)) {
						for (const c of p.childNodes) c.parent = null;
						p.childNodes.length = 0;
					}
				},
				dom_add_event(node, evPtr, evLen, callbackId) {
					const el = handles[node];
					if (!el || typeof el.addEventListener !== "function") return;
					const name = readString(evPtr, evLen);
					el.addEventListener(name, function () {
						invokeEvent(callbackId);
					});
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

		let bytes;
		if (typeof wasm === "string") {
			const response = await fetch(wasm);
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

		function hydrateElement(el) {
			const name = el.getAttribute("name") || el.getAttribute("data-name") || "";
			const props = b64ToBytes(el.getAttribute("data-props") || "");
			const nameBytes = encoder.encode(name);
			const namePtr = alloc(nameBytes);
			const propsPtr = alloc(props);
			const root = register(el);
			let ok = 0;
			if (typeof exports.huginn_hydrate === "function") {
				ok = exports.huginn_hydrate(root, namePtr, nameBytes.length, propsPtr, props.length);
			}
			free(namePtr, nameBytes.length);
			free(propsPtr, props.length);
			return ok;
		}

		function hydrateAll() {
			if (!documentRef) return;
			const islands = documentRef.querySelectorAll(ISLAND_TAG);
			for (let i = 0; i < islands.length; i++) hydrateElement(islands[i]);
		}

		if (exports._start) {
			exports._start();
		}

		if (opts.auto !== false && documentRef) {
			if (documentRef.readyState === "loading") {
				documentRef.addEventListener("DOMContentLoaded", hydrateAll);
			} else {
				hydrateAll();
			}
		}

		return {
			exports,
			handles,
			hydrateElement,
			hydrateAll,
			register,
		};
	}

	global.Huginn = { load, ISLAND_TAG };
	if (typeof module !== "undefined" && module.exports) {
		module.exports = global.Huginn;
	}
})(typeof globalThis !== "undefined" ? globalThis : window);
