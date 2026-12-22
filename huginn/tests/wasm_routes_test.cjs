// File-based routes build: generated app package hydrates Index/Counter/About.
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
	appendChild(child) { return this.append(child); }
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

function propsString(s) {
	const bytes = Buffer.from(s, "utf8");
	const b = Buffer.alloc(4 + bytes.length);
	b.writeUInt32LE(bytes.length, 0);
	bytes.copy(b, 4);
	return b.toString("base64");
}

function wrapLayout(routeIsland) {
	const layoutIsland = new FakeNode(1, "huginn-island");
	layoutIsland.attrs.name = "Layout";
	layoutIsland.attrs["data-props"] = propsString("Huginn Site");
	const layoutDiv = new FakeNode(1, "div");
	const styleLink = new FakeNode(1, "link");
	layoutDiv.append(styleLink);
	const header = new FakeNode(1, "header");
	const brand = new FakeNode(1, "span");
	const brandText = new FakeNode(3, "#text", "?");
	brand.append(brandText);
	header.append(brand);
	const main = new FakeNode(1, "main");
	main.append(routeIsland);
	const footer = new FakeNode(1, "footer");
	footer.append(new FakeNode(3, "#text", "footer"));
	layoutDiv.append(header);
	layoutDiv.append(main);
	layoutDiv.append(footer);
	layoutIsland.append(layoutDiv);
	return { layoutIsland, brandText };
}

(async () => {
	const wasmPath = process.argv[2] || "/tmp/huginn_routes.wasm";
	const loader = await Huginn.load(fs.readFileSync(wasmPath), { auto: false });

	// ---- route "/" : Index island containing Counter island ----
	const indexIsland = new FakeNode(1, "huginn-island");
	indexIsland.attrs.name = "Index";
	const homeDiv = new FakeNode(1, "div");
	const h1 = new FakeNode(1, "h1");
	h1.append(new FakeNode(3, "#text", "Huginn Routes"));
	const p = new FakeNode(1, "p");
	const msgText = new FakeNode(3, "#text", "home");
	p.append(msgText);

	const counterIsland = new FakeNode(1, "huginn-island");
	counterIsland.attrs.name = "Counter";
	counterIsland.attrs["data-props"] = propsI64(7);
	const counterDiv = new FakeNode(1, "div");
	const valueSpan = new FakeNode(1, "span");
	const valueText = new FakeNode(3, "#text", "7");
	valueSpan.append(valueText);
	const incBtn = new FakeNode(1, "button");
	incBtn.append(new FakeNode(3, "#text", "+1"));
	counterDiv.append(valueSpan);
	counterDiv.append(incBtn);
	counterIsland.append(counterDiv);

	homeDiv.append(h1);
	homeDiv.append(p);
	homeDiv.append(counterIsland);
	indexIsland.append(homeDiv);

	const idxLayout = wrapLayout(indexIsland);
	assert.strictEqual(loader.hydrateElement(idxLayout.layoutIsland), 1);
	assert.strictEqual(idxLayout.brandText.nodeValue, "Huginn Site");
	assert.strictEqual(loader.hydrateElement(indexIsland), 1);
	assert.strictEqual(loader.hydrateElement(counterIsland), 1);
	assert.strictEqual(msgText.nodeValue, "home");
	assert.strictEqual(valueText.nodeValue, "7");
	incBtn.click();
	assert.strictEqual(valueText.nodeValue, "8");

	// ---- route "/about" : input binding ----
	const aboutIsland = new FakeNode(1, "huginn-island");
	aboutIsland.attrs.name = "About";
	const aboutDiv = new FakeNode(1, "div");
	const aboutH1 = new FakeNode(1, "h1");
	aboutH1.append(new FakeNode(3, "#text", "About"));
	const input = new FakeNode(1, "input");
	const inputEv = new FakeNode(1, "span");
	const inputText = new FakeNode(3, "#text", "odin");
	inputEv.append(inputText);
	aboutDiv.append(aboutH1);
	aboutDiv.append(input);
	aboutDiv.append(inputEv);
	aboutIsland.append(aboutDiv);

	const aboutLayout = wrapLayout(aboutIsland);
	assert.strictEqual(loader.hydrateElement(aboutLayout.layoutIsland), 1);
	assert.strictEqual(loader.hydrateElement(aboutIsland), 1);
	assert.strictEqual(aboutLayout.brandText.nodeValue, "Huginn Site");
	assert.strictEqual(input.value, "odin");
	assert.strictEqual(inputText.nodeValue, "odin");
	input.value = "ada";
	for (const fn of input.listeners["input"] || []) fn({});
	assert.strictEqual(inputText.nodeValue, "ada");

	// ---- route "/post/[id]" : server load props serialized to island ----
	const postIsland = new FakeNode(1, "huginn-island");
	postIsland.attrs.name = "PostId";
	// Props{id: "42"} => u32 len 2 + "42" => base64 "AgAAADQy"
	postIsland.attrs["data-props"] = "AgAAADQy";
	const postDiv = new FakeNode(1, "div");
	const postP = new FakeNode(1, "p");
	const postText = new FakeNode(3, "#text", "42");
	postP.append(postText);
	postDiv.append(postP);
	postIsland.append(postDiv);
	const postLayout = wrapLayout(postIsland);
	assert.strictEqual(loader.hydrateElement(postLayout.layoutIsland), 1);
	assert.strictEqual(loader.hydrateElement(postIsland), 1);
	assert.strictEqual(postLayout.brandText.nodeValue, "Huginn Site");
	assert.strictEqual(postText.nodeValue, "42");

	// ---- nested directory route "/blog" : Layout > BlogLayout > BlogIndex ----
	const blogIndexIsland = new FakeNode(1, "huginn-island");
	blogIndexIsland.attrs.name = "BlogIndex";
	const blogIndexDiv = new FakeNode(1, "div");
	const blogH1 = new FakeNode(1, "h1");
	blogH1.append(new FakeNode(3, "#text", "Blog"));
	blogIndexDiv.append(blogH1);
	blogIndexIsland.append(blogIndexDiv);

	const blogLayoutIsland = new FakeNode(1, "huginn-island");
	blogLayoutIsland.attrs.name = "BlogLayout";
	const blogSection = new FakeNode(1, "section");
	const blogH2 = new FakeNode(1, "h2");
	const blogTitleText = new FakeNode(3, "#text", "?");
	blogH2.append(blogTitleText);
	const blogBody = new FakeNode(1, "div");
	blogBody.append(blogIndexIsland);
	blogSection.append(blogH2);
	blogSection.append(blogBody);
	blogLayoutIsland.append(blogSection);

	const blogOuter = wrapLayout(blogLayoutIsland);
	assert.strictEqual(loader.hydrateElement(blogOuter.layoutIsland), 1);
	assert.strictEqual(loader.hydrateElement(blogLayoutIsland), 1);
	assert.strictEqual(loader.hydrateElement(blogIndexIsland), 1);
	assert.strictEqual(blogOuter.brandText.nodeValue, "Huginn Site");
	assert.strictEqual(blogTitleText.nodeValue, "Blog Section");

	// ---- nested dynamic route "/blog/post/:id" : load props through nested layouts ----
	const blogPostIsland = new FakeNode(1, "huginn-island");
	blogPostIsland.attrs.name = "BlogPostId";
	// Props{id: "17"} => "AgAAADE3"
	blogPostIsland.attrs["data-props"] = "AgAAADE3";
	const blogPostDiv = new FakeNode(1, "div");
	const blogPostP = new FakeNode(1, "p");
	const blogPostText = new FakeNode(3, "#text", "17");
	blogPostP.append(blogPostText);
	blogPostDiv.append(blogPostP);
	blogPostIsland.append(blogPostDiv);
	const blogPostLayoutIsland = new FakeNode(1, "huginn-island");
	blogPostLayoutIsland.attrs.name = "BlogLayout";
	const blogPostSection = new FakeNode(1, "section");
	const blogPostH2 = new FakeNode(1, "h2");
	const blogPostTitle = new FakeNode(3, "#text", "?");
	blogPostH2.append(blogPostTitle);
	const blogPostBody = new FakeNode(1, "div");
	blogPostBody.append(blogPostIsland);
	blogPostSection.append(blogPostH2);
	blogPostSection.append(blogPostBody);
	blogPostLayoutIsland.append(blogPostSection);
	const blogPostOuter = wrapLayout(blogPostLayoutIsland);
	assert.strictEqual(loader.hydrateElement(blogPostOuter.layoutIsland), 1);
	assert.strictEqual(loader.hydrateElement(blogPostLayoutIsland), 1);
	assert.strictEqual(loader.hydrateElement(blogPostIsland), 1);
	assert.strictEqual(blogPostTitle.nodeValue, "Blog Section");
	assert.strictEqual(blogPostText.nodeValue, "17");

	// ---- error page island: Props{status=404, message="not found"} ----
	const errorIsland = new FakeNode(1, "huginn-island");
	errorIsland.attrs.name = "Error";
	errorIsland.attrs["data-props"] = "lAEAAAAAAAAJAAAAbm90IGZvdW5k";
	const errorDiv = new FakeNode(1, "div");
	const errorH1 = new FakeNode(1, "h1");
	const errorStatusText = new FakeNode(3, "#text", "?");
	errorH1.append(errorStatusText);
	const errorP = new FakeNode(1, "p");
	const errorMessageText = new FakeNode(3, "#text", "?");
	errorP.append(errorMessageText);
	errorDiv.append(errorH1);
	errorDiv.append(errorP);
	errorIsland.append(errorDiv);
	const errorOuter = wrapLayout(errorIsland);
	assert.strictEqual(loader.hydrateElement(errorOuter.layoutIsland), 1);
	assert.strictEqual(loader.hydrateElement(errorIsland), 1);
	assert.strictEqual(errorOuter.brandText.nodeValue, "Huginn Site");
	assert.strictEqual(errorStatusText.nodeValue, "404");
	assert.strictEqual(errorMessageText.nodeValue, "not found");

	// ---- nested error page: Layout > BlogLayout > BlogError(500, "blog post missing") ----
	const blogErrorIsland = new FakeNode(1, "huginn-island");
	blogErrorIsland.attrs.name = "BlogError";
	blogErrorIsland.attrs["data-props"] = "9AEAAAAAAAARAAAAYmxvZyBwb3N0IG1pc3Npbmc=";
	const blogErrorDiv = new FakeNode(1, "div");
	const blogErrorH1 = new FakeNode(1, "h1");
	const blogErrorStatusText = new FakeNode(3, "#text", "?");
	blogErrorH1.append(blogErrorStatusText);
	const blogErrorP = new FakeNode(1, "p");
	const blogErrorMessageText = new FakeNode(3, "#text", "?");
	blogErrorP.append(blogErrorMessageText);
	blogErrorDiv.append(blogErrorH1);
	blogErrorDiv.append(blogErrorP);
	blogErrorIsland.append(blogErrorDiv);
	const nestedBlogLayout = new FakeNode(1, "huginn-island");
	nestedBlogLayout.attrs.name = "BlogLayout";
	const nestedSection = new FakeNode(1, "section");
	const nestedH2 = new FakeNode(1, "h2");
	const nestedTitle = new FakeNode(3, "#text", "?");
	nestedH2.append(nestedTitle);
	const nestedBody = new FakeNode(1, "div");
	nestedBody.append(blogErrorIsland);
	nestedSection.append(nestedH2);
	nestedSection.append(nestedBody);
	nestedBlogLayout.append(nestedSection);
	const nestedOuter = wrapLayout(nestedBlogLayout);
	assert.strictEqual(loader.hydrateElement(nestedOuter.layoutIsland), 1);
	assert.strictEqual(loader.hydrateElement(nestedBlogLayout), 1);
	assert.strictEqual(loader.hydrateElement(blogErrorIsland), 1);
	assert.strictEqual(nestedOuter.brandText.nodeValue, "Huginn Site");
	assert.strictEqual(nestedTitle.nodeValue, "Blog Section");
	assert.strictEqual(blogErrorStatusText.nodeValue, "500");
	assert.strictEqual(blogErrorMessageText.nodeValue, "blog post missing");

	console.log("wasm routes test: OK");
})().catch((err) => {
	console.error(err);
	process.exit(1);
});
