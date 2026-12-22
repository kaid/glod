// Nested island composition: Page SSR embeds Counter; both hydrate independently.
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
	append(child) { child.parent = this; this.childNodes.push(child); return child; }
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

function propsI64(n) {
	const b = Buffer.alloc(8);
	b.writeBigInt64LE(BigInt(n));
	return b.toString("base64");
}

(async () => {
	const wasmPath = process.argv[2] || "/tmp/huginn_compose.wasm";
	const fakeDocument = {
		createElement(tag) { return new FakeNode(1, tag); },
		createTextNode(text) { return new FakeNode(3, "#text", text); },
		createComment(text) { return new FakeNode(8, "#comment", text); },
	};
	const loader = await Huginn.load(fs.readFileSync(wasmPath), { auto: false, document: fakeDocument });
	await loader.ensureWasm();

	// SSR DOM: <huginn-island name="Page"><div class="page"><h1>Compose</h1>
	//   <span class="base">5</span>
	//   <huginn-island name="Counter"><div class="counter"><span class="value">5</span>
	//     <button class="inc">+1</button></div></huginn-island></div></huginn-island>
	const pageIsland = new FakeNode(1, "huginn-island");
	pageIsland.attrs.name = "Page";
	pageIsland.attrs["data-props"] = propsI64(5);

	const pageDiv = new FakeNode(1, "div");
	const h1 = new FakeNode(1, "h1");
	h1.append(new FakeNode(3, "#text", "Compose"));
	const baseSpan = new FakeNode(1, "span");
	baseSpan.append(new FakeNode(8, "#comment", "hg-t:1"));
	const baseText = new FakeNode(3, "#text", "5");
	baseSpan.append(baseText);

	const counterIsland = new FakeNode(1, "huginn-island");
	counterIsland.attrs.name = "Counter";
	counterIsland.attrs["data-props"] = propsI64(5);
	const counterDiv = new FakeNode(1, "div");
	const valueSpan = new FakeNode(1, "span");
	valueSpan.append(new FakeNode(8, "#comment", "hg-t:1"));
	const valueText = new FakeNode(3, "#text", "5");
	valueSpan.append(valueText);
	const incBtn = new FakeNode(1, "button");
	incBtn.attrs["data-hg-id"] = "2";
	incBtn.append(new FakeNode(3, "#text", "+1"));
	counterDiv.append(valueSpan);
	counterDiv.append(incBtn);
	counterIsland.append(counterDiv);

	pageDiv.append(h1);
	pageDiv.append(baseSpan);
	pageDiv.append(counterIsland);
	pageIsland.append(pageDiv);

	// document order: outer island first, then nested island
	assert.strictEqual(loader.hydrateElement(pageIsland), 1);
	assert.strictEqual(loader.hydrateElement(counterIsland), 1);
	assert.strictEqual(baseText.nodeValue, "5");
	assert.strictEqual(valueText.nodeValue, "5");
	incBtn.click();
	assert.strictEqual(valueText.nodeValue, "6");

	console.log("wasm sfc compose test: OK");
})().catch((err) => {
	console.error(err);
	process.exit(1);
});
