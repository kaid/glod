// Node smoke test for core.Resource + drivers/js fetch capability.
// Build:
//   odin build examples/resource_wasm -target:js_wasm32 -out:/tmp/huginn_resource.wasm
//   node tests/wasm_resource_test.cjs /tmp/huginn_resource.wasm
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
	click() { for (const fn of this.listeners["click"] || []) fn({}); }
}

function tick() { return new Promise((resolve) => setTimeout(resolve, 0)); }

(async () => {
	const wasmPath = process.argv[2] || "/tmp/huginn_resource.wasm";
	let calls = 0;
	let aborts = 0;
	const fetchImpl = async (url, init) => {
		calls += 1;
		assert.strictEqual(url, "mock://item");
		assert.strictEqual(init.method, "GET");
		if (init.signal) {
			init.signal.addEventListener("abort", () => { aborts += 1; });
		}
		const body = String(40 + calls);
		return {
			ok: true,
			status: 200,
			async arrayBuffer() { return new TextEncoder().encode(body).buffer; },
		};
	};

	const loader = await Huginn.load(fs.readFileSync(wasmPath), {
		auto: false,
		fetchImpl,
	});

	const island = new FakeNode(1, "huginn-island");
	island.attrs.name = "Resource";
	const div = new FakeNode(1, "div");
	const span = new FakeNode(1, "span");
	const text = new FakeNode(3, "#text", "");
	const btn = new FakeNode(1, "button");
	span.append(text);
	div.append(span);
	div.append(btn);
	island.append(div);

	assert.strictEqual(loader.hydrateElement(island), 1);
	// resource starts in loading state synchronously
	assert.strictEqual(text.nodeValue, "loading");
	await tick();
	assert.strictEqual(text.nodeValue, "41");
	assert.strictEqual(calls, 1);

	// clicking retry re-triggers the source resource
	btn.click();
	assert.strictEqual(text.nodeValue, "loading");
	await tick();
	assert.strictEqual(text.nodeValue, "42");
	assert.strictEqual(calls, 2);
	assert.strictEqual(aborts, 0);

	console.log("wasm resource test: OK");
})().catch((err) => {
	console.error(err);
	process.exit(1);
});
