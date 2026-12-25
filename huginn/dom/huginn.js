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

// @include "./js/huginn_core.js"
// @include "./js/huginn_dom.js"
// @include "./js/huginn_hydrate.js"
// @include "./js/huginn_nav.js"
// @include "./js/huginn_morph.js"
// @include "./js/huginn_router.js"
