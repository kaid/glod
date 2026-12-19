// SFC async Resource island: SSR-style loading state -> fetch -> data branch.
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

function visibleText(node) {
	if (!node) return "";
	if (node.nodeType === 3) return node.nodeValue || "";
	if (node.style && node.style.display === "none") return "";
	let out = "";
	for (const c of node.childNodes) out += visibleText(c);
	return out;
}

function tick() { return new Promise((resolve) => setTimeout(resolve, 0)); }

function encodeProps(initial, url) {
	const urlBytes = new TextEncoder().encode(url);
	const buf = Buffer.alloc(8 + 4 + urlBytes.length);
	buf.writeBigInt64LE(BigInt(initial), 0);
	buf.writeUInt32LE(urlBytes.length, 8);
	Buffer.from(urlBytes).copy(buf, 12);
	return buf.toString("base64");
}

(async () => {
	const wasmPath = process.argv[2] || "/tmp/huginn_sfc_resource.wasm";
	let calls = 0;
	const fetchImpl = async (url, init) => {
		calls += 1;
		assert.strictEqual(url, "mock://data");
		assert.strictEqual(init.method, "GET");
		const body = String(40 + calls);
		return {
			ok: true,
			status: 200,
			async arrayBuffer() { return new TextEncoder().encode(body).buffer; },
		};
	};
	const fakeDocument = {
		createElement(tag) { return new FakeNode(1, tag); },
		createTextNode(text) { return new FakeNode(3, "#text", text); },
		createComment(text) { return new FakeNode(8, "#comment", text); },
	};
	const loader = await Huginn.load(fs.readFileSync(wasmPath), {
		auto: false,
		document: fakeDocument,
		fetchImpl,
	});

	const island = new FakeNode(1, "huginn-island");
	island.attrs.name = "Resource";
	island.attrs["data-props"] = encodeProps(0, "mock://data");
	const div = new FakeNode(1, "div");
	const btn = new FakeNode(1, "button");
	btn.attrs["data-hg-id"] = "1";
	const ifStart = new FakeNode(8, "#comment", "hg-if:1");
	const statusSpan = new FakeNode(1, "span");
	const statusText = new FakeNode(3, "#text", "loading");
	statusSpan.append(statusText);
	const ifEnd = new FakeNode(8, "#comment", "hg-eif:1");
	div.append(btn);
	div.append(ifStart);
	div.append(statusSpan);
	div.append(ifEnd);
	island.append(div);

	await loader.ensureWasm();
	assert.strictEqual(loader.hydrateElement(island), 1);
	assert.strictEqual(visibleText(div), "loading");
	assert.ok(!div.childNodes.some(n => n.nodeType === 1 && n.tagName === "huginn-if"));
	await tick();
	assert.strictEqual(visibleText(div), "41");

	btn.click();
	assert.strictEqual(visibleText(div), "loading");
	await tick();
	assert.strictEqual(visibleText(div), "42");
	assert.strictEqual(calls, 2);

	console.log("wasm sfc resource test: OK");
})().catch((err) => {
	console.error(err);
	process.exit(1);
});
