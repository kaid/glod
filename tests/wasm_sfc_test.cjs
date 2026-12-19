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
	appendChild(child) { child.parent = this; this.childNodes.push(child); return child; }
	click() { for (const fn of this.listeners["click"] || []) fn({}); }
}

function findButton(node, cls) {
	if (!node) return null;
	if (node.nodeType === 1 && node.tagName === "button" && node.attrs.class === cls) return node;
	for (const c of node.childNodes || []) {
		const got = findButton(c, cls);
		if (got) return got;
	}
	return null;
}

function visibleText(node) {
	if (!node) return "";
	if (node.nodeType === 3) return node.nodeValue || "";
	if (node.tagName === "button") return "";
	if (node.style && node.style.display === "none") return "";
	let out = "";
	for (const c of node.childNodes) out += visibleText(c);
	return out;
}

function comment(value) {
	const n = new FakeNode(8, "#comment", value);
	return n;
}

function buildIsland(propsBase64) {
	const island = new FakeNode(1, "huginn-island");
	island.attrs.name = "Counter";
	if (propsBase64 !== undefined) island.attrs["data-props"] = propsBase64;

	const div = new FakeNode(1, "div");
	div.attrs.class = "counter";

	const span = new FakeNode(1, "span");
	span.attrs.class = "value";
	span.append(comment("hg-t:1"));
	const text = new FakeNode(3, "#text", "0");
	span.append(text);

	const btn = new FakeNode(1, "button");
	btn.attrs.class = "inc";
	btn.attrs["data-hg-id"] = "2";
	btn.append(new FakeNode(3, "#text", "+1"));

	const toggleBtn = new FakeNode(1, "button");
	toggleBtn.attrs.class = "toggle";
	toggleBtn.attrs["data-hg-id"] = "3";
	toggleBtn.append(new FakeNode(3, "#text", "toggle"));

	const ifStart = comment("hg-if:1");
	const activeBranch = new FakeNode(1, "span");
	activeBranch.attrs.class = "then";
	activeBranch.append(new FakeNode(3, "#text", "shown"));
	const ifEnd = comment("hg-eif:1");

	const addBtn = new FakeNode(1, "button");
	addBtn.attrs.class = "add";
	addBtn.attrs["data-hg-id"] = "4";
	addBtn.append(new FakeNode(3, "#text", "add"));

	const doubleBtn = new FakeNode(1, "button");
	doubleBtn.attrs.class = "double";
	doubleBtn.attrs["data-hg-id"] = "5";
	doubleBtn.append(new FakeNode(3, "#text", "x2"));

	const resetBtn = new FakeNode(1, "button");
	resetBtn.attrs.class = "reset";
	resetBtn.attrs["data-hg-id"] = "6";
	resetBtn.append(new FakeNode(3, "#text", "reset"));

	const list = new FakeNode(1, "ul");
	list.attrs.class = "list";
	const input = new FakeNode(1, "input");
	input.attrs.class = "name";
	input.attrs["data-hg-id"] = "8";
	const nameOut = new FakeNode(1, "span");
	nameOut.attrs.class = "name_out";
	nameOut.append(comment("hg-t:9"));
	const nameText = new FakeNode(3, "#text", "odin");
	nameOut.append(nameText);
	const checkbox = new FakeNode(1, "input");
	checkbox.attrs.class = "check";
	checkbox.attrs.type = "checkbox";
	checkbox.attrs["data-hg-id"] = "10";
	checkbox.checked = false;
	const eachWrapper = new FakeNode(1, "huginn-each");
	eachWrapper.attrs["data-hg-id"] = "7";
	const li1 = new FakeNode(1, "li");
	li1.append(new FakeNode(3, "#text", "alpha"));
	const li2 = new FakeNode(1, "li");
	li2.append(new FakeNode(3, "#text", "beta"));
	eachWrapper.append(li1);
	eachWrapper.append(li2);
	list.append(eachWrapper);

	div.append(span);
	div.append(btn);
	div.append(toggleBtn);
	div.append(ifStart);
	div.append(activeBranch);
	div.append(ifEnd);
	div.append(addBtn);
	div.append(doubleBtn);
	div.append(resetBtn);
	div.append(list);
	div.append(input);
	div.append(nameOut);
	div.append(checkbox);
	island.append(div);
	return { island, div, text, btn, toggleBtn, ifStart, ifEnd, addBtn, doubleBtn, resetBtn, eachWrapper, input, nameOut, checkbox };
}

(async () => {
	const wasmPath = process.argv[2] || "/tmp/huginn_sfc_counter.wasm";
	const fakeDocument = {
		createElement(tag) { return new FakeNode(1, tag); },
		createTextNode(text) { return new FakeNode(3, "#text", text); },
	};
	const fetchImpl = async (url, init) => {
		assert.strictEqual(url, "http://mock/__huginn/action/double_action");
		assert.strictEqual(init.method, "POST");
		const input = new Uint8Array(init.body);
		const dv = new DataView(input.buffer, input.byteOffset, input.byteLength);
		const value = dv.getBigInt64(0, true);
		const factor = dv.getBigInt64(8, true);
		const outBuf = Buffer.alloc(8);
		outBuf.writeBigInt64LE(value * factor);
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
		document: fakeDocument,
		fetchImpl,
		baseUrl: "http://mock",
	});
	const props10 = Buffer.alloc(8);
	props10.writeBigInt64LE(10n);
	const { island, div, text, btn, toggleBtn, addBtn, doubleBtn, resetBtn, eachWrapper, input, nameOut, checkbox } =
		buildIsland(props10.toString("base64"));
	await loader.ensureWasm();
	assert.strictEqual(loader.hydrateElement(island), 1);
	assert.strictEqual(text.nodeValue, "10");
	// SSR static attribute stays intact after hydration
	assert.strictEqual(div.attrs.class, "counter");
	// {#if} branches render between comment anchors without any huginn-if elements
	assert.ok(!div.childNodes.some(n => n.nodeType === 1 && n.tagName === "huginn-if"), "huginn-if nodes should not exist");
	assert.ok(div.childNodes.some(n => n.nodeType === 8 && n.nodeValue === "hg-if:1"));
	assert.ok(div.childNodes.some(n => n.nodeType === 8 && n.nodeValue === "hg-eif:1"));
	assert.ok(visibleText(div).includes("shown") && !visibleText(div).includes("hidden"));
	btn.click();
	assert.strictEqual(text.nodeValue, "11");
	btn.click();
	assert.strictEqual(text.nodeValue, "12");
	toggleBtn.click();
	assert.ok(visibleText(div).includes("hidden") && !visibleText(div).includes("shown"));
	toggleBtn.click();
	assert.ok(visibleText(div).includes("shown") && !visibleText(div).includes("hidden"));

	// {#each} rendered two items (rebuild replaced SSR children with fresh nodes)
	assert.strictEqual(eachWrapper.childNodes.length, 2);
	assert.strictEqual(visibleText(eachWrapper.childNodes[0]), "alpha");
	assert.strictEqual(visibleText(eachWrapper.childNodes[1]), "beta");
	addBtn.click();
	assert.strictEqual(eachWrapper.childNodes.length, 3);
	assert.strictEqual(visibleText(eachWrapper.childNodes[2]), "new item");

	// per-item event handler receives (ctx, item): remove the first "alpha" item
	const firstLi = eachWrapper.childNodes[0];
	const removeBtn = findButton(firstLi, "rm");
	assert.strictEqual(removeBtn.tagName, "button");
	removeBtn.click();
	assert.strictEqual(eachWrapper.childNodes.length, 2);
	assert.strictEqual(visibleText(eachWrapper.childNodes[0]), "beta");
	assert.strictEqual(visibleText(eachWrapper.childNodes[1]), "new item");

	// Repeated list rebuilds recycle DOM handle ids instead of growing forever
	for (let i = 0; i < 8; i++) addBtn.click();
	assert.strictEqual(eachWrapper.childNodes.length, 10);
	assert.ok(loader.handles.length < 300, "handle table grew: " + loader.handles.length);

	// SFC @(server_action) client stub: double 12 -> 24
	doubleBtn.click();
	assert.strictEqual(text.nodeValue, "12");
	await new Promise((resolve) => setTimeout(resolve, 0));
	assert.strictEqual(text.nodeValue, "24");

	// inline event expression: @click={hg.set(ctx.count, 0)}
	resetBtn.click();
	assert.strictEqual(text.nodeValue, "0");

	// input value attr binding + @input={... input_value ...}
	assert.strictEqual(input.value, "odin");
	assert.strictEqual(visibleText(nameOut), "odin");
	input.value = "ada";
	for (const fn of input.listeners["input"] || []) fn({});
	assert.strictEqual(visibleText(nameOut), "ada");

	// boolean attr (checked) binding + input_checked event variable
	assert.strictEqual(checkbox.checked, true);
	checkbox.checked = false;
	for (const fn of checkbox.listeners["change"] || []) fn({});
	assert.ok(visibleText(div).includes("hidden") && !visibleText(div).includes("shown"));
	toggleBtn.click();
	assert.strictEqual(checkbox.checked, true);
	assert.ok(visibleText(div).includes("shown") && !visibleText(div).includes("hidden"));
	console.log("sfc wasm test: OK");
})().catch((err) => {
	console.error(err);
	process.exit(1);
});
