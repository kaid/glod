// Client DOM morph test: node reuse, keyed reorder, input-value policy, island preservation.
const fs = require("fs");
const assert = require("assert");
const Huginn = require("../dom/huginn.js");

class FakeNode {
	constructor(nodeType, tag, value) {
		this.nodeType = nodeType;
		this.tagName = tag;
		this.nodeValue = value !== undefined ? value : null;
		this.childNodes = [];
		this.parentNode = null;
		this.attrs = {};
		this.listeners = {};
	}
	append(child) {
		child.parentNode = this;
		this.childNodes.push(child);
		return child;
	}
	insertBefore(node, ref) {
		if (node.parentNode) node.parentNode.removeChild(node);
		node.parentNode = this;
		const i = ref ? this.childNodes.indexOf(ref) : -1;
		if (i < 0) this.childNodes.push(node);
		else this.childNodes.splice(i, 0, node);
		return node;
	}
	removeChild(node) {
		const i = this.childNodes.indexOf(node);
		if (i >= 0) this.childNodes.splice(i, 1);
		node.parentNode = null;
		return node;
	}
	get firstChild() { return this.childNodes[0] || null; }
	get lastChild() { return this.childNodes[this.childNodes.length - 1] || null; }
	get nextSibling() {
		if (!this.parentNode) return null;
		const i = this.parentNode.childNodes.indexOf(this);
		return this.parentNode.childNodes[i + 1] || null;
	}
	addEventListener(name, fn) { (this.listeners[name] = this.listeners[name] || []).push(fn); }
	removeEventListener(name, fn) {
		const list = this.listeners[name] || [];
		const i = list.indexOf(fn);
		if (i >= 0) list.splice(i, 1);
	}
	getAttribute(name) { return Object.prototype.hasOwnProperty.call(this.attrs, name) ? this.attrs[name] : null; }
	getAttributeNames() { return Object.keys(this.attrs); }
	setAttribute(name, value) { this.attrs[name] = String(value); }
	removeAttribute(name) { delete this.attrs[name]; }
}

function el(tag, attrs = {}, children = []) {
	const n = new FakeNode(1, tag);
	for (const [k, v] of Object.entries(attrs)) n.setAttribute(k, v);
	for (const c of children) n.append(c);
	return n;
}
function text(v) { return new FakeNode(3, "#text", v); }
function docOf(root) { return { body: { firstElementChild: root } }; }

(async () => {
	const wasmPath = process.argv[2] || "/tmp/huginn_routes.wasm";
	const loader = await Huginn.load(fs.readFileSync(wasmPath), { auto: false });

	// Attribute sync, text update, removal of stale attributes/children.
	const oldRoot = el("div", { class: "old", "data-stale": "1", title: "old" }, [
		el("h1", {}, [text("Old")]),
		text("tail-old"),
	]);
	const newRoot = el("div", { class: "new", "data-fresh": "2", title: "new" }, [
		el("h1", {}, [text("New")]),
		text("tail-new"),
	]);
	const h1 = oldRoot.childNodes[0];
	assert.strictEqual(loader.morph(oldRoot, docOf(newRoot)), true);
	assert.strictEqual(oldRoot.getAttribute("class"), "new");
	assert.strictEqual(oldRoot.getAttribute("title"), "new");
	assert.strictEqual(oldRoot.getAttribute("data-fresh"), "2");
	assert.strictEqual(oldRoot.getAttribute("data-stale"), null);
	assert.strictEqual(oldRoot.childNodes[0], h1);
	assert.strictEqual(h1.childNodes[0].nodeValue, "New");
	assert.strictEqual(oldRoot.childNodes[1].nodeValue, "tail-new");

	// Keyed children reorder/update in place.
	const liA = el("li", { "data-key": "a" }, [text("A")]);
	const liB = el("li", { "data-key": "b" }, [text("B")]);
	const liC = el("li", { "data-key": "gone" }, [text("gone")]);
	const oldList = el("ul", {}, [liA, liC, liB]);
	const newList = el("ul", {}, [
		el("li", { "data-key": "b" }, [text("B2")]),
		el("li", { "data-key": "a" }, [text("A2")]),
	]);
	loader.morph(oldList, docOf(newList));
	assert.strictEqual(oldList.childNodes.length, 2);
	assert.strictEqual(oldList.childNodes[0], liB);
	assert.strictEqual(oldList.childNodes[1], liA);
	assert.strictEqual(liB.childNodes[0].nodeValue, "B2");
	assert.strictEqual(liA.childNodes[0].nodeValue, "A2");

	// Input value: a changed SSR value wins; an unchanged attr preserves user input.
	const changed = el("input", { value: "a" });
	changed.value = "typed";
	loader.morph(changed, docOf(el("input", { value: "b" })));
	assert.strictEqual(changed.value, "b");
	const same = el("input", { value: "a" });
	same.value = "typed";
	loader.morph(same, docOf(el("input", { value: "a" })));
	assert.strictEqual(same.value, "typed");

	// Checkbox property follows the checked attribute.
	const box = el("input", { type: "checkbox" });
	box.checked = false;
	loader.morph(box, docOf(el("input", { type: "checkbox", checked: "" })));
	assert.strictEqual(box.getAttribute("checked"), "");
	assert.strictEqual(box.checked, true);

	// Island boundary: same name+props skips subtree by default; opt out morphs through.
	const oldIsland = el("huginn-island", { name: "Counter", "data-props": "AQAAAA==" }, [el("span", {}, [text("1")])]);
	loader.morph(oldIsland, docOf(el("huginn-island", { name: "Counter", "data-props": "AQAAAA==" }, [el("span", {}, [text("9")])])));
	assert.strictEqual(oldIsland.childNodes[0].childNodes[0].nodeValue, "1");
	loader.morph(oldIsland, docOf(el("huginn-island", { name: "Counter", "data-props": "AQAAAA==" }, [el("span", {}, [text("9")])])), { preserveIslands: false });
	assert.strictEqual(oldIsland.childNodes[0].childNodes[0].nodeValue, "9");

	console.log("wasm morph test: OK");
})().catch((err) => {
	console.error(err);
	process.exit(1);
});
