// Node smoke test for the SFC-generated counter component.
// Build first:
//   odin run compiler/huginc -file -- examples/sfc_counter/counter.hg \
//       examples/sfc_counter/gen components ../../../core ../../../dom
//   odin build examples/sfc_counter -target:js_wasm32 -out:/tmp/huginn_sfc_counter.wasm
//   node tests/wasm_sfc_test.cjs /tmp/huginn_sfc_counter.wasm
const fs = require("fs");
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
	get firstChild() { return this.childNodes[0] || null; }
	get nextSibling() {
		if (!this.parent) return null;
		const i = this.parent.childNodes.indexOf(this);
		return this.parent.childNodes[i + 1] || null;
	}
	addEventListener(name, fn) { (this.listeners[name] = this.listeners[name] || []).push(fn); }
	getAttribute(name) { return Object.prototype.hasOwnProperty.call(this.attrs, name) ? this.attrs[name] : null; }
	click() { for (const fn of this.listeners["click"] || []) fn({}); }
}

function buildIsland() {
	const island = new FakeNode(1, "huginn-island");
	island.attrs.name = "Counter";
	const div = new FakeNode(1, "div");
	div.attrs.class = "counter";
	const span = new FakeNode(1, "span");
	span.attrs.class = "value";
	const text = new FakeNode(3, "#text", "0");
	const btn = new FakeNode(1, "button");
	btn.attrs.class = "inc";
	btn.append(new FakeNode(3, "#text", "+1"));
	span.append(text);
	div.append(span);
	div.append(btn);
	island.append(div);
	return { island, text, btn };
}

(async () => {
	const wasmPath = process.argv[2] || "/tmp/huginn_sfc_counter.wasm";
	const loader = await Huginn.load(fs.readFileSync(wasmPath), { auto: false });
	const { island, text, btn } = buildIsland();
	assert.strictEqual(loader.hydrateElement(island), 1);
	assert.strictEqual(text.nodeValue, "0");
	btn.click();
	assert.strictEqual(text.nodeValue, "1");
	btn.click();
	assert.strictEqual(text.nodeValue, "2");
	console.log("sfc wasm test: OK");
})().catch((err) => {
	console.error(err);
	process.exit(1);
});
