// Node smoke test for the js_wasm32 counter island + dom/huginn.js bridge.
// Run after building examples/counter_wasm/counter.odin to /tmp/huginn_counter.wasm:
//   node tests/wasm_counter_test.cjs
const fs = require("fs");
const path = require("path");
const assert = require("assert");
const Huginn = require("../dom/huginn.js");

class FakeNode {
	constructor(nodeType, tag, value) {
		this.nodeType = nodeType;
		this.tagName = tag;
		this.nodeValue = value !== undefined ? value : null;
		this.childNodes = [];
		this.parent = null;
		this.attrs = {};
		this.listeners = {};
	}
	append(child) {
		child.parent = this;
		this.childNodes.push(child);
		return child;
	}
	get firstChild() {
		return this.childNodes[0] || null;
	}
	get nextSibling() {
		if (!this.parent) return null;
		const i = this.parent.childNodes.indexOf(this);
		return this.parent.childNodes[i + 1] || null;
	}
	addEventListener(name, fn) {
		(this.listeners[name] = this.listeners[name] || []).push(fn);
	}
	getAttribute(name) {
		return Object.prototype.hasOwnProperty.call(this.attrs, name) ? this.attrs[name] : null;
	}
	click() {
		for (const fn of this.listeners["click"] || []) fn({});
	}
}

function buildCounterIsland(propsBase64) {
	const island = new FakeNode(1, "huginn-island");
	island.attrs.name = "Counter";
	if (propsBase64 !== undefined) island.attrs["data-props"] = propsBase64;

	const div = new FakeNode(1, "div");
	const span = new FakeNode(1, "span");
	const text = new FakeNode(3, "#text", "0");
	const btn = new FakeNode(1, "button");
	btn.append(new FakeNode(3, "#text", "+1"));

	span.append(text);
	div.append(span);
	div.append(btn);
	island.append(div);

	return { island, text, btn };
}

(async () => {
	const wasmPath = process.argv[2] || "/tmp/huginn_counter.wasm";
	const wasmBytes = fs.readFileSync(wasmPath);
	const loader = await Huginn.load(wasmBytes, { auto: false });

	// data-props = base64(8-byte little-endian i64 10)
	const props10 = Buffer.alloc(8);
	props10.writeBigInt64LE(10n);
	const a = buildCounterIsland(props10.toString("base64"));
	assert.strictEqual(loader.hydrateElement(a.island), 1);
	assert.strictEqual(a.text.nodeValue, "10");
	a.btn.click();
	assert.strictEqual(a.text.nodeValue, "11");
	a.btn.click();
	assert.strictEqual(a.text.nodeValue, "12");

	// default initial 0
	const b = buildCounterIsland();
	assert.strictEqual(loader.hydrateElement(b.island), 1);
	assert.strictEqual(b.text.nodeValue, "0");
	b.btn.click();
	assert.strictEqual(b.text.nodeValue, "1");

	// unknown island name is rejected without touching DOM
	const c = buildCounterIsland();
	c.island.attrs.name = "Unknown";
	assert.strictEqual(loader.hydrateElement(c.island), 0);
	assert.strictEqual(c.text.nodeValue, "0");

	console.log("wasm counter test: OK");
})().catch((err) => {
	console.error(err);
	process.exit(1);
});
