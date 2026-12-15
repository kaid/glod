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
		this.style = {};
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
	setAttribute(name, value) { this.attrs[name] = String(value); }
	click() { for (const fn of this.listeners["click"] || []) fn({}); }
}

function buildIsland(propsBase64) {
	const island = new FakeNode(1, "huginn-island");
	island.attrs.name = "Counter";
	if (propsBase64 !== undefined) island.attrs["data-props"] = propsBase64;

	const div = new FakeNode(1, "div");

	const span = new FakeNode(1, "span");
	span.attrs.class = "value";
	const text = new FakeNode(3, "#text", "0");
	span.append(text);

	const btn = new FakeNode(1, "button");
	btn.attrs.class = "inc";
	btn.append(new FakeNode(3, "#text", "+1"));

	const toggleBtn = new FakeNode(1, "button");
	toggleBtn.attrs.class = "toggle";
	toggleBtn.append(new FakeNode(3, "#text", "toggle"));

	const thenNode = new FakeNode(1, "huginn-if");
	thenNode.append(new FakeNode(1, "span"));
	const elseNode = new FakeNode(1, "huginn-if");
	elseNode.append(new FakeNode(1, "span"));

	div.append(span);
	div.append(btn);
	div.append(toggleBtn);
	div.append(thenNode);
	div.append(elseNode);
	island.append(div);
	return { island, div, text, btn, toggleBtn, thenNode, elseNode };
}

(async () => {
	const wasmPath = process.argv[2] || "/tmp/huginn_sfc_counter.wasm";
	const loader = await Huginn.load(fs.readFileSync(wasmPath), { auto: false });
	const props10 = Buffer.alloc(8);
	props10.writeBigInt64LE(10n);
	const { island, div, text, btn, toggleBtn, thenNode, elseNode } =
		buildIsland(props10.toString("base64"));
	assert.strictEqual(loader.hydrateElement(island), 1);
	assert.strictEqual(text.nodeValue, "10");
	// dynamic attribute binding ran via the effect
	assert.strictEqual(div.attrs.class, "counter");
	// {#if} wrapper visibility
	assert.strictEqual(thenNode.style.display, "contents");
	assert.strictEqual(elseNode.style.display, "none");
	btn.click();
	assert.strictEqual(text.nodeValue, "11");
	btn.click();
	assert.strictEqual(text.nodeValue, "12");
	toggleBtn.click();
	assert.strictEqual(thenNode.style.display, "none");
	assert.strictEqual(elseNode.style.display, "contents");
	toggleBtn.click();
	assert.strictEqual(thenNode.style.display, "contents");
	assert.strictEqual(elseNode.style.display, "none");
	console.log("sfc wasm test: OK");
})().catch((err) => {
	console.error(err);
	process.exit(1);
});
