// Node smoke test for drivers/js rpc_call (server-action stub).
// Build:
//   odin build examples/rpc_wasm -target:js_wasm32 -out:/tmp/huginn_rpc.wasm
//   node tests/wasm_rpc_test.cjs /tmp/huginn_rpc.wasm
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
	const wasmPath = process.argv[2] || "/tmp/huginn_rpc.wasm";
	let calls = 0;
	const fetchImpl = async (url, init) => {
		calls += 1;
		assert.strictEqual(url, "http://mock/__huginn/action/double");
		assert.strictEqual(init.method, "POST");
		const input = new Uint8Array(init.body);
		const dv = new DataView(input.buffer, input.byteOffset, input.byteLength);
		const value = dv.getBigInt64(0, true);
		const outBuf = Buffer.alloc(8);
		outBuf.writeBigInt64LE(value * 2n);
		return {
			ok: true,
			status: 200,
			async arrayBuffer() {
				return outBuf.buffer.slice(outBuf.byteOffset, outBuf.byteOffset + outBuf.byteLength);
			},
		};
	};

	const loader = await Huginn.load(fs.readFileSync(wasmPath), {
		auto: false,
		fetchImpl,
		baseUrl: "http://mock",
	});

	const island = new FakeNode(1, "huginn-island");
	island.attrs.name = "Rpc";
	const div = new FakeNode(1, "div");
	const span = new FakeNode(1, "span");
	const text = new FakeNode(3, "#text", "5");
	const btn = new FakeNode(1, "button");
	span.append(text);
	div.append(span);
	div.append(btn);
	island.append(div);

	assert.strictEqual(loader.hydrateElement(island), 1);
	assert.strictEqual(text.nodeValue, "5");
	btn.click();
	await tick();
	assert.strictEqual(text.nodeValue, "10");
	assert.strictEqual(calls, 1);
	btn.click();
	await tick();
	assert.strictEqual(text.nodeValue, "20");
	assert.strictEqual(calls, 2);

	console.log("wasm rpc test: OK");
})().catch((err) => {
	console.error(err);
	process.exit(1);
});
