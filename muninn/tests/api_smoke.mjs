// Backend/API smoke test for Muninn: sessions across restarts, uploads, CSRF,
// rich HTML sanitization, publish validation and multi-user ownership.
// Usage: node tests/api_smoke.mjs [server_bin]
import { spawn, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert';
import zlib from 'node:zlib';

const serverBin = path.resolve(process.argv[2] || './build/app');
let port = 18260 + Math.floor(Math.random() * 40);
let base = `http://127.0.0.1:${port}`;
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'muninn-api-smoke-'));
const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=', 'base64');
let server = null;

function startServer() {
	server = spawn(serverBin, [String(port)], { cwd: tmp, env: { ...process.env, MUNINN_CONFIG: path.join(tmp, 'muninn.toml') }, stdio: 'ignore' });
}
async function stopServer() {
	if (!server) return;
	const proc = server;
	server = null;
	if (proc.exitCode === null) {
		await new Promise(r => {
			proc.once('exit', r);
			proc.kill('SIGKILL');
			setTimeout(r, 1000);
		});
	}
	await new Promise(r => setTimeout(r, 150));
}
async function waitServer() {
	for (let i = 0; i < 80; i++) {
		try { if ((await fetch(base + '/')).ok) return; } catch {}
		await new Promise(r => setTimeout(r, 100));
	}
	throw new Error('server did not start');
}
async function restartServer() {
	await stopServer();
	port = 18300 + Math.floor(Math.random() * 200);
	base = `http://127.0.0.1:${port}`;
	startServer();
	await waitServer();
}
const sleep = ms => new Promise(r => setTimeout(r, ms));
// SSR emits inactive {#if} branches inside <huginn-if style="display:none">;
// strip simple hidden branches to assert what a visitor can actually see.
function visibleHtml(html) {
	return html.replace(/<huginn-if style="display:none">(?:(?!<\/?huginn-if)[\s\S])*?<\/huginn-if>/g, '');
}
function scriptSources(html) {
	return [...html.matchAll(/<script[^>]*src="([^"]+)"/g)].map(m => {
		try { return new URL(m[1], base).pathname; } catch { return m[1]; }
	});
}
const LAZY_SCRIPTS = ['/editor.js', '/interactions.js', '/media.js', '/presence.js', '/presence-list.js', '/admin-stories.js', '/setup.js'];
function assertScripts(html, label) {
	const srcs = scriptSources(html);
	assert(srcs.includes('/andvari.js'), `${label}: andvari.js missing`);
	assert(srcs.includes('/bootstrap.js'), `${label}: bootstrap.js missing`);
	assert(html.includes('/huginn.js'), `${label}: huginn runtime missing`);
	for (const s of LAZY_SCRIPTS) assert(!srcs.includes(s), `${label}: ${s} should load on demand, not inline in HTML`);
}

function cookieOf(res) {
	const list = typeof res.headers.getSetCookie === 'function'
		? res.headers.getSetCookie()
		: [res.headers.get('set-cookie') || ''];
	const raw = list.find(x => x && x.includes('muninn_session=')) || '';
	const m = /muninn_session=([^;]+)/.exec(raw);
	return m ? `muninn_session=${m[1]}` : '';
}
async function postForm(urlPath, fields, cookie = '', extraHeaders = {}) {
	const body = new URLSearchParams();
	for (const [k, v] of Object.entries(fields)) body.append(k, v);
	const res = await fetch(base + urlPath, {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded', ...(cookie ? { Cookie: cookie } : {}), ...extraHeaders },
		body: body.toString(),
		redirect: 'manual',
	});
	return { res, status: res.status, text: await res.text(), cookie: cookieOf(res) };
}

function replyIdFromStory(html, body) {
	const idx = html.indexOf(body);
	assert(idx >= 0, `comment body not found: ${body}`);
	const before = html.slice(0, idx);
	const matches = [...before.matchAll(/<article[^>]*id="(\d+)"/g)];
	assert(matches.length > 0, `comment id not found for: ${body}`);
	return Number(matches.at(-1)[1]);
}

function queryDb(sql) {
	return execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), sql], { encoding: 'utf8' }).trim();
}

function htmlAttr(html, name) {
	const m = new RegExp(name + '="([^"]*)"').exec(html || '');
	return m ? m[1] : '';
}

function inviteTokenFromLink(link) {
	const m = /[?&]invite=([0-9a-f]+)/.exec(link || '');
	assert(m, 'invite link should contain a token: ' + link);
	return m[1];
}

function accountTokenFromLink(link, route) {
	const m = new RegExp(route + '\\?token=([0-9a-f]+)').exec(link || '');
	assert(m, `${route} link should contain a token: ${link}`);
	return m[1];
}

function crc32(buf) {
	let c = 0xffffffff;
	for (let i = 0; i < buf.length; i++) {
		c ^= buf[i];
		for (let k = 0; k < 8; k++) c = (c >>> 1) ^ (0xedb88320 & -(c & 1));
	}
	return (c ^ 0xffffffff) >>> 0;
}
function makePng(w, h) {
	const row = Buffer.alloc(1 + w * 4);
	row[0] = 0;
	for (let x = 0; x < w; x++) {
		row[1 + x * 4] = 40;
		row[1 + x * 4 + 1] = 120;
		row[1 + x * 4 + 2] = 200;
		row[1 + x * 4 + 3] = 255;
	}
	const raw = Buffer.alloc((1 + w * 4) * h);
	for (let y = 0; y < h; y++) row.copy(raw, y * row.length);
	const chunk = (type, data) => {
		const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
		const body = Buffer.concat([Buffer.from(type), data]);
		const crc = Buffer.alloc(4); crc.writeUInt32BE(crc32(body));
		return Buffer.concat([len, body, crc]);
	};
	const ihdr = Buffer.alloc(13);
	ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 6;
	return Buffer.concat([
		Buffer.from([137,80,78,71,13,10,26,10]),
		chunk('IHDR', ihdr),
		chunk('IDAT', zlib.deflateSync(raw)),
		chunk('IEND', Buffer.alloc(0)),
	]);
}

async function register(name) {
	const r = await postForm('/register', { username: name, display_name: name.charAt(0).toUpperCase() + name.slice(1), password: 'secret12' });
	assert.equal(r.status, 303, 'register should redirect');
	assert.equal(r.res.headers.get('location'), '/workspace/write');
	assert(r.cookie, 'register should set session cookie');
	return r.cookie;
}

try {
	// ---- Sessions persist across restart in the default temp cwd ----
	startServer();
	await waitServer();
	// ---- Production config, health check, and security headers ----
	let health = await fetch(base + '/healthz');
	assert.equal(health.status, 200);
	assert.match(health.headers.get('content-type') || '', /application\/json/);
	const healthJson = await health.json();
	assert.equal(healthJson.ok, true);
	assert.equal(healthJson.db, true);
	assert.equal(healthJson.schema, 25);
	assert.equal(healthJson.site, 'Muninn');
	let healthPost = await postForm('/healthz', { probe: '1' });
	assert.equal(healthPost.status, 405);
	let homeHeaders = await fetch(base + '/');
	assert.equal(homeHeaders.headers.get('x-content-type-options'), 'nosniff');
	assert.equal(homeHeaders.headers.get('x-frame-options'), 'DENY');
	const homeHtmlHead = await (await fetch(base + '/')).text();
	assertScripts(homeHtmlHead, 'home');
	const hashedAsset = (name) => {
		const m = new RegExp(name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '\\?v=[0-9a-f]+').exec(homeHtmlHead);
		return m ? m[0] : '';
	};
	assert(homeHtmlHead.includes('<script>window.__HUGINN_ASSETS={'), 'page head should inject the public asset version map');
	assert(/"\/editor\.js":"\/editor\.js\?v=[0-9a-f]+"/.test(homeHtmlHead), 'lazy script entries should point at versioned URLs');
	const andvariHashed = hashedAsset('/andvari.js');
	const bootstrapHashed = hashedAsset('/bootstrap.js');
	const huginnHashed = hashedAsset('/huginn.js');
	const wasmHashed = hashedAsset('/app.wasm');
	const runesHashed = hashedAsset('/runes.css');
	assert(andvariHashed && bootstrapHashed && huginnHashed && wasmHashed && runesHashed, 'page HTML should reference versioned asset URLs');
	const andvariCached = await fetch(base + andvariHashed);
	assert.equal(andvariCached.status, 200);
	assert.match(andvariCached.headers.get('cache-control') || '', /public, max-age=31536000, immutable/, 'hashed public JS should be immutable-cached');
	assert.match(andvariCached.headers.get('vary') || '', /Accept-Encoding/);
	const huginnHasherRes = await fetch(base + huginnHashed, { headers: { 'Accept-Encoding': 'gzip' } });
	assert.equal(huginnHasherRes.status, 200);
	assert.match(huginnHasherRes.headers.get('cache-control') || '', /public, max-age=31536000, immutable/, 'hashed huginn.js should be immutable-cached');
	assert.match(huginnHasherRes.headers.get('vary') || '', /Accept-Encoding/);
	await huginnHasherRes.arrayBuffer();
	const wasmHasherRes = await fetch(base + wasmHashed, { headers: { 'Accept-Encoding': 'gzip' } });
	assert.equal(wasmHasherRes.status, 200);
	assert.match(wasmHasherRes.headers.get('cache-control') || '', /public, max-age=31536000, immutable/, 'hashed app.wasm should be immutable-cached');
	await wasmHasherRes.arrayBuffer();
	const runesHasherRes = await fetch(base + runesHashed);
	assert.equal(runesHasherRes.status, 200);
	assert.match(runesHasherRes.headers.get('cache-control') || '', /public, max-age=31536000, immutable/, 'hashed runes.css should be immutable-cached');
	assert.match(runesHasherRes.headers.get('content-encoding') || '', /gzip/, 'hashed runes.css should be served precompressed');
	assert.match(runesHasherRes.headers.get('vary') || '', /Accept-Encoding/);
	await runesHasherRes.text();
	assert.match(homeHeaders.headers.get('content-security-policy') || '', /default-src 'self'/);
	assert.match(homeHeaders.headers.get('content-security-policy') || '', /'wasm-unsafe-eval'/);
	assert.match(homeHeaders.headers.get('permissions-policy') || '', /camera=\(\)/);
	// Static runtime assets carry ETags and support conditional 304 responses.
	const jsRes = await fetch(base + '/huginn.js');
	assert.equal(jsRes.status, 200);
	assert.match(jsRes.headers.get('cache-control') || '', /no-cache/);
	const jsEtag = jsRes.headers.get('etag');
	assert(jsEtag, 'huginn.js should emit an ETag');
	const jsBody = await jsRes.text();
	assert(jsBody.length < 72000, 'huginn.js should be minified at build time: ' + jsBody.length);
	const jsCached = await fetch(base + '/huginn.js', { headers: { 'If-None-Match': jsEtag } });
	assert.equal(jsCached.status, 304, 'unchanged huginn.js should revalidate with 304');
	assert.equal(jsCached.headers.get('etag'), jsEtag);
	const wasmRes = await fetch(base + '/app.wasm', { headers: { 'Accept-Encoding': 'gzip' } });
	assert.equal(wasmRes.status, 200);
	assert.match(wasmRes.headers.get('cache-control') || '', /no-cache/);
	const wasmEtag = wasmRes.headers.get('etag');
	assert(wasmEtag, 'app.wasm should emit an ETag');
	await wasmRes.arrayBuffer();
	const wasmCached = await fetch(base + '/app.wasm', { headers: { 'Accept-Encoding': 'gzip', 'If-None-Match': wasmEtag } });
	assert.equal(wasmCached.status, 304, 'unchanged app.wasm should revalidate with 304');
	assert.equal(wasmCached.headers.get('etag'), wasmEtag);
	// Setup gate + first-run wizard.
	let gate = await fetch(base + '/login', { redirect: 'manual' });
	assert.equal(gate.status, 303);
	assert.equal(gate.headers.get('location'), '/setup');
	let setupPage = await fetch(base + '/setup');
	assert.equal(setupPage.status, 200);
	let setupHtml = await setupPage.text();
	assert(setupHtml.includes('Configure Muninn'));
	assert(setupHtml.includes('name="site_name"'));
	assert(setupHtml.includes('name="storage_backend"'));
	assert(setupHtml.includes('name="s3_endpoint"'));
	assert(setupHtml.includes('data-setup-s3="1"'), 'setup page should mark the S3 settings block');
	assert(setupHtml.includes('data-andvari-select="1"'), 'storage backend should use the shadcn-style Select component');
	assert(setupHtml.includes('name="admin_username"'));
	assertScripts(setupHtml, 'setup');
	let setupRes = await postForm('/setup', {
		site_name: 'Muninn', base_url: '', db_path: '', uploads_dir: 'uploads',
		storage_backend: 'filesystem', s3_endpoint: '', s3_bucket: '', s3_region: '', s3_access_key: '', s3_secret_key: '', s3_prefix: '',
		admin_username: 'ada', admin_display_name: 'Ada Lovelace', admin_password: 'secret12',
	});
	assert.equal(setupRes.status, 303);
	assert.equal(setupRes.res.headers.get('location'), '/workspace/write');
	assert(setupRes.cookie, 'setup should sign in the first admin');
	let ada = setupRes.cookie;
	const adaHash = queryDb("SELECT password_hash FROM users WHERE username = 'ada'");
	assert(adaHash.startsWith('argon2id$19456$2$1$'), 'passwords should be stored with Argon2id OWASP parameters: ' + adaHash.slice(0, 32));
	assert(!fs.existsSync(path.join(tmp, 'muninn_sessions.tsv')), 'sessions should no longer use a TSV file');
	assert(Number(queryDb('SELECT COUNT(*) FROM sessions')) > 0, 'login should create a row in the DB sessions table');
	const writeHtml = await (await fetch(base + '/workspace/write', { headers: { Cookie: ada } })).text();
	assertScripts(writeHtml, 'write');
	const iconMatch = /\/icons\.svg\?v=[0-9a-f]+/.exec(writeHtml);
	assert(iconMatch, 'write page should reference a versioned icons.svg URL');
	const iconHashed = iconMatch[0];
	assert(writeHtml.includes('href="' + iconHashed + '#'), 'icon sprite refs should use the versioned URL');
	const iconHasherRes = await fetch(base + iconHashed);
	assert.equal(iconHasherRes.status, 200);
	assert.match(iconHasherRes.headers.get('cache-control') || '', /public, max-age=31536000, immutable/, 'hashed icons.svg should be immutable-cached');
	assert.match(iconHasherRes.headers.get('vary') || '', /Accept-Encoding/);
	await iconHasherRes.text();
	let setupAgain = await fetch(base + '/setup');
	assert((await setupAgain.text()).includes('Setup complete'));
	let setupHijack = await postForm('/setup', {
		site_name: 'Hijacked', base_url: '', db_path: 'evil.db', uploads_dir: 'uploads',
		storage_backend: 'filesystem', s3_endpoint: '', s3_bucket: '', s3_region: '', s3_access_key: '', s3_secret_key: '', s3_prefix: '',
		admin_username: 'attacker', admin_display_name: 'Attacker', admin_password: 'secret12',
	});
	assert.equal(setupHijack.status, 403, 'setup POST must be rejected after setup completes');
	const afterSetupHijack = await (await fetch(base + '/')).text();
	assert(!afterSetupHijack.includes('Hijacked'), 'rejected setup POST must not change site settings');
	let rw = await fetch(base + '/workspace/write', { headers: { Cookie: ada }, redirect: 'manual' });
	assert.equal(rw.status, 200);
	await restartServer();
	rw = await fetch(base + '/workspace/write', { headers: { Cookie: ada }, redirect: 'manual' });
	assert.equal(rw.status, 200, 'session should survive server restart');

	// ---- Upload auth / validation / serving / traversal ----
	let up = await fetch(base + '/api/uploads', { method: 'POST', headers: { 'Content-Type': 'image/png' }, body: png });
	assert.equal(up.status, 401);
	up = await fetch(base + '/api/uploads', { method: 'POST', headers: { Cookie: ada, 'Content-Type': 'image/png' }, body: png });
	assert.equal(up.status, 200);
	const upJson = await up.json();
	assert.equal(upJson.ok, true);
	assert.match(upJson.url, /^\/uploads\/[0-9a-f]+\.png$/);
	const imgRes = await fetch(base + upJson.url);
	assert.equal(imgRes.status, 200);
	assert.equal(imgRes.headers.get('content-type'), 'image/png');
	assert.match(imgRes.headers.get('cache-control') || '', /immutable/);
	assert.deepEqual(Buffer.from(await imgRes.arrayBuffer()), png);
	let bad = await fetch(base + '/api/uploads', { method: 'POST', headers: { Cookie: ada, 'Content-Type': 'image/png' }, body: 'not an image' });
	assert.equal(bad.status, 400);
	let trav = await fetch(base + '/uploads/..%2Fmuninn.db');
	assert.equal(trav.status, 404);

	// ---- Image variants / thumbnails ----
	const bigPng = makePng(1600, 900);
	let bigUp = await fetch(base + '/api/uploads', { method: 'POST', headers: { Cookie: ada, 'Content-Type': 'image/png' }, body: bigPng });
	assert.equal(bigUp.status, 200);
	const bigJson = await bigUp.json();
	assert.equal(bigJson.ok, true);
	assert.equal(bigJson.width, 1600);
	assert.equal(bigJson.height, 900);
	assert.match(bigJson.variants?.thumb || '', /_thumb\.png$/);
	assert.match(bigJson.variants?.medium || '', /_medium\.png$/);
	assert.match(bigJson.variants?.large || '', /_large\.png$/);
	for (const [label, vurl] of Object.entries(bigJson.variants)) {
		const vr = await fetch(base + vurl);
		assert.equal(vr.status, 200, `variant ${label} should be served`);
		assert.equal(vr.headers.get('content-type'), 'image/png');
		const vb = Buffer.from(await vr.arrayBuffer());
		assert.equal(vb[0], 0x89, 'variant should be PNG');
	}

	// ---- Media governance: metadata, search/sort/pagination, references, replace ----
	const upName = path.basename(upJson.url);
	let metaSave = await postForm('/workspace/media', { name: upName, intent: 'update_meta', alt: 'Blue cover alt', caption: 'Hero caption' }, ada);
	assert.equal(metaSave.status, 303);
	let mediaSearch = await (await fetch(base + '/workspace/media?q=Blue%20cover', { headers: { Cookie: ada } })).text();
	assert(mediaSearch.includes('Blue cover alt'));
	assert(mediaSearch.includes('Hero caption'));
	let mediaSort = await (await fetch(base + '/workspace/media?sort=size', { headers: { Cookie: ada } })).text();
	assert(mediaSort.includes('Largest'));
	assert(mediaSort.includes('Largest</a>') || mediaSort.includes('is-active'));
	let replaceUpload = await fetch(base + '/api/uploads', { method: 'POST', headers: { Cookie: ada, 'Content-Type': 'image/png' }, body: bigPng });
	const replaceJson = await replaceUpload.json();
	const replaceName = path.basename(replaceJson.url);
	const oldLarge = replaceJson.variants.large;
	const smallerPng = makePng(800, 600);
	let replaced = await fetch(base + '/api/media/replace?name=' + encodeURIComponent(replaceName), { method: 'POST', headers: { Cookie: ada, 'Content-Type': 'image/png' }, body: smallerPng });
	assert.equal(replaced.status, 200);
	const replacedJson = await replaced.json();
	assert.equal(replacedJson.url, replaceJson.url);
	assert.equal(replacedJson.width, 800);
	assert.equal(replacedJson.height, 600);
	assert(replacedJson.variants.thumb && replacedJson.variants.medium);
	assert(!replacedJson.variants.large, 'replacement smaller image should drop large variant');
	assert.equal((await fetch(base + replaceJson.url)).status, 200);
	assert.equal((await fetch(base + replacedJson.variants.thumb)).status, 200);
	assert.equal((await fetch(base + oldLarge)).status, 404, 'old large variant should be removed on replace');
	let replaceWrongType = await fetch(base + '/api/media/replace?name=' + encodeURIComponent(replaceName), { method: 'POST', headers: { Cookie: ada, 'Content-Type': 'image/webp' }, body: Buffer.from('RIFF0000WEBP') });
	assert.equal(replaceWrongType.status, 400);
	assert.match(await replaceWrongType.text(), /same image format/);
	// Pagination after enough uploads.
	for (let i = 0; i < 12; i++) {
		const u = await fetch(base + '/api/uploads', { method: 'POST', headers: { Cookie: ada, 'Content-Type': 'image/png' }, body: png });
		assert.equal(u.status, 200);
	}
	const mediaPage2 = await (await fetch(base + '/workspace/media?page=2', { headers: { Cookie: ada } })).text();
	assert(mediaPage2.includes('Page 2 of'));
	assert(mediaPage2.includes('Previous'));

	// ---- CSRF blocks cross-origin POST ----
	let csrf = await postForm('/api/autosave', { id: '', title: 'x', body: 'x' }, ada, { Origin: 'http://evil.example' });
	assert.equal(csrf.status, 403);
	assert.match(csrf.text, /cross-site request forbidden/);

	// ---- Rich HTML sanitization on autosave + publish ----
	const malicious = `<h2>Safe Title</h2><p>Hello <strong>world</strong></p>` +
		`<script>alert(1)</script><img src="x" onerror="alert(1)">` +
		`<a href="javascript:alert(1)">bad</a><a href="https://example.com">ok</a>` +
		`<a href="//evil.example/x">proto</a><img src="//evil.example/x.png" alt="proto">` +
		`<figure><img src="${upJson.url}" alt="safe"></figure><p><a href="/uploads/${path.basename(upJson.url)}">file</a></p>`;
	let auto = await postForm('/api/autosave', { id: '', title: 'Safe Title', subtitle: 'A safe short dek', tags: 'Security, Web Dev, #writing, 写作', body: malicious, cover_image: upJson.url }, ada);
	assert.equal(auto.status, 200);
	let autoJson = JSON.parse(auto.text);
	assert.equal(autoJson.ok, true);
	const storyId = autoJson.id;
	let pub = await postForm('/workspace/write', { id: String(storyId), intent: 'publish', title: 'Safe Title', subtitle: 'A safe short dek', tags: 'Security, Web Dev, #writing, 写作', body: malicious, cover_image: upJson.url }, ada);
	assert.equal(pub.status, 303);
	assert.equal(pub.res.headers.get('location'), `/story/${storyId}`);
	const storyHtml = await (await fetch(base + `/story/${storyId}`)).text();
	assert(!storyHtml.includes('<script>alert'), 'script must be stripped');
	assert(!storyHtml.includes('onerror'), 'event attributes must be stripped');
	assert(!storyHtml.includes('javascript:alert'), 'javascript URL must be stripped');
	assert(!storyHtml.includes('//evil.example'), 'protocol-relative URLs must be stripped');
	assert(storyHtml.includes('href="https://example.com"'), 'safe link kept');
	assert(storyHtml.includes(upJson.url), 'safe uploaded image kept');
	assert(storyHtml.includes('<strong>world</strong>'));
	// Structured content model is generated alongside sanitized body HTML.
	const storedContent = JSON.parse(queryDb(`SELECT content_json FROM stories WHERE id = ${storyId}`));
	assert.equal(storedContent.version, 1, 'content model version');
	assert(Array.isArray(storedContent.blocks) && storedContent.blocks.length >= 3, 'content blocks generated');
	assert(storedContent.blocks.some(b => b.type === 'heading' && b.level === 2 && b.html.includes('Safe Title')), 'heading block stored');
	assert(storedContent.blocks.some(b => b.type === 'paragraph' && b.html.includes('<strong>world</strong>')), 'paragraph block keeps sanitized inline html');
	assert(storedContent.blocks.some(b => b.type === 'image' && b.src === upJson.url), 'figure image parsed into image block');
	assert(!JSON.stringify(storedContent).includes('onerror'), 'content model never stores unsafe attributes');
	assert(storedContent.blocks.every(b => typeof b.id === 'string' && b.id.length > 2), 'content blocks have stable ids');
	const revisionContent = JSON.parse(queryDb(`SELECT content_json FROM story_revisions WHERE story_id = ${storyId} ORDER BY id LIMIT 1`));
	assert.equal(revisionContent.version, 1, 'revision snapshots include content model');
	let modulesEmpty = await fetch(base + `/api/story-modules?story_id=${storyId}`, { headers: { Cookie: ada } });
	assert.equal(modulesEmpty.status, 200);
	assert.deepEqual((await modulesEmpty.json()).modules, [], 'fresh story has no attachment modules');
	let unknownModule = await postForm('/api/story-modules', { intent: 'save', story_id: String(storyId), module_type: 'acme.unknown', host: 'attachment', placement: 'sidebar', data_json: '{}' }, ada);
	assert.equal(unknownModule.status, 400, 'unknown module types are rejected until an extension registers them');
	assert.match(unknownModule.text, /Unknown module type/);
	let moduleAnon = await fetch(base + `/api/story-modules?story_id=${storyId}`, { redirect: 'manual' });
	assert.equal(moduleAnon.status, 401);
	// Client-provided content model is canonical: custom ids survive, body HTML is
	// derived from the document and untrusted block types are rejected.
	const canonicalDoc = JSON.stringify({ version: 1, blocks: [
		{ id: 'custom-heading', type: 'heading', level: 2, html: 'Model Heading' },
		{ id: 'custom-para', type: 'paragraph', html: 'Canonical <strong>model</strong> text' },
	]});
	let modelAuto = await postForm('/api/autosave', { id: '', title: 'Model Story', subtitle: 'Content model', tags: 'model', body: '<p>ignored html body</p>', content_json: canonicalDoc, cover_image: '' }, ada);
	assert.equal(modelAuto.status, 200);
	const modelId = JSON.parse(modelAuto.text).id;
	const modelJson = JSON.parse(queryDb(`SELECT content_json FROM stories WHERE id = ${modelId}`));
	assert.equal(modelJson.blocks[0].id, 'custom-heading', 'editor-provided block ids preserved');
	assert.equal(modelJson.blocks.length, 2);
	const modelBody = queryDb(`SELECT body FROM stories WHERE id = ${modelId}`);
	assert(modelBody.includes('<h2>Model Heading</h2>') && modelBody.includes('Canonical <strong>model</strong> text'), 'body derived from content model');
	assert(!modelBody.includes('ignored html body'), 'body HTML input ignored when content_json is supplied');
	let modelPub = await postForm('/workspace/write', { id: String(modelId), intent: 'publish', title: 'Model Story', subtitle: 'Content model', tags: 'model', body: '<p>ignored</p>', content_json: canonicalDoc, cover_image: '' }, ada);
	assert.equal(modelPub.status, 303);
	const modelHtml = await (await fetch(base + `/story/${modelId}`)).text();
	assert(/<h2[^>]*>Model Heading<\/h2>/.test(modelHtml) && modelHtml.includes('Canonical <strong>model</strong> text'), 'published page renders client content model');
	let badModel = await postForm('/api/autosave', { id: '', title: 'Bad Model', subtitle: '', tags: '', body: '', content_json: JSON.stringify({ version: 1, blocks: [{ type: 'not-a-block' }] }), cover_image: '' }, ada);
	assert.equal(badModel.status, 400);
	assert.match(badModel.text, /Unsupported content block type/);
	let badImage = await postForm('/api/autosave', { id: '', title: 'Bad Image', subtitle: '', tags: '', body: '', content_json: JSON.stringify({ version: 1, blocks: [{ type: 'image', src: 'javascript:alert(1)' }] }), cover_image: '' }, ada);
	assert.equal(badImage.status, 400);
	assert.match(badImage.text, /unsafe or missing URL/);
	// Legacy imported HTML is read-only: only offline import can introduce it,
	// normal saves may keep it byte-for-byte while editing metadata.
	const legacyHtml = '<div class="old-article"><table><tr><td>Legacy cell</td></tr></table><p>Old CMS body</p></div>';
	const legacyDoc = JSON.stringify({ version: 1, mode: 'legacy_html', blocks: [{ id: 'legacy-1', type: 'legacy_html', source: 'phpcms', checksum: 'sha256:test', html: legacyHtml }] });
	let newLegacy = await postForm('/api/autosave', { id: '', title: 'New Legacy', subtitle: '', tags: '', body: '', content_json: legacyDoc, cover_image: '' }, ada);
	assert.equal(newLegacy.status, 400);
	assert.match(newLegacy.text, /can only be imported offline/);
	execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), `UPDATE stories SET content_json = '${legacyDoc.replaceAll("'", "''")}', body = '${legacyHtml.replaceAll("'", "''")}' WHERE id = ${modelId};`]);
	const changedLegacyDoc = JSON.stringify({ version: 1, mode: 'legacy_html', blocks: [{ id: 'legacy-1', type: 'legacy_html', source: 'phpcms', checksum: 'sha256:test', html: '<div>tampered</div>' }] });
	let legacyMutate = await postForm('/api/autosave', { id: String(modelId), title: 'Model Story', subtitle: 'Content model', tags: 'model', body: '<p>ignored</p>', content_json: changedLegacyDoc, cover_image: '' }, ada);
	assert.equal(legacyMutate.status, 400);
	assert.match(legacyMutate.text, /Legacy imported content is read-only/);
	let legacyDrop = await postForm('/api/autosave', { id: String(modelId), title: 'Model Story', subtitle: 'Content model', tags: 'model', body: '<p>replacement</p>', content_json: JSON.stringify({ version: 1, blocks: [{ id: 'p1', type: 'paragraph', html: 'replacement' }] }), cover_image: '' }, ada);
	assert.equal(legacyDrop.status, 400, 'legacy content cannot be replaced by normal blocks');
	let legacyMeta = await postForm('/api/autosave', { id: String(modelId), title: 'Model Story', subtitle: 'Legacy metadata updated', tags: 'model', body: '<p>ignored</p>', content_json: legacyDoc, cover_image: '' }, ada);
	assert.equal(legacyMeta.status, 200, 'metadata can be edited while legacy content stays untouched');
	const legacyStored = JSON.parse(queryDb(`SELECT content_json FROM stories WHERE id = ${modelId}`));
	assert.equal(legacyStored.mode, 'legacy_html');
	assert.deepEqual(legacyStored.blocks.map(b => ({ id: b.id, type: b.type, html: b.html, source: b.source, checksum: b.checksum })), JSON.parse(legacyDoc).blocks);
	assert.equal(queryDb(`SELECT subtitle FROM stories WHERE id = ${modelId}`), 'Legacy metadata updated');
	const legacyPage = await (await fetch(base + `/story/${modelId}`)).text();
	assert(legacyPage.includes('Legacy cell') && legacyPage.includes('data-content-mode="legacy_html"'), 'legacy HTML rendered inside read-only wrapper');
	assert(storyHtml.includes('class="story-cover"'), 'cover rendered');
	assert(storyHtml.includes('id="safe-title"'), 'story headings should receive anchor ids');
	assert(storyHtml.includes('data-story-toc') && storyHtml.includes('href="#safe-title"'), 'story page should render a TOC linked to heading anchors');
	assert(!storyHtml.includes('class="comment-error"'), 'empty comment error box should not render');
	assert(storyHtml.includes('A safe short dek'), 'subtitle rendered');
	assert(storyHtml.includes('href="/tag/security"'), 'tag link rendered');
	assert(storyHtml.includes('href="/tag/web-dev"'), 'normalized multi-word tag slug rendered');
	assert(storyHtml.includes('href="/tag/writing"'), 'leading-hash tag normalized');
	assert(storyHtml.includes('href="/tag/%E5%86%99%E4%BD%9C"'), 'unicode tag link encoded');
	let unicodeTag = await (await fetch(base + '/?tag=%E5%86%99%E4%BD%9C')).text();
	assert(unicodeTag.includes('Safe Title'), 'unicode tag filter matches after query decoding');

	// ---- Media library: listing, safe delete, auth ----
	const unusedUp = await fetch(base + '/api/uploads', { method: 'POST', headers: { Cookie: ada, 'Content-Type': 'image/png' }, body: png });
	assert.equal(unusedUp.status, 200);
	const unusedUrl = (await unusedUp.json()).url;
	const unusedName = path.basename(unusedUrl);
	let mediaPage = await fetch(base + '/workspace/media?q=' + encodeURIComponent(unusedName.slice(0, 8)), { headers: { Cookie: ada } });
	assert.equal(mediaPage.status, 200);
	let mediaHtml = await mediaPage.text();
	assert(mediaHtml.includes(unusedName));
	assert(mediaHtml.includes('Unused'));
	const bigPrefix = path.basename(bigJson.url).slice(0, 8);
	const bigMediaSearch = await (await fetch(base + '/workspace/media?q=' + encodeURIComponent(bigPrefix), { headers: { Cookie: ada } })).text();
	assert(bigMediaSearch.includes('3 variants'), 'media library should report generated variants');
	const bigThumb = path.basename(bigJson.variants.thumb);
	assert(bigMediaSearch.includes(`src="/uploads/${bigThumb}"`), 'media library should load the small thumbnail as the default src');
	assert(bigMediaSearch.includes('_thumb.png 320w') && bigMediaSearch.includes('_medium.png 640w'), 'media thumbnails should offer responsive srcset variants');
	assert(bigMediaSearch.includes('loading="lazy"') && bigMediaSearch.includes('decoding="async"'), 'media thumbnails should lazy-load asynchronously');
	let mediaAnon = await fetch(base + '/workspace/media', { redirect: 'manual' });
	assert.equal(mediaAnon.status, 303);
	assert.equal(mediaAnon.headers.get('location'), '/login');
	let usedDelete = await postForm('/workspace/media', { name: path.basename(upJson.url) }, ada);
	assert.equal(usedDelete.status, 400);
	assert.match(usedDelete.text, /still in use/);
	assert.equal((await fetch(base + upJson.url)).status, 200, 'referenced upload must remain served');
	let unusedDelete = await postForm('/workspace/media', { name: unusedName }, ada);
	assert.equal(unusedDelete.status, 303);
	assert.equal(unusedDelete.res.headers.get('location'), '/workspace/media');
	assert.equal((await fetch(base + unusedUrl)).status, 404, 'unused upload should be deleted');
	mediaHtml = await (await fetch(base + '/workspace/media?q=' + encodeURIComponent(unusedName.slice(0, 8)), { headers: { Cookie: ada } })).text();
	assert(!mediaHtml.includes(unusedName));
	let bigUnusedUp = await fetch(base + '/api/uploads', { method: 'POST', headers: { Cookie: ada, 'Content-Type': 'image/png' }, body: bigPng });
	const bigUnusedJson = await bigUnusedUp.json();
	const bigUnusedName = path.basename(bigUnusedJson.url);
	const thumbUrl = bigUnusedJson.variants.thumb;
	const bigDel = await postForm('/workspace/media', { name: bigUnusedName }, ada);
	assert.equal(bigDel.status, 303);
	assert.equal((await fetch(base + thumbUrl)).status, 404, 'deleting original should delete variants');

	// ---- Empty publish validation ----
	let bob = await register('bob');
	let empty = await postForm('/workspace/write', { id: '', intent: 'publish', title: 'Only title', body: '<p><br></p>', cover_image: '' }, bob);
	assert.equal(empty.status, 400);
	assert.match(empty.text, /Write something before publishing/);

	// ---- Multi-user ownership isolation ----
	let bobMediaDel = await postForm('/workspace/media', { name: path.basename(upJson.url) }, bob);
	assert.equal(bobMediaDel.status, 400);
	assert.match(bobMediaDel.text, /only manage your own media/);
	let bobMediaReplace = await fetch(base + '/api/media/replace?name=' + encodeURIComponent(path.basename(upJson.url)), { method: 'POST', headers: { Cookie: bob, 'Content-Type': 'image/png' }, body: png });
	assert.equal(bobMediaReplace.status, 400);
	assert.match(await bobMediaReplace.text(), /only manage your own media/);
	let longTitle = await postForm('/api/autosave', { id: '', title: 'x'.repeat(201), subtitle: '', tags: '', body: '<p>ok</p>', cover_image: '' }, bob);
	assert.equal(longTitle.status, 400);
	assert.match(longTitle.text, /Title is too long/);
	let longBody = await postForm('/api/autosave', { id: '', title: 'ok', subtitle: '', tags: '', body: '<p>' + 'x'.repeat(520 * 1024) + '</p>', cover_image: '' }, bob);
	assert.equal(longBody.status, 400);
	assert.match(longBody.text, /Story body is too large/);
	let bobAuto = await postForm('/api/autosave', { id: String(storyId), title: 'Hacked', body: '<p>Hacked</p>', cover_image: '' }, bob);
	assert.equal(bobAuto.status, 400);
	assert.match(bobAuto.text, /only edit your own stories/);
	let bobPub = await postForm('/workspace/write', { id: String(storyId), intent: 'publish', title: 'Hacked', body: '<p>Hacked</p>', cover_image: '' }, bob);
	assert.equal(bobPub.status, 400);
	const fullStoryRes = await fetch(base + `/story/${storyId}`);
	const afterStory = await fullStoryRes.text();
	assert(afterStory.includes('Safe Title'));
	assert(!afterStory.includes('Hacked'));
	const fragStoryRes = await fetch(base + `/story/${storyId}`, { headers: { 'X-Huginn-Fragment': '1' } });
	assert.equal(fragStoryRes.status, 200);
	assert.equal(fragStoryRes.headers.get('x-huginn-fragment'), '1');
	assert.match(fragStoryRes.headers.get('vary') || '', /X-Huginn-Fragment/i);
	const fragStory = await fragStoryRes.text();
	assert(fragStory.startsWith('<template data-huginn-head>'), 'route fragment should use a clean fragment envelope');
	assert(!fragStory.includes('<!doctype') && !fragStory.includes('<html'), 'route fragment should not wrap a full HTML document');
	assert(fragStory.includes('<title>') && fragStory.includes('data-huginn-head="description"'), 'route fragment should include title/head metadata');
	assert(fragStory.includes('data-huginn-route="1"') && fragStory.includes('<huginn-island'), 'route fragment should include the route island');
	assert(fragStory.includes('Safe Title'));
	assert(!fragStory.includes('class="site-header"') && !fragStory.includes('/huginn.js') && !fragStory.includes('<link rel="stylesheet"'), 'route fragment should omit layout and scripts');
	assert(afterStory.includes('class="site-header"') && afterStory.includes('/huginn.js'), 'full navigation should still return the complete document');
	const fragWorkspaceRes = await fetch(base + '/workspace/stories', { headers: { Cookie: ada, 'X-Huginn-Fragment': '1' } });
	assert.equal(fragWorkspaceRes.status, 200);
	assert.equal(fragWorkspaceRes.headers.get('x-huginn-fragment'), '1');
	const fragWorkspace = await fragWorkspaceRes.text();
	assert(fragWorkspace.startsWith('<template data-huginn-head>'), 'workspace fragment should be a clean fragment');
	assert(fragWorkspace.includes('data-huginn-layout="1"') && fragWorkspace.includes('admin-sidebar'), 'opt-in layout refresh should include the updated layout');
	assert(fragWorkspace.includes('data-huginn-route="1"'), 'workspace fragment should include the route island');

	// ---- Claps: auth, totals, per-user mine, max 50 (HTML fragment) ----
	const clapPost = (fields, cookie) => postForm('/fragments/clap', fields, cookie, { 'X-Huginn-Fragment': '1' });
	let clapGate = await postForm('/api/claps', { story_id: String(storyId), count: '1' }, ada);
	assert.equal(clapGate.status, 404, 'legacy JSON claps endpoint should be removed');
	let clapUnauth = await clapPost({ story_id: String(storyId), count: '1' });
	assert.equal(clapUnauth.status, 401);
	let clapA = await clapPost({ story_id: String(storyId), count: '5' }, ada);
	assert.equal(clapA.status, 200);
	assert.equal(htmlAttr(clapA.text, 'data-clap-count'), '5');
	assert.equal(htmlAttr(clapA.text, 'data-clap-mine'), '5');
	assert.equal(htmlAttr(clapA.text, 'data-clap-max'), '50');
	assert(clapA.text.includes('data-clap-controls="1"') && clapA.text.includes('<huginn-island'), 'claps should return an island HTML fragment');
	let clapA2 = await clapPost({ story_id: String(storyId), count: '60' }, ada);
	assert.equal(clapA2.status, 200);
	assert.equal(htmlAttr(clapA2.text, 'data-clap-count'), '50');
	assert.equal(htmlAttr(clapA2.text, 'data-clap-mine'), '50');
	let clapB = await clapPost({ story_id: String(storyId), count: '3' }, bob);
	assert.equal(clapB.status, 200);
	assert.equal(htmlAttr(clapB.text, 'data-clap-count'), '53');
	assert.equal(htmlAttr(clapB.text, 'data-clap-mine'), '3');
	let clapMissing = await clapPost({ story_id: '99999', count: '1' }, ada);
	assert.equal(clapMissing.status, 400);
	let clapNoHeader = await postForm('/fragments/clap', { story_id: String(storyId), count: '1' }, ada);
	assert.equal(clapNoHeader.status, 404, 'fragment routes require X-Huginn-Fragment');

	// ---- Comments: auth, create, escaped render, validation ----
	let commentUnauth = await postForm(`/story/${storyId}`, { story_id: String(storyId), body: 'hello' });
	assert.equal(commentUnauth.status, 303);
	assert.equal(commentUnauth.res.headers.get('location'), '/login');
	let commentAda = await postForm(`/story/${storyId}`, { story_id: String(storyId), body: '<script>alert(1)</script> thoughtful response' }, ada);
	assert.equal(commentAda.status, 303);
	assert.equal(commentAda.res.headers.get('location'), `/story/${storyId}`);
	let commentBob = await postForm(`/story/${storyId}`, { story_id: String(storyId), body: 'Bob says hello' }, bob);
	assert.equal(commentBob.status, 303);
	let commentEmpty = await postForm(`/story/${storyId}`, { story_id: String(storyId), body: '   ' }, ada);
	assert.equal(commentEmpty.status, 400);
	assert.match(commentEmpty.text, /Write a response first/);
	const commented = await (await fetch(base + `/story/${storyId}`)).text();
	assert(commented.includes('Responses (2)'));
	assert(commented.includes('Bob says hello'));
	assert(commented.includes('&lt;script&gt;alert(1)&lt;/script&gt; thoughtful response'));
	assert(!commented.includes('<script>alert(1)</script> thoughtful response'));
	assert(!commented.includes('data-clap-total'), 'signed-out story page should hide clap controls');
	const commentedAuthed = await (await fetch(base + `/story/${storyId}`, { headers: { Cookie: ada } })).text();
	assert(commentedAuthed.includes('data-clap-total="1">53<'), 'story page renders clap total');

	// ---- Profile settings: name, bio, avatar, validation ----
	let settingsGet = await fetch(base + '/workspace/account', { headers: { Cookie: ada }, redirect: 'manual' });
	assert.equal(settingsGet.status, 200);
	let settingsAnon = await fetch(base + '/workspace/account', { redirect: 'manual' });
	assert.equal(settingsAnon.status, 303);
	assert.equal(settingsAnon.headers.get('location'), '/login');
	let profileSave = await postForm('/workspace/account', { display_name: 'Ada L.', bio: 'Writing about compilers and stories.', avatar: upJson.url }, ada);
	assert.equal(profileSave.status, 303);
	assert.equal(profileSave.res.headers.get('location'), '/workspace/account?saved=1');
	let savedPage = await (await fetch(base + '/workspace/account?saved=1', { headers: { Cookie: ada } })).text();
	assert(savedPage.includes('Profile saved.'));
	let profilePage = await (await fetch(base + '/u/ada')).text();
	assert(profilePage.includes('Ada L.'));
	assert(profilePage.includes('Writing about compilers and stories.'));
	assert(profilePage.includes('data-slot="avatar"'), 'avatar component rendered on profile');
	assert(profilePage.includes(upJson.url));
	let profileBad = await postForm('/workspace/account', { display_name: '', bio: '', avatar: '' }, ada);
	assert.equal(profileBad.status, 400);
	assert.match(profileBad.text, /Display name cannot be empty/);
	let profileBadAvatar = await postForm('/workspace/account', { display_name: 'Ada L.', bio: '', avatar: 'javascript:alert(1)' }, ada);
	assert.equal(profileBadAvatar.status, 400);
	assert.match(profileBadAvatar.text, /Invalid avatar image URL/);

	// ---- Draft management: trash, restore, purge and filters ----
	let draft = await postForm('/api/autosave', { id: '', title: 'Trash Me', body: '<p>draft body</p>' }, ada);
	const draftId = JSON.parse(draft.text).id;
	let meAll = await (await fetch(base + '/workspace/stories?scope=mine', { headers: { Cookie: ada } })).text();
	assert(meAll.includes('Trash Me'));
	const meMulti = await (await fetch(base + '/workspace/stories?scope=mine&filter=drafts,published', { headers: { Cookie: ada } })).text();
	assert(meMulti.includes('Trash Me'), 'multi-status filter should include drafts');
	assert(meMulti.includes('Safe Title'), 'multi-status filter should include published stories');
	assert(meMulti.includes('Drafts, Published'), 'multi-status filter should render the combined status label');
	assert(meAll.includes('my-actions-menu'), 'library rows should expose action dropdown');
	assert(meAll.includes('>Trash</button>'), 'library action dropdown should expose Trash');
	const meSearch = await (await fetch(base + '/workspace/stories?scope=mine&q=Trash', { headers: { Cookie: ada } })).text();
	assert(meSearch.includes('Trash Me'));
	assert(meSearch.includes('Search:'));
	const meSearchMiss = await (await fetch(base + '/workspace/stories?scope=mine&q=zzznomatch', { headers: { Cookie: ada } })).text();
	assert(!meSearchMiss.includes('Trash Me'));
	assert(meSearchMiss.includes('No matching stories.'));
	const meTag = await (await fetch(base + '/workspace/stories?scope=mine&tag=writing', { headers: { Cookie: ada } })).text();
	assert(meTag.includes('Safe Title'), 'library tag filter should include tagged story');
	assert(meTag.includes('Tag:'));
	const meTagMiss = await (await fetch(base + '/workspace/stories?scope=mine&tag=zzznope', { headers: { Cookie: ada } })).text();
	assert(!meTagMiss.includes('Safe Title'), 'library tag filter should exclude untagged story');
	const meSortTitle = await (await fetch(base + '/workspace/stories?scope=mine&sort=title', { headers: { Cookie: ada } })).text();
	assert(meSortTitle.includes('Title A–Z'));
	let meSaveViewEmpty = await postForm('/workspace/stories', { intent: 'save_view', view_name: '  ', view_href: '/workspace/stories?scope=mine&filter=drafts' }, ada);
	assert.equal(meSaveViewEmpty.status, 400);
	let meSaveViewBad = await postForm('/workspace/stories', { intent: 'save_view', view_name: 'Bad', view_href: '/elsewhere' }, ada);
	assert.equal(meSaveViewBad.status, 400);
	let meSaveView = await postForm('/workspace/stories', { intent: 'save_view', view_name: 'My Draft Views', view_href: '/workspace/stories?scope=mine&filter=drafts&sort=title' }, ada);
	assert.equal(meSaveView.status, 303);
	assert.equal(meSaveView.res.headers.get('location'), '/workspace/stories?scope=mine&filter=drafts&sort=title&view_saved=1');
	const meSavedViewPage = await (await fetch(base + '/workspace/stories?scope=mine&filter=drafts&sort=title&view_saved=1', { headers: { Cookie: ada } })).text();
	assert(meSavedViewPage.includes('My Draft Views'));
	assert(meSavedViewPage.includes('Filter view saved.'));
	assert(meSavedViewPage.includes('Title A–Z'));
	const meViewId = /name="view_id" value="(\d+)"/.exec(meSavedViewPage)?.[1];
	assert(meViewId, 'me saved view id should render');
	let meDeleteView = await postForm('/workspace/stories', { intent: 'delete_view', view_id: meViewId, return_href: '/workspace/stories?scope=mine&filter=drafts' }, ada);
	assert.equal(meDeleteView.status, 303);
	assert.equal(meDeleteView.res.headers.get('location'), '/workspace/stories?scope=mine&filter=drafts&view_deleted=1');
	const meDeletedViewPage = await (await fetch(base + '/workspace/stories?scope=mine&filter=drafts&view_deleted=1', { headers: { Cookie: ada } })).text();
	assert(meDeletedViewPage.includes('Saved view removed.'));
	assert(!meDeletedViewPage.includes('My Draft Views'));
	let meBulkEmpty = await postForm('/workspace/stories', { story_ids: '', intent: 'bulk_trash' }, ada);
	assert.equal(meBulkEmpty.status, 400);
	assert.match(meBulkEmpty.text, /Select at least one story/);
	let meBulkTrash = await postForm('/workspace/stories', { story_ids: String(draftId), intent: 'bulk_trash', return_href: '/workspace/stories?scope=mine&filter=drafts' }, ada);
	assert.equal(meBulkTrash.status, 303);
	assert.equal(meBulkTrash.res.headers.get('location'), '/workspace/stories?scope=mine&filter=drafts&bulk=done&count=1');
	const meBulkTrashPage = await (await fetch(base + '/workspace/stories?scope=mine&filter=drafts&bulk=done&count=1', { headers: { Cookie: ada } })).text();
	assert(meBulkTrashPage.includes('Updated 1 selected story.'));
	const storyAfterBulkTrash = await (await fetch(base + `/story/${draftId}`)).text();
	assert(storyAfterBulkTrash.includes('Story not found'), 'bulk trash should hide story');
	const meTrashList = await (await fetch(base + '/workspace/stories?scope=mine&filter=trash', { headers: { Cookie: ada } })).text();
	assert(meTrashList.includes('Trash Me'));
	let meBulkRestore = await postForm('/workspace/stories', { story_ids: String(draftId), intent: 'bulk_restore', return_href: '/workspace/stories?scope=mine&filter=trash' }, ada);
	assert.equal(meBulkRestore.status, 303);
	assert.equal(meBulkRestore.res.headers.get('location'), '/workspace/stories?scope=mine&filter=trash&bulk=done&count=1');
	const meBulkRestorePage = await (await fetch(base + '/workspace/stories?scope=mine&filter=trash&bulk=done&count=1', { headers: { Cookie: ada } })).text();
	assert(meBulkRestorePage.includes('Updated 1 selected story.'));
	const meDraftAfterBulkRestore = await (await fetch(base + '/workspace/stories?scope=mine&filter=drafts', { headers: { Cookie: ada } })).text();
	assert(meDraftAfterBulkRestore.includes('Trash Me'));
	let trashed = await postForm('/workspace/stories', { id: String(draftId), filter: 'all', intent: 'trash' }, ada);
	assert.equal(trashed.status, 303);
	assert.equal(trashed.res.headers.get('location'), '/workspace/stories?scope=mine&filter=trash');
	let meTrash = await (await fetch(base + '/workspace/stories?scope=mine&filter=trash', { headers: { Cookie: ada } })).text();
	assert(meTrash.includes('Trash Me'));
	assert(meTrash.includes('Delete forever'));
	assert(meTrash.includes('>Restore</button>'));
	let hiddenFromDrafts = await (await fetch(base + '/workspace/stories?scope=mine&filter=drafts', { headers: { Cookie: ada } })).text();
	assert(!hiddenFromDrafts.includes('Trash Me'));
	let storyAfterTrash = await (await fetch(base + `/story/${draftId}`, { headers: { Cookie: ada } })).text();
	assert(storyAfterTrash.includes('Story not found'), 'trashed draft is hidden');
	let bobTrash = await postForm('/workspace/stories', { id: String(draftId), filter: 'trash', intent: 'restore' }, bob);
	assert.equal(bobTrash.status, 400, 'bob cannot restore ada story');
	let restored = await postForm('/workspace/stories', { id: String(draftId), filter: 'trash', intent: 'restore' }, ada);
	assert.equal(restored.status, 303);
	assert.equal(restored.res.headers.get('location'), '/workspace/stories?scope=mine&filter=drafts');
	let meDrafts = await (await fetch(base + '/workspace/stories?scope=mine&filter=drafts', { headers: { Cookie: ada } })).text();
	assert(meDrafts.includes('Trash Me'));
	await postForm('/workspace/stories', { id: String(draftId), filter: 'drafts', intent: 'trash' }, ada);
	let purged = await postForm('/workspace/stories', { id: String(draftId), filter: 'trash', intent: 'purge', return_href: '/workspace/stories?scope=mine&filter=trash&q=Trash' }, ada);
	assert.equal(purged.status, 303);
	assert.equal(purged.res.headers.get('location'), '/workspace/stories?scope=mine&filter=trash&q=Trash&updated=1', 'purge should preserve trash filters');
	const purgedPage = await (await fetch(base + '/workspace/stories?scope=mine&filter=trash&q=Trash&updated=1', { headers: { Cookie: ada } })).text();
	assert(purgedPage.includes('Story updated.'));
	let meTrashAfter = await (await fetch(base + '/workspace/stories?scope=mine&filter=trash', { headers: { Cookie: ada } })).text();
	assert(!meTrashAfter.includes('Trash Me'));
	let publishedTrash = await postForm('/workspace/stories', { id: String(storyId), filter: 'published', intent: 'trash' }, ada);
	assert.equal(publishedTrash.status, 400, 'published stories must be unpublished first');
	assert.match(publishedTrash.text, /Unpublish the story before moving it to trash/);

	// ---- Nested comment replies ----
	let rootId = Number(/<article[^>]*id="(\d+)"/.exec(commented)?.[1] || 0);
	const root = /<article[^>]*id="(\d+)"/.exec(commented);
	rootId = root ? Number(root[1]) : 0;
	assert(rootId > 0, 'could not find root comment id');
	let reply = await postForm(`/story/${storyId}`, { story_id: String(storyId), parent_id: String(rootId), body: 'A reply to the first response' }, bob);
	assert.equal(reply.status, 303);
	let deepReply = await postForm(`/story/${storyId}`, { story_id: String(storyId), parent_id: String(rootId + 1), body: 'Deep reply text' }, ada);
	assert.equal(deepReply.status, 303);
	let orphanReply = await postForm(`/story/${storyId}`, { story_id: String(storyId), parent_id: '999999', body: 'orphan' }, ada);
	assert.equal(orphanReply.status, 400);
	assert.match(orphanReply.text, /Reply target no longer exists/);
	const threaded = await (await fetch(base + `/story/${storyId}`, { headers: { Cookie: ada } })).text();
	assert(threaded.includes('Responses (4)'));
	const replyIdx = threaded.indexOf('A reply to the first response');
	const deepIdx = threaded.indexOf('Deep reply text');
	const rootIdx = threaded.indexOf('thoughtful response');
	assert(replyIdx > rootIdx, 'reply appears after its parent');
	assert(deepIdx > replyIdx, 'deep reply appears after the reply');
	assert(threaded.includes('comment-item is-reply'), 'reply nesting class rendered');
	assert(threaded.includes('comment-reply-toggle'), 'reply toggles rendered');
	// Arbitrary depth reply chain (no 2-level cap).
	let chainParent = replyIdFromStory(threaded, 'A reply to the first response');
	for (let level = 1; level <= 4; level++) {
		const body = `Deep chain level ${level}`;
		const r = await postForm(`/story/${storyId}`, { story_id: String(storyId), parent_id: String(chainParent), body }, bob);
		assert.equal(r.status, 303);
		const html = await (await fetch(base + `/story/${storyId}`, { headers: { Cookie: ada } })).text();
		chainParent = replyIdFromStory(html, body);
	}
	const threadedDeep = await (await fetch(base + `/story/${storyId}`, { headers: { Cookie: ada } })).text();
	assert(threadedDeep.includes('Deep chain level 4'), 'deeply nested reply should render');
	assert(threadedDeep.includes('--comment-depth: 5'), 'deep replies should carry depth for indentation');
	assert(threadedDeep.includes('comment-item is-reply'), 'deep replies should be classed as nested');
	const replyFormCount = (threadedDeep.match(/name="parent_id"/g) || []).length;
	assert(replyFormCount >= 8, 'every comment including the deepest reply should expose a reply form');

	// ---- Tag filtering, search, subtitle and pagination ----
	for (let i = 0; i < 8; i++) {
		const title = i === 0 ? 'Search Needle Story' : `Extra Story ${i}`;
		const subtitle = i === 0 ? 'Findable subtitle' : '';
		const tags = i === 0 ? 'Life, Notes' : 'Notes';
		const r = await postForm('/workspace/write', {
			id: '', intent: 'publish', title, subtitle, tags,
			body: `<p>Body number ${i} about thoughtful things.</p>`, cover_image: '',
		}, ada);
		assert.equal(r.status, 303, 'extra story should publish');
	}
	let home = await (await fetch(base + '/')).text();
	assertScripts(home, 'home logged in');
	const accountHtmlScripts = await (await fetch(base + '/workspace/account', { headers: { Cookie: ada } })).text();
	assertScripts(accountHtmlScripts, 'account');
	const mediaHtmlScripts = await (await fetch(base + '/workspace/media', { headers: { Cookie: ada } })).text();
	assertScripts(mediaHtmlScripts, 'media');
	const storiesHtmlScripts = await (await fetch(base + '/workspace/stories', { headers: { Cookie: ada } })).text();
	assertScripts(storiesHtmlScripts, 'stories');
	const notificationsHtmlScripts = await (await fetch(base + '/workspace/notifications', { headers: { Cookie: ada } })).text();
	assertScripts(notificationsHtmlScripts, 'notifications');
	assert(home.includes('Page 1 of 2'), 'home shows page count');
	assert(home.includes('href="/?page=2"'), 'home shows older page link');
	// Generated posters: deterministic SVG skeleton, semantic palette roles, no hardcoded demo asset files.
	const posterRe = /<span class="panel-art pg-art[^"]*"[^>]*>(<svg[\s\S]*?<\/svg>)<\/span>/;
	const posterA = posterRe.exec(home);
	assert(posterA && home.includes('pg-palette-') && posterA[1].includes('var(--pg-'), 'home hero should render generated poster SVG with palette roles');
	const homeAgain = await (await fetch(base + '/')).text();
	const posterB = posterRe.exec(homeAgain);
	assert(posterA && posterB && posterA[1] === posterB[1], 'generated posters should be deterministic for the same story');
	assert(!home.includes('Safe Title'), 'oldest story should be on page 2');
	let page2 = await (await fetch(base + '/?page=2')).text();
	assert(page2.includes('Safe Title'), 'page 2 contains oldest story');
	assert(page2.includes('Page 2 of 2'));
	let tagSecurity = await (await fetch(base + '/?tag=security')).text();
	assert(tagSecurity.includes('Safe Title'));
	assert(!tagSecurity.includes('Search Needle Story'));
	let tagLife = await (await fetch(base + '/?tag=life')).text();
	assert(tagLife.includes('Search Needle Story'));
	assert(!tagLife.includes('Safe Title'));
	const stripMarks = html => html.replace(/<\/?mark>/g, '');
	let searchNeedle = await (await fetch(base + '/?q=Needle')).text();
	assert(stripMarks(searchNeedle).includes('Search Needle Story'));
	assert(searchNeedle.includes('Body number 0'), 'search result should show the matching body excerpt');
	assert(searchNeedle.includes('<mark>Needle</mark>'), 'FTS title should highlight matched term');
	assert(!searchNeedle.includes('Safe Title'));
	let searchEncoded = await (await fetch(base + '/?q=Search%20Needle')).text();
	assert(stripMarks(searchEncoded).includes('Search Needle Story'));
	let searchBody = await (await fetch(base + '/?q=world')).text();
	assert(searchBody.includes('Safe Title'));
	assert(searchBody.includes('<mark>world</mark>'), 'FTS body snippet should highlight matched term');
	let searchTag = await (await fetch(base + '/?q=strong')).text();
	assert(!searchTag.includes('Safe Title'), 'HTML markup must not be indexed by FTS');
	let searchPunct = await fetch(base + '/?q=%22%22%2B%2B');
	assert.equal(searchPunct.status, 200, 'punctuation-only search must not error');
	let searchNone = await (await fetch(base + '/?q=zzzznotfound')).text();
	assert(searchNone.includes('No matching stories.'));
	let combined = await (await fetch(base + '/?tag=security&q=Safe')).text();
	assert(stripMarks(combined).includes('Safe Title'));
	let authorFilter = await (await fetch(base + '/?author=ada')).text();
	assert(authorFilter.includes('Search Needle Story'));
	let authorPage2 = await (await fetch(base + '/?author=ada&page=2')).text();
	assert(authorPage2.includes('Safe Title'));
	let sortPopular = await (await fetch(base + '/?sort=popular')).text();
	assert(sortPopular.includes('Popular stories'));

	// ---- Roles, admin pages, comment moderation ----
	let adminHome = await fetch(base + '/workspace/overview', { headers: { Cookie: ada }, redirect: 'manual' });
	assert.equal(adminHome.status, 200);
	assert((await adminHome.text()).includes('Workspace'));
	let bobAdmin = await fetch(base + '/workspace/overview', { headers: { Cookie: bob }, redirect: 'manual' });
	assert.equal(bobAdmin.status, 303);
	assert.equal(bobAdmin.headers.get('location'), '/workspace/stories');
	let bobWorkspace = await fetch(base + '/workspace/stories', { headers: { Cookie: bob } });
	assert.equal(bobWorkspace.status, 200);
	const bobWorkspaceHtml = await bobWorkspace.text();
	assert(bobWorkspaceHtml.includes('Stories'), 'author workspace should show Stories');
	assert(bobWorkspaceHtml.includes('href="/workspace/media"'), 'author workspace should show Media');
	let bobStoriesAllowed = await fetch(base + '/workspace/stories', { headers: { Cookie: bob } });
	assert.equal(bobStoriesAllowed.status, 200, 'author can manage own stories on unified stories page');
	let bobOverviewForbidden = await fetch(base + '/workspace/overview', { headers: { Cookie: bob }, redirect: 'manual' });
	assert.equal(bobOverviewForbidden.status, 303);
	assert.equal(bobOverviewForbidden.headers.get('location'), '/workspace/stories');
	let oldAdminUsers = await fetch(base + '/workspace/users', { headers: { Cookie: ada }, redirect: 'manual' });
	assert.equal(oldAdminUsers.status, 404, 'legacy /workspace/users route should be removed');
	for (const deadPath of ['/admin', '/me', '/media', '/settings', '/write', '/notifications', '/bookmarks']) {
		const deadRes = await fetch(base + deadPath, { headers: { Cookie: ada }, redirect: 'manual' });
		assert.equal(deadRes.status, 404, `old route ${deadPath} should be removed in favor of /workspace`);
	}
	const wsRoot = await fetch(base + '/workspace', { headers: { Cookie: ada }, redirect: 'manual' });
	assert.equal(wsRoot.status, 303);
	assert.equal(wsRoot.headers.get('location'), '/workspace/stories');
	let adminUsers = await (await fetch(base + '/workspace/settings/collaboration', { headers: { Cookie: ada } })).text();
	assert(adminUsers.includes('bob'));
	assert(adminUsers.includes('What each role can do'), 'staff page should explain role permissions');
	assert(adminUsers.includes('user-sheet-'), 'staff rows should open a staff detail Sheet');
	assert(adminUsers.includes('Full access.'), 'staff Sheet should describe an admin role');
	assert(adminUsers.includes('Role &amp; access'), 'staff Sheet should include role section');
	let bobUsers = await fetch(base + '/workspace/settings/collaboration', { headers: { Cookie: bob }, redirect: 'manual' });
	assert.equal(bobUsers.status, 303);
	assert.equal(bobUsers.headers.get('location'), '/workspace/stories');
	let adminStories = await fetch(base + '/workspace/stories', { headers: { Cookie: ada }, redirect: 'manual' });
	assert.equal(adminStories.status, 200);
	assert((await adminStories.text()).includes('Safe Title'));
	const adminPublished = await (await fetch(base + '/workspace/stories?status=published', { headers: { Cookie: ada } })).text();
	assert(adminPublished.includes('Safe Title'), 'published status filter should include published stories');
	const adminMultiStatus = await (await fetch(base + '/workspace/stories?status=published,draft', { headers: { Cookie: ada } })).text();
	assert(adminMultiStatus.includes('Safe Title'), 'multi-status filter should include published stories');
	assert(adminMultiStatus.includes('Drafts, Published'), 'multi-status filter should render the combined status label');
	const adminDraft = await (await fetch(base + '/workspace/stories?status=draft', { headers: { Cookie: ada } })).text();
	assert(!adminDraft.includes('Safe Title'), 'draft status filter should exclude published stories');
	const adminInvalid = await (await fetch(base + '/workspace/stories?status=bogus', { headers: { Cookie: ada } })).text();
	assert(adminInvalid.includes('Safe Title'), 'invalid status filter should fall back to all stories');
	const adminSearchQ = await (await fetch(base + '/workspace/stories?q=Safe', { headers: { Cookie: ada } })).text();
	assert(adminSearchQ.includes('Safe Title'), 'search filter should match title');
	assert(adminSearchQ.includes('Search:'), 'active search filter chip should render');
	assert(adminSearchQ.includes('admin-filter-chip'), 'filter chip class should render');
	const adminSearchNone = await (await fetch(base + '/workspace/stories?q=zzznomatch', { headers: { Cookie: ada } })).text();
	assert(!adminSearchNone.includes('Safe Title'), 'search filter should exclude non-matching stories');
	assert(adminSearchNone.includes('No stories match these filters.'));
	const adminAuthorMatch = await (await fetch(base + '/workspace/stories?author=ada', { headers: { Cookie: ada } })).text();
	assert(adminAuthorMatch.includes('Safe Title'), 'author filter should match author username');
	const adminAuthorMiss = await (await fetch(base + '/workspace/stories?author=bob', { headers: { Cookie: ada } })).text();
	assert(!adminAuthorMiss.includes('Safe Title'), 'author filter should exclude other authors');
	const adminTagMatch = await (await fetch(base + '/workspace/stories?tag=writing', { headers: { Cookie: ada } })).text();
	assert(adminTagMatch.includes('Safe Title'), 'tag filter should match normalized tag slug');
	const adminTagMiss = await (await fetch(base + '/workspace/stories?tag=zzznope', { headers: { Cookie: ada } })).text();
	assert(!adminTagMiss.includes('Safe Title'), 'tag filter should exclude stories without the tag');
	const adminTitleSort = await (await fetch(base + '/workspace/stories?sort=title', { headers: { Cookie: ada } })).text();
	assert(adminTitleSort.includes('Safe Title'));
	assert(adminTitleSort.includes('Title A–Z'), 'sort filter should show selected sort label');
	assert(adminTitleSort.includes('Sort:') && adminTitleSort.includes('admin-filter-chip'), 'sort filter should render an active chip');
	assert(adminTitleSort.includes('admin-filter-clear'), 'sort-only filter should offer Clear');
	const adminFilteredHref = await (await fetch(base + '/workspace/stories?status=published&q=Safe&author=ada&tag=writing&sort=title', { headers: { Cookie: ada } })).text();
	assert(adminFilteredHref.includes('Safe Title'), 'combined filters should keep matching story');
	let bulkEmpty = await postForm('/workspace/stories', { story_ids: '', intent: 'bulk_approve' }, ada);
	assert.equal(bulkEmpty.status, 400);
	assert.match(bulkEmpty.text, /Select at least one story/);
	let bulkAssign = await postForm('/workspace/stories', { story_ids: String(storyId), intent: 'bulk_assign_me' }, ada);
	assert.equal(bulkAssign.status, 303);
	assert.equal(bulkAssign.res.headers.get('location'), '/workspace/stories?bulk=done&count=1');
	const adminBulkDone = await (await fetch(base + '/workspace/stories?bulk=done&count=1', { headers: { Cookie: ada } })).text();
	assert(adminBulkDone.includes('Updated 1 selected story.'));
	let bulkInvalid = await postForm('/workspace/stories', { story_ids: '999999', intent: 'bulk_approve' }, ada);
	assert.equal(bulkInvalid.status, 400);
	assert.match(bulkInvalid.text, /Story not found/);
	let bulkUnassign = await postForm(`/workspace/story/${storyId}/team`, { story_id: String(storyId), intent: 'unassign_editor' }, ada);
	assert.equal(bulkUnassign.status, 303);
	let singleStoryReturn = await postForm('/workspace/stories', { story_id: String(storyId), intent: 'assign_me', return_href: '/workspace/stories?status=published&q=Safe' }, ada);
	assert.equal(singleStoryReturn.status, 303);
	assert.equal(singleStoryReturn.res.headers.get('location'), '/workspace/stories?status=published&q=Safe&updated=1', 'single story actions should preserve filters');
	const singleStoryReturnPage = await (await fetch(base + '/workspace/stories?status=published&q=Safe&updated=1', { headers: { Cookie: ada } })).text();
	assert(singleStoryReturnPage.includes('Story updated.'));
	let bulkStoryReturn = await postForm('/workspace/stories', { story_ids: String(storyId), intent: 'bulk_assign_me', return_href: '/workspace/stories?status=published&q=Safe' }, ada);
	assert.equal(bulkStoryReturn.status, 303);
	assert.equal(bulkStoryReturn.res.headers.get('location'), '/workspace/stories?status=published&q=Safe&bulk=done&count=1', 'bulk story actions should preserve filters');
	await postForm(`/workspace/story/${storyId}/team`, { story_id: String(storyId), intent: 'unassign_editor' }, ada);
	let saveViewEmpty = await postForm('/workspace/stories', { intent: 'save_view', view_name: '   ', view_href: '/workspace/stories?status=published' }, ada);
	assert.equal(saveViewEmpty.status, 400);
	assert.match(saveViewEmpty.text, /Name the view first/);
	let saveViewBadHref = await postForm('/workspace/stories', { intent: 'save_view', view_name: 'Bad', view_href: '/elsewhere' }, ada);
	assert.equal(saveViewBadHref.status, 400);
	assert.match(saveViewBadHref.text, /Invalid view link/);
	let saveView = await postForm('/workspace/stories', { intent: 'save_view', view_name: 'Published Writing', view_href: '/workspace/stories?status=published&tag=writing' }, ada);
	assert.equal(saveView.status, 303);
	assert.equal(saveView.res.headers.get('location'), '/workspace/stories?status=published&tag=writing&view_saved=1');
	const savedViewPage = await (await fetch(base + '/workspace/stories?status=published&tag=writing&view_saved=1', { headers: { Cookie: ada } })).text();
	assert(savedViewPage.includes('Published Writing'), 'saved view link should render');
	assert(savedViewPage.includes('Filter view saved.'), 'saved view flash should render');
	assert(savedViewPage.includes('Safe Title'), 'saved view filters should apply');
	const savedViewIdMatch = /name="view_id" value="(\d+)"/.exec(savedViewPage);
	assert(savedViewIdMatch, 'saved view id should render');
	let deleteView = await postForm('/workspace/stories', { intent: 'delete_view', view_id: savedViewIdMatch[1], return_href: '/workspace/stories?status=published' }, ada);
	assert.equal(deleteView.status, 303);
	assert.equal(deleteView.res.headers.get('location'), '/workspace/stories?status=published&view_deleted=1');
	const deletedViewPage = await (await fetch(base + '/workspace/stories?status=published&view_deleted=1', { headers: { Cookie: ada } })).text();
	assert(deletedViewPage.includes('Saved view removed.'));
	assert(!deletedViewPage.includes('Published Writing'), 'deleted saved view should disappear');

	// ---- Admin workspace settings hub ----
	const settingsHub = await fetch(base + '/workspace/settings', { headers: { Cookie: ada } });
	assert.equal(settingsHub.status, 200);
	const settingsHubHtml = await settingsHub.text();
	assert(settingsHubHtml.includes('Site basics'), 'settings hub should link site basics');
	assert(settingsHubHtml.includes('Staff &amp; roles'), 'settings hub should link collaboration');
	assert(settingsHubHtml.includes('Runtime &amp; storage'), 'settings hub should link advanced runtime');
	assert(settingsHubHtml.includes('admin-sidebar'), 'admin pages should render the workspace sidebar');
	assert(settingsHubHtml.includes('admin-settings-shell'), 'admin settings shell should render');
	const bobSettings = await fetch(base + '/workspace/settings/general', { headers: { Cookie: bob }, redirect: 'manual' });
	assert.equal(bobSettings.status, 303);
	assert.equal(bobSettings.headers.get('location'), '/workspace/stories');
	let generalGet = await (await fetch(base + '/workspace/settings/general', { headers: { Cookie: ada } })).text();
	assert(generalGet.includes('name="site_name"') && generalGet.includes('value="Muninn"'));
	assert(generalGet.includes('name="site_tagline"') && generalGet.includes('name="site_description"'));
	assert(generalGet.includes('name="comments_enabled"'), 'general settings should expose the comments toggle');
	assert(generalGet.includes('name="claps_enabled"'), 'general settings should expose the claps toggle');
	assert(generalGet.includes('name="prefetch_enabled"'), 'general settings should expose the link prefetch toggle');
	assert(generalGet.includes('name="registration_mode"'), 'general settings should expose registration modes');
	assert(generalGet.includes('data-andvari-select="1"'), 'registration mode should use the custom Select component');
	assert(/data-select-item="1"[^>]*data-value="open"[^>]*aria-selected="true"/.test(generalGet), 'open registration should be the default mode');
	assert(generalGet.includes('name="public_theme"'), 'general settings should expose public theme selection');
	assert(/data-select-item="1"[^>]*data-value="neobrutalism"[^>]*aria-selected="true"/.test(generalGet), 'neobrutalism theme should be the default');
	let badTheme = await postForm('/workspace/settings/general', { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', comments_enabled: '1', prefetch_enabled: '1', registration_mode: 'open', public_theme: 'bogus' }, ada);
	assert.equal(badTheme.status, 400);
	assert.match(badTheme.text, /valid public theme/);
	let saveSwiss = await postForm('/workspace/settings/general', { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', comments_enabled: '1', prefetch_enabled: '1', registration_mode: 'open', public_theme: 'swiss' }, ada);
	assert.equal(saveSwiss.status, 303);
	const swissHome = await (await fetch(base + '/')).text();
	assert(swissHome.includes('site theme-swiss'), 'public pages should use the Swiss theme class');
	assert(swissHome.includes('data-poster-profile="swiss"'), 'Swiss theme should select its poster profile');
	assert(!swissHome.includes('site theme-neobrutalism'), 'Swiss theme should replace the default neobrutalism class');
	const swissTag = await (await fetch(base + '/tag/writing')).text();
	assert(swissTag.includes('site theme-swiss'), 'topic pages should use the selected public theme');
	const swissLogin = await (await fetch(base + '/login')).text();
	assert(swissLogin.includes('site theme-swiss'), 'public auth pages should use the selected public theme');
	const swissWorkspace = await (await fetch(base + '/workspace', { headers: { Cookie: ada } })).text();
	assert(!swissWorkspace.includes('theme-swiss'), 'workspace pages should keep the neutral admin theme');
	const generalSwiss = await (await fetch(base + '/workspace/settings/general', { headers: { Cookie: ada } })).text();
	assert(/data-select-item="1"[^>]*data-value="swiss"[^>]*aria-selected="true"/.test(generalSwiss), 'saved Swiss theme should be selected');
	let saveNeobrutalism = await postForm('/workspace/settings/general', { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', comments_enabled: '1', prefetch_enabled: '1', registration_mode: 'open', public_theme: 'neobrutalism' }, ada);
	assert.equal(saveNeobrutalism.status, 303);
	const neobrutalismHome = await (await fetch(base + '/')).text();
	assert(neobrutalismHome.includes('site theme-neobrutalism'), 'switching back should restore neobrutalism theme');
	let saveMarathon = await postForm('/workspace/settings/general', { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', comments_enabled: '1', prefetch_enabled: '1', registration_mode: 'open', public_theme: 'marathon' }, ada);
	assert.equal(saveMarathon.status, 303);
	const marathonHome = await (await fetch(base + '/')).text();
	assert(marathonHome.includes('site theme-marathon'), 'marathon theme should still be selectable');
	let advancedGet = await (await fetch(base + '/workspace/settings/advanced', { headers: { Cookie: ada } })).text();
	assert(advancedGet.includes('Runtime &amp; storage'));
	assert(advancedGet.includes('filesystem'));
	assert(advancedGet.includes('/healthz'));
	const prefetchOnHome = await (await fetch(base + '/')).text();
	assert(prefetchOnHome.includes('data-huginn-prefetch="on"'), 'link prefetch should default on');
	let saveSite = await postForm('/workspace/settings/general', { site_name: 'Muninn Settings', base_url: 'https://settings.example/', site_tagline: 'Thoughtful ideas', site_description: 'A test publication description.', comments_enabled: '1', prefetch_enabled: '1', registration_mode: 'invite' }, ada);
	assert.equal(saveSite.status, 303);
	assert.equal(saveSite.res.headers.get('location'), '/workspace/settings/general?saved=1');
	// Invite-only registration: email invitations with single-use hashed tokens and local outbox fallback.
	const inviteRegHtml = await (await fetch(base + '/register')).text();
	assert(inviteRegHtml.includes('invitation link is required'), 'invite-only register page should require an invitation link');
	assert(!inviteRegHtml.includes('name="invite_code"'), 'legacy manual invite code input should be gone');
	const inviteLoginHtml = visibleHtml(await (await fetch(base + '/login')).text());
	assert(inviteLoginHtml.includes('href="/register"'), 'invite mode login should keep a signup link');
	assert(inviteLoginHtml.includes('Create an account with an invite'), 'invite mode login should mention the invite requirement');
	const inviteHomeHtml = visibleHtml(await (await fetch(base + '/')).text());
	assert(inviteHomeHtml.includes('Join with invite'), 'invite mode header/sidebar CTA should mention the invite');
	let regNoInvite = await postForm('/register', { username: 'invitee', display_name: 'Invitee', password: 'secret12' });
	assert.equal(regNoInvite.status, 400);
	assert.match(regNoInvite.text, /Invite link is required/i);
	let bobInvite = await postForm('/workspace/settings/collaboration', { intent: 'create_invite', email: 'nope@example.com', note: 'Nope' }, bob);
	assert.equal(bobInvite.status, 303);
	assert.equal(bobInvite.res.headers.get('location'), '/workspace/stories');
	const collabInvites = await (await fetch(base + '/workspace/settings/collaboration', { headers: { Cookie: ada } })).text();
	assert(collabInvites.includes('Invites &amp; registration'), 'collaboration page should include invite management');
	assert(collabInvites.includes('Send invite'), 'collaboration page should expose email invite creation');
	assert(collabInvites.includes('Email delivery'), 'collaboration page should include email delivery settings');
	assert(collabInvites.includes('name="email"') && collabInvites.includes('data-andvari-input-group="1"'), 'invite creation should use the email InputGroup');
	let badInviteEmail = await postForm('/workspace/settings/collaboration', { intent: 'create_invite', email: 'not-an-email', note: 'Bad' }, ada);
	assert.equal(badInviteEmail.status, 400);
	assert.match(badInviteEmail.text, /valid email/);
	let createInv = await postForm('/workspace/settings/collaboration', { intent: 'create_invite', email: 'invitee@example.com', note: 'For invitee' }, ada);
	assert.equal(createInv.status, 303);
	assert.equal(createInv.res.headers.get('location'), '/workspace/settings/collaboration?invite_created=1');
	const collabAfterCreate = await (await fetch(base + '/workspace/settings/collaboration?invite_created=1', { headers: { Cookie: ada } })).text();
	assert(collabAfterCreate.includes('Invitation sent.'), 'created invite should show email flash');
	assert(collabAfterCreate.includes('invitee@example.com'), 'invite row should show invited email');
	assert(collabAfterCreate.includes('>Sent<'), 'local outbox should mark invitation sent');
	const inviteLink = /class="invite-link"[^>]*value="([^"]+)"/.exec(collabAfterCreate)?.[1];
	assert(inviteLink && inviteLink.startsWith('https://settings.example/register?invite='), 'invite link should use saved base URL');
	const inviteToken = inviteTokenFromLink(inviteLink);
	const outboxRow = queryDb("SELECT to_email || '|' || status || '|' || body || '|' || invite_url FROM email_outbox ORDER BY id DESC LIMIT 1");
	assert(outboxRow.startsWith('invitee@example.com|sent|'), 'local outbox should record the sent invite email: ' + outboxRow.slice(0, 80));
	assert(outboxRow.includes(inviteLink), 'outbox body should contain invite link');
	assert(outboxRow.includes('invite'), 'outbox body should explain invitation');
	const inviteDb = queryDb("SELECT token_hash || '|' || email || '|' || expires_at || '|' || send_status FROM invites WHERE email = 'invitee@example.com' ORDER BY id DESC LIMIT 1").split('|');
	assert(inviteDb[0].length === 64 && /^[0-9a-f]+$/.test(inviteDb[0]), 'invite should store a 64-hex token hash');
	assert.notEqual(inviteDb[0], inviteToken, 'invite token should be hashed, not stored raw');
	assert.equal(inviteDb[1], 'invitee@example.com');
	assert(Number(inviteDb[2]) > 0, 'invite should have an expiry timestamp');
	assert.equal(inviteDb[3], 'sent');
	const registerInviteHtml = await (await fetch(base + '/register?invite=' + inviteToken)).text();
	assert(registerInviteHtml.includes('name="invite"') && registerInviteHtml.includes('value="' + inviteToken + '"'), 'invite registration form should carry the hidden token');
	assert(registerInviteHtml.includes('Invitation for') && registerInviteHtml.includes('invitee@example.com'), 'invite registration page should show invited email');
	assert(!registerInviteHtml.includes('name="invite_code"'), 'invite registration should not ask for a manual code');
	let regInvite = await postForm('/register', { username: 'invitee', display_name: 'Invitee', password: 'secret12', invite: inviteToken });
	assert.equal(regInvite.status, 303);
	assert.equal(regInvite.res.headers.get('location'), '/workspace/write');
	assert(regInvite.cookie, 'invite registration should sign in');
	assert.equal(queryDb("SELECT email || '|' || email_verified FROM users WHERE username = 'invitee'"), 'invitee@example.com|1', 'invite registration should attach and verify the invited email');
	const collabUsed = await (await fetch(base + '/workspace/settings/collaboration', { headers: { Cookie: ada } })).text();
	assert(collabUsed.includes('Used by Invitee'), 'invite should show who used it');
	let regReuse = await postForm('/register', { username: 'invitee2', display_name: 'Invitee Two', password: 'secret12', invite: inviteToken });
	assert.equal(regReuse.status, 400);
	assert.match(regReuse.text, /invalid, used, or revoked/);

	// Resend rotates the token and cancels the old outbox job.
	let createResend = await postForm('/workspace/settings/collaboration', { intent: 'create_invite', email: 'resend@example.com', note: 'Resend me' }, ada);
	assert.equal(createResend.status, 303);
	const resendTokenOld = inviteTokenFromLink(queryDb("SELECT invite_url FROM email_outbox WHERE to_email = 'resend@example.com' ORDER BY id DESC LIMIT 1"));
	const resendId = queryDb("SELECT id FROM invites WHERE email = 'resend@example.com' ORDER BY id DESC LIMIT 1");
	let resendAction = await postForm('/workspace/settings/collaboration', { intent: 'resend_invite', invite_id: resendId }, ada);
	assert.equal(resendAction.status, 303);
	assert.equal(resendAction.res.headers.get('location'), '/workspace/settings/collaboration?invite_resent=1');
	const collabResent = await (await fetch(base + '/workspace/settings/collaboration?invite_resent=1', { headers: { Cookie: ada } })).text();
	assert(collabResent.includes('Invitation resent with a fresh single-use link.'), 'resend should show flash');
	const resendLinkNew = new RegExp('resend@example\\.com[\\s\\S]{0,1200}?class="invite-link"[^>]*value="([^"]+)"').exec(collabResent)?.[1];
	const resendTokenNew = inviteTokenFromLink(resendLinkNew);
	assert.notEqual(resendTokenNew, resendTokenOld, 'resend should rotate token');
	const oldResendPage = await (await fetch(base + '/register?invite=' + resendTokenOld)).text();
	assert(oldResendPage.includes('invalid, used, or revoked'), 'old token should be invalid after resend');
	const resendOutboxStatus = queryDb("SELECT status FROM email_outbox WHERE to_email = 'resend@example.com' ORDER BY id DESC LIMIT 1");
	assert.equal(resendOutboxStatus, 'sent');
	const resendQueuedCount = queryDb("SELECT COUNT(*) FROM email_outbox WHERE to_email = 'resend@example.com' AND status IN ('queued','failed')");
	assert.equal(resendQueuedCount, '0');
	let regResend = await postForm('/register', { username: 'resendee', display_name: 'Resendee', password: 'secret12', invite: resendTokenNew });
	assert.equal(regResend.status, 303);
	assert(regResend.cookie, 'fresh resend token should register');

	// Expired invitations are rejected distinctly.
	let createExpired = await postForm('/workspace/settings/collaboration', { intent: 'create_invite', email: 'expired@example.com', note: 'Expired' }, ada);
	assert.equal(createExpired.status, 303);
	const expiredToken = inviteTokenFromLink(queryDb("SELECT invite_url FROM email_outbox WHERE to_email = 'expired@example.com' ORDER BY id DESC LIMIT 1"));
	queryDb("UPDATE invites SET expires_at = 1 WHERE email = 'expired@example.com'");
	const expiredPage = await (await fetch(base + '/register?invite=' + expiredToken)).text();
	assert(expiredPage.includes('This invitation has expired.'), 'expired invite page should explain expiry');
	let regExpired = await postForm('/register', { username: 'expireduser', display_name: 'Expired', password: 'secret12', invite: expiredToken });
	assert.equal(regExpired.status, 400);
	assert.match(regExpired.text, /expired/);

	// Revoke cancels queued mail and invalidates the token.
	let createInv2 = await postForm('/workspace/settings/collaboration', { intent: 'create_invite', email: 'revokeme@example.com', note: 'Revokeme' }, ada);
	assert.equal(createInv2.status, 303);
	const revokeToken = inviteTokenFromLink(queryDb("SELECT invite_url FROM email_outbox WHERE to_email = 'revokeme@example.com' ORDER BY id DESC LIMIT 1"));
	const revokeId = queryDb("SELECT id FROM invites WHERE email = 'revokeme@example.com' ORDER BY id DESC LIMIT 1");
	let revokeInv = await postForm('/workspace/settings/collaboration', { intent: 'revoke_invite', invite_id: revokeId }, ada);
	assert.equal(revokeInv.status, 303);
	assert.equal(revokeInv.res.headers.get('location'), '/workspace/settings/collaboration?invite_revoked=1');
	const collabRevoked = await (await fetch(base + '/workspace/settings/collaboration?invite_revoked=1', { headers: { Cookie: ada } })).text();
	assert(collabRevoked.includes('Invite revoked.'));
	assert(collabRevoked.includes('Revoked'));
	let regRevoked = await postForm('/register', { username: 'invitee3', display_name: 'Invitee Three', password: 'secret12', invite: revokeToken });
	assert.equal(regRevoked.status, 400);
	assert.match(regRevoked.text, /invalid, used, or revoked/);

	// Email delivery settings persist to muninn.toml and validate input; empty host restores local outbox mode.
	let badEmailSettings = await postForm('/workspace/settings/collaboration', { intent: 'update_email_settings', smtp_host: 'smtp.test.local', smtp_port: '99999', smtp_user: 'mailer', smtp_password: 'secret', smtp_from: 'invites@example.com', smtp_tls: 'starttls' }, ada);
	assert.equal(badEmailSettings.status, 400);
	assert.match(badEmailSettings.text, /SMTP port must be between 1 and 65535/);
	let saveEmailSettings = await postForm('/workspace/settings/collaboration', { intent: 'update_email_settings', smtp_host: 'smtp.test.local', smtp_port: '2525', smtp_user: 'mailer', smtp_password: 'secret', smtp_from: 'invites@example.com', smtp_tls: 'starttls' }, ada);
	assert.equal(saveEmailSettings.status, 303);
	assert.equal(saveEmailSettings.res.headers.get('location'), '/workspace/settings/collaboration?email_saved=1');
	const collabEmailSaved = await (await fetch(base + '/workspace/settings/collaboration?email_saved=1', { headers: { Cookie: ada } })).text();
	assert(collabEmailSaved.includes('Email settings saved.'));
	assert(collabEmailSaved.includes('smtp.test.local') && collabEmailSaved.includes('invites@example.com'));
	assert.equal(queryDb("SELECT value FROM settings WHERE key = 'smtp_host'"), 'smtp.test.local', 'SMTP host should persist in DB settings');
	assert.equal(queryDb("SELECT value FROM settings WHERE key = 'smtp_port'"), '2525', 'SMTP port should persist in DB settings');
	const cfgText = fs.readFileSync(path.join(tmp, 'muninn.toml'), 'utf8');
	assert(!cfgText.includes('smtp_host'), 'runtime settings should not be written to muninn.toml');
	const advancedEmail = await (await fetch(base + '/workspace/settings/advanced', { headers: { Cookie: ada } })).text();
	assert(advancedEmail.includes('smtp.test.local:2525'), 'advanced settings should show SMTP summary');
	let clearEmailSettings = await postForm('/workspace/settings/collaboration', { intent: 'update_email_settings', smtp_host: '', smtp_port: '587', smtp_user: '', smtp_password: '', smtp_from: '', smtp_tls: 'starttls' }, ada);
	assert.equal(clearEmailSettings.status, 303);
	const collabEmailCleared = await (await fetch(base + '/workspace/settings/collaboration?email_saved=1', { headers: { Cookie: ada } })).text();
	assert(collabEmailCleared.includes('Local outbox'), 'clearing SMTP host should restore local outbox mode');

	let sawInvite429 = false;
	for (let i = 0; i < 12; i++) {
		const r = await postForm('/register', { username: `inv_brute_${i}`, display_name: 'Invite Brute', password: 'secret12', invite: `badinvite_${i}` });
		if (r.status === 429) {
			sawInvite429 = true;
			assert.match(r.text, /Too many invite attempts/);
			break;
		}
		assert.equal(r.status, 400);
	}
	assert(sawInvite429, 'repeated invalid invite tokens should be rate limited');
	// Closed registration hides the form and rejects accounts.
	let closeReg = await postForm('/workspace/settings/general', { site_name: 'Muninn Settings', base_url: 'https://settings.example/', site_tagline: 'Thoughtful ideas', site_description: 'A test publication description.', comments_enabled: '1', prefetch_enabled: '1', registration_mode: 'closed' }, ada);
	assert.equal(closeReg.status, 303);
	const closedRegHtml = await (await fetch(base + '/register')).text();
	assert(closedRegHtml.includes('Registration is closed'), 'closed mode should explain registration is closed');
	assert(!closedRegHtml.match(/<form[^>]*class="auth-form"[^>]*style="display:\s*none/), 'closed mode should hide the registration form visually');
	const closedLoginHtml = visibleHtml(await (await fetch(base + '/login')).text());
	assert(!closedLoginHtml.includes('href="/register"'), 'closed mode should hide the login signup link');
	assert(closedLoginHtml.includes('Registration is currently closed.'), 'closed mode login should explain registration is closed');
	const closedHomeHtml = visibleHtml(await (await fetch(base + '/')).text());
	assert(!closedHomeHtml.includes('href="/register"'), 'closed mode should hide home signup links');
	assert(!closedHomeHtml.includes('Welcome to Muninn'), 'closed mode home should not show the invite welcome sidebar');
	const closedCollab = await (await fetch(base + '/workspace/settings/collaboration', { headers: { Cookie: ada } })).text();
	assert(!/<form[^>]*class="invite-create-form"/.test(closedCollab) && !closedCollab.includes('Send invite'), 'closed registration should hide invite creation controls');
	assert(!closedCollab.includes('Invites &amp; registration'), 'closed registration should hide invite management panel');
	assert(closedCollab.includes('Email delivery'), 'email delivery settings should remain available when registration is closed');
	let regClosed = await postForm('/register', { username: 'closedprobe', display_name: 'Closed', password: 'secret12' });
	assert.equal(regClosed.status, 400);
	assert.match(regClosed.text, /Registration is currently closed/);
	let invalidMode = await postForm('/workspace/settings/general', { site_name: 'Muninn Settings', base_url: '', site_tagline: '', site_description: '', comments_enabled: '1', registration_mode: 'bogus' }, ada);
	assert.equal(invalidMode.status, 400);
	assert.match(invalidMode.text, /valid registration mode/);
	const homeAfterSettings = await (await fetch(base + '/')).text();
	assert(homeAfterSettings.includes('Muninn Settings'), 'site name update should apply across pages');
	assert(homeAfterSettings.includes('Thoughtful ideas'), 'site tagline should appear in footer');
	assert(homeAfterSettings.includes('A test publication description.'), 'site description should appear in hero');
	generalGet = await (await fetch(base + '/workspace/settings/general?saved=1', { headers: { Cookie: ada } })).text();
	assert(generalGet.includes('Site settings saved'));
	assert(generalGet.includes('value="Muninn Settings"'));
	assert(generalGet.includes('value="https://settings.example"'), 'base URL should be saved without trailing slash');
	assert(generalGet.includes('value="Thoughtful ideas"'));
	assert(generalGet.includes('A test publication description.'));
	let saveTaglineLong = await postForm('/workspace/settings/general', { site_name: 'Muninn Settings', base_url: '', site_tagline: 'x'.repeat(121), site_description: '' }, ada);
	assert.equal(saveTaglineLong.status, 400);
	assert.match(saveTaglineLong.text, /Site tagline is too long/);
	let saveSiteEmpty = await postForm('/workspace/settings/general', { site_name: '', base_url: '' }, ada);
	assert.equal(saveSiteEmpty.status, 400);
	assert.match(saveSiteEmpty.text, /Site name is required/);
	let saveSiteBadUrl = await postForm('/workspace/settings/general', { site_name: 'Muninn Settings', base_url: 'ftp://bad' }, ada);
	assert.equal(saveSiteBadUrl.status, 400);
	assert.match(saveSiteBadUrl.text, /Base URL must start with http/);
	let restoreSite = await postForm('/workspace/settings/general', { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', comments_enabled: '1', prefetch_enabled: '1', registration_mode: 'open' }, ada);
	assert.equal(restoreSite.status, 303);
	const restoredLoginHtml = visibleHtml(await (await fetch(base + '/login')).text());
	assert(restoredLoginHtml.includes('Create an account'), 'open mode login should restore the plain signup link');
	const restoredHomeHtml = visibleHtml(await (await fetch(base + '/')).text());
	assert(restoredHomeHtml.includes('href="/register"') && restoredHomeHtml.includes('Get started'), 'open mode home should restore signup links');
	const auditAfterSettings = await (await fetch(base + '/workspace/audit', { headers: { Cookie: ada } })).text();
	assert(auditAfterSettings.includes('updated site settings'), 'settings change should be audited');

	// ---- Editor presence + soft editing lease (HTML fragments) ----
	const presencePost = async (cookie, fields, path = '/fragments/presence') => postForm(path, fields, cookie, { 'X-Huginn-Fragment': '1' });
	let presenceLegacy = await postForm('/api/presence', { story_id: String(storyId), tab_id: 'legacy', editing: '1' }, ada);
	assert.equal(presenceLegacy.status, 404, 'legacy JSON presence endpoint should be removed');
	let presenceAnon = await presencePost(null, { story_id: String(storyId), tab_id: 'anon', editing: '1' });
	assert.equal(presenceAnon.status, 401);
	let presenceBadStory = await presencePost(ada, { story_id: '999999', tab_id: 'x', editing: '1' });
	assert.equal(presenceBadStory.status, 404);
	let pAda1 = await presencePost(ada, { story_id: String(storyId), tab_id: 'tab-ada', editing: '1', wants_lease: '1' });
	assert.equal(pAda1.status, 200);
	assert(pAda1.text.includes('<huginn-island'), 'presence should return an island HTML fragment');
	assert.equal(htmlAttr(pAda1.text, 'data-lease-mine'), '1');
	assert.equal(htmlAttr(pAda1.text, 'data-lease-user'), 'ada');
	assert.equal(htmlAttr(pAda1.text, 'data-lease-tab'), 'tab-ada');
	assert.equal(htmlAttr(pAda1.text, 'data-own-editing-tabs'), '1');
	assert(!pAda1.text.includes('data-presence-user="ada"'), 'presence should exclude the current user');
	let pBob1 = await presencePost(bob, { story_id: String(storyId), tab_id: 'tab-bob', editing: '1', wants_lease: '1' });
	assert.equal(pBob1.status, 200);
	assert.equal(htmlAttr(pBob1.text, 'data-lease-mine'), '0');
	assert.equal(htmlAttr(pBob1.text, 'data-lease-user'), 'ada');
	assert(pBob1.text.includes('data-presence-user="ada"'), 'Bob should see Ada present');
	assert(pBob1.text.includes('is editing this story'), 'Bob should see Ada editing');
	assert(!pBob1.text.includes('data-presence-user="bob"'), 'current user should be excluded from active list');
	let pAda2 = await presencePost(ada, { story_id: String(storyId), tab_id: 'tab-ada', editing: '1', wants_lease: '1' });
	assert.equal(pAda2.status, 200);
	assert(pAda2.text.includes('data-presence-user="bob"'), 'Ada should see Bob present');
	assert.equal(htmlAttr(pAda2.text, 'data-lease-mine'), '1');
	assert.equal(htmlAttr(pAda2.text, 'data-own-editing-tabs'), '1');
	let pAdaOther = await presencePost(ada, { story_id: String(storyId), tab_id: 'tab-ada-2', editing: '1', wants_lease: '1' });
	assert.equal(htmlAttr(pAdaOther.text, 'data-own-editing-tabs'), '2', 'second own editor tab should be counted');
	assert.equal(htmlAttr(pAdaOther.text, 'data-lease-mine'), '1');
	assert.equal(htmlAttr(pAdaOther.text, 'data-lease-tab'), 'tab-ada', 'lease should stay on the original tab');
	assert(pAdaOther.text.includes('Also open in 1 other tab'), 'multi-tab hint should render');
	let pAdaOtherTake = await presencePost(ada, { story_id: String(storyId), tab_id: 'tab-ada-2', editing: '1', wants_lease: '1', takeover: '1' });
	assert.equal(htmlAttr(pAdaOtherTake.text, 'data-lease-tab'), 'tab-ada-2', 'same-user tab takeover should move the lease');
	let pAdaOtherLeave = await presencePost(ada, { story_id: String(storyId), tab_id: 'tab-ada-2', leave: '1' });
	assert.equal(pAdaOtherLeave.status, 200);
	let pAdaReclaim = await presencePost(ada, { story_id: String(storyId), tab_id: 'tab-ada', editing: '1', wants_lease: '1' });
	assert.equal(htmlAttr(pAdaReclaim.text, 'data-lease-mine'), '1');
	assert.equal(htmlAttr(pAdaReclaim.text, 'data-lease-tab'), 'tab-ada', 'original tab should reclaim the lease');
	let pBobTake = await presencePost(bob, { story_id: String(storyId), tab_id: 'tab-bob', editing: '1', wants_lease: '1', takeover: '1' });
	assert.equal(htmlAttr(pBobTake.text, 'data-lease-mine'), '1');
	assert.equal(htmlAttr(pBobTake.text, 'data-lease-user'), 'bob', 'Take over should hand Bob the lease');
	assert.equal(htmlAttr(pBobTake.text, 'data-lease-tab'), 'tab-bob');
	let pAda3 = await presencePost(ada, { story_id: String(storyId), tab_id: 'tab-ada', editing: '1', wants_lease: '1' });
	assert.equal(htmlAttr(pAda3.text, 'data-lease-mine'), '0');
	assert.equal(htmlAttr(pAda3.text, 'data-lease-user'), 'bob');
	assert(pAda3.text.includes('data-presence-user="bob"'));
	let pListAda = await presencePost(ada, { resources: String(storyId), tab_id: 'tab-list' }, '/fragments/presence_list');
	assert.equal(pListAda.status, 200);
	assert(pListAda.text.includes('data-presence-fragment="1"'), 'list presence should return a fragment wrapper');
	assert(pListAda.text.includes('data-presence-for="' + storyId + '"'), 'list presence should include the requested story');
	assert(pListAda.text.includes('data-presence-user="bob"'), 'list presence should include the editing peer');
	assert(!pListAda.text.includes('data-presence-user="ada"'), 'list presence should exclude the current user');
	let pListLeave = await presencePost(ada, { resources: String(storyId), tab_id: 'tab-list', leave: '1' }, '/fragments/presence_list');
	assert.equal(pListLeave.status, 200);
	let conflictAuto = await postForm('/api/autosave', { id: String(storyId), title: 'Safe Title', subtitle: 'A safe short dek', tags: 'Security', body: '<p>conflict attempt</p>', cover_image: '' }, ada);
	assert.equal(conflictAuto.status, 409, 'autosave should be rejected while another editor holds the lease');
	assert.match(conflictAuto.text, /"conflict":true/);
	assert.match(conflictAuto.text, /Bob is editing this story/);
	let pBobLeave = await presencePost(bob, { story_id: String(storyId), tab_id: 'tab-bob', leave: '1' });
	assert.equal(pBobLeave.status, 200);
	let pAda4 = await presencePost(ada, { story_id: String(storyId), tab_id: 'tab-ada', editing: '1', wants_lease: '1' });
	assert(!pAda4.text.includes('data-presence-user="bob"'), 'Bob should disappear after leaving');
	assert.equal(htmlAttr(pAda4.text, 'data-lease-mine'), '1', 'Ada should reclaim the released lease');
	let pAdaLeave = await presencePost(ada, { story_id: String(storyId), tab_id: 'tab-ada', leave: '1' });
	assert.equal(pAdaLeave.status, 200, 'Ada should release the lease after leaving');
	let presenceLimited = null;
	for (let i = 0; i < 150; i++) {
		const r = await presencePost(ada, { story_id: String(storyId), tab_id: 'rate-' + i, leave: '1' });
		if (r.status === 429) { presenceLimited = r; break; }
	}
	assert(presenceLimited, 'presence polling should rate limit after too many requests');
	const retryAfter = presenceLimited.res.headers.get('retry-after');
	assert(retryAfter && Number(retryAfter) > 0, '429 should include Retry-After');
	assert(presenceLimited.text.includes('<huginn-island') || presenceLimited.text.includes('data-editor-presence'), 'rate-limited presence response should still be a fragment');

	const commentIds = {};
	for (const m of threaded.matchAll(/<article[^>]*id="(\d+)"[^>]*>([\s\S]*?)<\/article>/g)) {
		if (m[2].includes('Bob says hello')) commentIds.bob = m[1];
		if (m[2].includes('thoughtful response')) commentIds.ada = m[1];
	}
	assert(commentIds.bob && commentIds.ada, 'could not find comment ids');
	let bobHide = await postForm(`/story/${storyId}`, { story_id: String(storyId), comment_id: commentIds.ada, intent: 'hide' }, bob);
	assert.equal(bobHide.status, 400);
	assert.match(bobHide.text, /only hide your own comments/);
	let adaHide = await postForm(`/story/${storyId}`, { story_id: String(storyId), comment_id: commentIds.bob, intent: 'hide' }, ada);
	assert.equal(adaHide.status, 303);
	assert.equal(adaHide.res.headers.get('location'), `/story/${storyId}`);
	const afterHide = await (await fetch(base + `/story/${storyId}`)).text();
	assert(!afterHide.includes('Bob says hello'), 'hidden comment should not render');
	assert(afterHide.includes('thoughtful response'));

	const ids = [...new Set([...adminUsers.matchAll(/name="user_id" value="(\d+)"/g)].map(m => Number(m[1])))];
	assert(ids.length >= 2);
	const bobId = ids[1];
	let bobPromote = await postForm('/workspace/settings/collaboration', { user_id: String(bobId), role: 'editor' }, bob);
	assert.equal(bobPromote.status, 303);
	assert.equal(bobPromote.res.headers.get('location'), '/workspace/stories');
	let adaPromote = await postForm('/workspace/settings/collaboration', { user_id: String(bobId), role: 'editor' }, ada);
	assert.equal(adaPromote.status, 303);
	assert.equal(adaPromote.res.headers.get('location'), '/workspace/settings/collaboration');
	let bobEditorOverview = await fetch(base + '/workspace/overview', { headers: { Cookie: bob } });
	assert.equal(bobEditorOverview.status, 200, 'editor can access workspace overview');
	let bobEditorStories = await fetch(base + '/workspace/stories', { headers: { Cookie: bob } });
	assert.equal(bobEditorStories.status, 200, 'editor can access all stories');
	let bobEditorSettings = await fetch(base + '/workspace/settings/general', { headers: { Cookie: bob }, redirect: 'manual' });
	assert.equal(bobEditorSettings.status, 303);
	assert.equal(bobEditorSettings.headers.get('location'), '/workspace/stories', 'editor should be redirected away from admin settings');
	let bobEditorAudit = await fetch(base + '/workspace/audit', { headers: { Cookie: bob }, redirect: 'manual' });
	assert.equal(bobEditorAudit.status, 303);
	assert.equal(bobEditorAudit.headers.get('location'), '/workspace/stories', 'editor should be redirected away from admin audit');
	let bobAutoEditor = await postForm('/api/autosave', { id: String(storyId), title: 'Admin Edited Title', subtitle: 'A safe short dek', tags: 'Security', body: '<p>Edited by editor</p>', cover_image: upJson.url }, bob);
	assert.equal(bobAutoEditor.status, 200, 'editor can edit any story');
	const editedStory = await (await fetch(base + `/story/${storyId}`)).text();
	assert(editedStory.includes('Admin Edited Title'));
	const searchEdited = await (await fetch(base + '/?q=Admin%20Edited')).text();
	assert(stripMarks(searchEdited).includes('Admin Edited Title'), 'FTS index should update after edits');
	let lastAdmin = await postForm('/workspace/settings/collaboration', { user_id: '1', role: 'author' }, ada);
	assert.equal(lastAdmin.status, 400);
	assert.match(lastAdmin.text, /Cannot remove the last admin/);

	// ---- Account security: password change, admin reset, auth rate limiting ----
	let wrongCurrent = await postForm('/workspace/account', { intent: 'password', current_password: 'wrongpass', new_password: 'newpass12' }, bob);
	assert.equal(wrongCurrent.status, 400);
	assert.match(wrongCurrent.text, /Current password is incorrect/);
	let shortPassword = await postForm('/workspace/account', { intent: 'password', current_password: 'secret12', new_password: '123' }, bob);
	assert.equal(shortPassword.status, 400);
	assert.match(shortPassword.text, /at least 8 characters/);
	let changed = await postForm('/workspace/account', { intent: 'password', current_password: 'secret12', new_password: 'newpass12' }, bob);
	assert.equal(changed.status, 303);
	assert.equal(changed.res.headers.get('location'), '/workspace/account?saved=1');
	let oldLogin = await postForm('/login', { username: 'bob', password: 'secret12' });
	assert.equal(oldLogin.status, 400, 'old password should fail');
	let newLogin = await postForm('/login', { username: 'bob', password: 'newpass12' });
	assert.equal(newLogin.status, 303, 'new password should sign in');
	assert(newLogin.cookie);
	bob = newLogin.cookie;
	let resetShort = await postForm('/workspace/settings/collaboration', { user_id: String(bobId), intent: 'reset_password', new_password: '123' }, ada);
	assert.equal(resetShort.status, 400);
	assert.match(resetShort.text, /at least 8 characters/);
	let resetOk = await postForm('/workspace/settings/collaboration', { user_id: String(bobId), intent: 'reset_password', new_password: 'reset123' }, ada);
	assert.equal(resetOk.status, 303);
	assert.equal(resetOk.res.headers.get('location'), '/workspace/settings/collaboration');
	let resetLogin = await postForm('/login', { username: 'bob', password: 'reset123' });
	assert.equal(resetLogin.status, 303, 'admin-reset password should sign in');
	bob = resetLogin.cookie;
	let limited = false;
	for (let i = 0; i < 12; i++) {
		let r = await postForm('/login', { username: 'rate_limit_probe', password: 'wrong' });
		if (r.status === 429) {
			limited = true;
			assert.match(r.text, /Too many sign-in attempts/);
			break;
		}
	}
	assert(limited, 'login should be rate limited after repeated failures');
	let regLimited = false;
	for (let i = 0; i < 7; i++) {
		let r = await postForm('/register', { username: 'reg_limit_probe', display_name: 'Probe', password: '123' });
		if (r.status === 429) {
			regLimited = true;
			assert.match(r.text, /Too many registration attempts/);
			break;
		}
	}
	assert(regLimited, 'registration should be rate limited');

	// ---- Email verification, account email updates and password reset ----
	const loginWithForgot = visibleHtml(await (await fetch(base + '/login')).text());
	assert(loginWithForgot.includes('href="/forgot-password"'), 'login page should link to forgot password');
	const forgotPageRes = await fetch(base + '/forgot-password');
	assert.equal(forgotPageRes.status, 200);
	const forgotHtml = await forgotPageRes.text();
	assert(forgotHtml.includes('action="/forgot-password"') && forgotHtml.includes('name="email"'), 'forgot password should render an email form');
	let forgotBad = await postForm('/forgot-password', { email: 'not-an-email' });
	assert.equal(forgotBad.status, 400);
	assert.match(forgotBad.text, /valid email/);
	let forgotUnknown = await postForm('/forgot-password', { email: 'nobody@example.com' });
	assert.equal(forgotUnknown.status, 303);
	assert.equal(forgotUnknown.res.headers.get('location'), '/forgot-password?sent=1');
	const forgotSentHtml = await (await fetch(base + '/forgot-password?sent=1')).text();
	assert(forgotSentHtml.includes('If an account with that email exists'), 'forgot password should use a generic sent message');
	assert.equal(queryDb("SELECT COUNT(*) FROM email_outbox WHERE kind = 'password_reset' AND to_email = 'nobody@example.com'"), '0', 'unknown email should not enqueue reset mail');

	// Open registration accepts an optional email and sends a verification link.
	let erinReg = await postForm('/register', { username: 'erin', display_name: 'Erin', email: 'Erin@Example.com', password: 'secret12' });
	assert.equal(erinReg.status, 303, 'registration with optional email should succeed');
	let erin = erinReg.cookie;
	assert(erin, 'registration with email should sign in');
	const erinRow = queryDb("SELECT id || '|' || email || '|' || email_verified FROM users WHERE username = 'erin'").split('|');
	const erinId = erinRow[0];
	assert.equal(erinRow[1], 'erin@example.com', 'registration email should normalize to lowercase');
	assert.equal(erinRow[2], '0', 'registration email should start unverified');
	const erinAccountHtml = await (await fetch(base + '/workspace/account', { headers: { Cookie: erin } })).text();
	assert(erinAccountHtml.includes('Email address') && erinAccountHtml.includes('Not verified') && erinAccountHtml.includes('Resend verification'), 'account page should show email status and resend action');
	const verifyOutbox1 = queryDb("SELECT status || '|' || invite_url FROM email_outbox WHERE kind = 'email_verify' AND to_email = 'erin@example.com' ORDER BY id DESC LIMIT 1").split('|');
	assert.equal(verifyOutbox1[0], 'sent', 'local outbox should mark verification email sent');
	assert(verifyOutbox1[1].startsWith(base + '/verify-email?token='), 'verification link should use request origin: ' + verifyOutbox1[1]);
	const erinToken = accountTokenFromLink(verifyOutbox1[1], '/verify-email');
	const verifyDbRow = queryDb("SELECT token_hash || '|' || kind || '|' || email FROM account_tokens WHERE user_id = " + erinId + " AND kind = 'email_verify' ORDER BY id DESC LIMIT 1").split('|');
	assert(verifyDbRow[0].length === 64 && /^[0-9a-f]+$/.test(verifyDbRow[0]), 'verification token should be a 64-hex hash');
	assert.notEqual(verifyDbRow[0], erinToken, 'verification token should not be stored raw');
	assert.equal(verifyDbRow[1], 'email_verify');
	assert.equal(verifyDbRow[2], 'erin@example.com');
	const verifyPage = await fetch(base + '/verify-email?token=' + erinToken);
	assert.equal(verifyPage.status, 200);
	const verifyPageHtml = await verifyPage.text();
	assert(verifyPageHtml.includes('Email verified'), 'verification page should confirm success');
	assert.equal(queryDb("SELECT email_verified FROM users WHERE id = " + erinId), '1', 'verification should mark email verified');
	assert.equal(queryDb("SELECT used_at > 0 FROM account_tokens WHERE token_hash = '" + verifyDbRow[0] + "'"), '1', 'verification token should be single-use');
	const verifyReuseHtml = await (await fetch(base + '/verify-email?token=' + erinToken)).text();
	assert(verifyReuseHtml.includes('Verification link problem'), 'used verification link should fail');

	// Account email update validates, enforces uniqueness, resets verification, and can resend.
	let adaBadEmail = await postForm('/workspace/account', { intent: 'email', email: 'not-an-email' }, ada);
	assert.equal(adaBadEmail.status, 400);
	assert.match(adaBadEmail.text, /valid email/);
	let adaSaveEmail = await postForm('/workspace/account', { intent: 'email', email: 'ADA@Example.com' }, ada);
	assert.equal(adaSaveEmail.status, 303);
	assert.equal(adaSaveEmail.res.headers.get('location'), '/workspace/account?email_saved=1');
	assert.equal(queryDb("SELECT email || '|' || email_verified FROM users WHERE username = 'ada'"), 'ada@example.com|0');
	const adaSavedPage = await (await fetch(base + '/workspace/account?email_saved=1', { headers: { Cookie: ada } })).text();
	assert(adaSavedPage.includes('Email saved. Check your inbox to verify your address.'), 'email save should show a verification flash');
	assert(adaSavedPage.includes('Not verified'), 'new email should show unverified status');
	const adaVerifyOldLink = queryDb("SELECT invite_url FROM email_outbox WHERE kind = 'email_verify' AND to_email = 'ada@example.com' ORDER BY id DESC LIMIT 1");
	const adaVerifyOldToken = accountTokenFromLink(adaVerifyOldLink, '/verify-email');
	let erinDuplicateEmail = await postForm('/workspace/account', { intent: 'email', email: 'ada@example.com' }, erin);
	assert.equal(erinDuplicateEmail.status, 400);
	assert.match(erinDuplicateEmail.text, /already in use/);
	let adaResendVerify = await postForm('/workspace/account', { intent: 'resend_verification' }, ada);
	assert.equal(adaResendVerify.status, 303);
	assert.equal(adaResendVerify.res.headers.get('location'), '/workspace/account?email_resent=1');
	const adaResentPage = await (await fetch(base + '/workspace/account?email_resent=1', { headers: { Cookie: ada } })).text();
	assert(adaResentPage.includes('Verification email sent.'), 'resend should show a flash');
	const adaVerifyNewLink = queryDb("SELECT invite_url FROM email_outbox WHERE kind = 'email_verify' AND to_email = 'ada@example.com' ORDER BY id DESC LIMIT 1");
	const adaVerifyNewToken = accountTokenFromLink(adaVerifyNewLink, '/verify-email');
	assert.notEqual(adaVerifyNewToken, adaVerifyOldToken, 'resend should rotate verification token');
	const oldAdaVerifyHtml = await (await fetch(base + '/verify-email?token=' + adaVerifyOldToken)).text();
	assert(oldAdaVerifyHtml.includes('Verification link problem'), 'old verification link should be invalid after resend');
	const newAdaVerifyHtml = await (await fetch(base + '/verify-email?token=' + adaVerifyNewToken)).text();
	assert(newAdaVerifyHtml.includes('Email verified'), 'resent verification link should verify email');
	assert.equal(queryDb("SELECT email_verified FROM users WHERE username = 'ada'"), '1');

	// Forgot/reset password: hashed single-use tokens, rotation, expiry validation, password update.
	let forgotAda1 = await postForm('/forgot-password', { email: 'ada@example.com' });
	assert.equal(forgotAda1.status, 303);
	assert.equal(forgotAda1.res.headers.get('location'), '/forgot-password?sent=1');
	const resetLink1 = queryDb("SELECT invite_url FROM email_outbox WHERE kind = 'password_reset' AND to_email = 'ada@example.com' ORDER BY id DESC LIMIT 1");
	const resetToken1 = accountTokenFromLink(resetLink1, '/reset-password');
	let forgotAda2 = await postForm('/forgot-password', { email: 'ada@example.com' });
	assert.equal(forgotAda2.status, 303);
	const resetLink2 = queryDb("SELECT invite_url FROM email_outbox WHERE kind = 'password_reset' AND to_email = 'ada@example.com' ORDER BY id DESC LIMIT 1");
	const resetToken2 = accountTokenFromLink(resetLink2, '/reset-password');
	assert.notEqual(resetToken2, resetToken1, 'new reset request should rotate reset token');
	const resetTokenRow = queryDb("SELECT token_hash || '|' || user_id || '|' || expires_at FROM account_tokens WHERE kind = 'password_reset' AND email = 'ada@example.com' ORDER BY id DESC LIMIT 1").split('|');
	const adaId = queryDb("SELECT id FROM users WHERE username = 'ada'");
	assert(resetTokenRow[0].length === 64 && /^[0-9a-f]+$/.test(resetTokenRow[0]), 'reset token should be stored as 64-hex hash');
	assert.notEqual(resetTokenRow[0], resetToken2, 'reset token should not be stored raw');
	assert.equal(resetTokenRow[1], adaId);
	assert(Number(resetTokenRow[2]) > Math.floor(Date.now() / 1000), 'reset token should have a future expiry');
	const oldResetPageHtml = await (await fetch(base + '/reset-password?token=' + resetToken1)).text();
	assert(oldResetPageHtml.includes('Reset link problem'), 'older reset link should be invalid after a new request');
	const resetPageHtml = await (await fetch(base + '/reset-password?token=' + resetToken2)).text();
	assert(resetPageHtml.includes('Choose a new password') && resetPageHtml.includes('name="confirm_password"'), 'valid reset link should render the password form');
	let resetMismatch = await postForm('/reset-password', { token: resetToken2, new_password: 'newpass123', confirm_password: 'different123' });
	assert.equal(resetMismatch.status, 400);
	assert.match(resetMismatch.text, /Passwords do not match/);
	let resetTooShort = await postForm('/reset-password', { token: resetToken2, new_password: '123', confirm_password: '123' });
	assert.equal(resetTooShort.status, 400);
	assert.match(resetTooShort.text, /at least 8 characters/);
	let resetViaEmail = await postForm('/reset-password', { token: resetToken2, new_password: 'newpass123', confirm_password: 'newpass123' });
	assert.equal(resetViaEmail.status, 303);
	assert.equal(resetViaEmail.res.headers.get('location'), '/login?reset=1');
	const loginResetHtml = visibleHtml(await (await fetch(base + '/login?reset=1')).text());
	assert(loginResetHtml.includes('Password updated. Sign in with your new password.'), 'login should show reset confirmation');
	let oldAdaLogin = await postForm('/login', { username: 'ada', password: 'secret12' });
	assert.equal(oldAdaLogin.status, 400, 'old password should fail after email reset');
	let newAdaLogin = await postForm('/login', { username: 'ada', password: 'newpass123' });
	assert.equal(newAdaLogin.status, 303, 'new password should sign in after email reset');
	ada = newAdaLogin.cookie;
	let resetReuse = await postForm('/reset-password', { token: resetToken2, new_password: 'another123', confirm_password: 'another123' });
	assert.equal(resetReuse.status, 400);
	assert.match(resetReuse.text, /invalid or has expired/);

	// ---- Editorial workflow, revisions, and audit log ----
	const carol = await register('carol');
	let carolDraft = await postForm('/workspace/write', { id: '', intent: 'save', title: 'Review Me', subtitle: 'Needs review', tags: 'review', body: '<p>First version</p>', cover_image: '' }, carol);
	assert.equal(carolDraft.status, 303);
	assert.match(carolDraft.res.headers.get('location') || '', /^\/workspace\/write\?id=\d+$/);
	const reviewStoryId = Number(/id=(\d+)/.exec(carolDraft.res.headers.get('location') || '')[1]);
	let submitReview = await postForm('/workspace/stories', { id: String(reviewStoryId), filter: 'drafts', intent: 'submit_review' }, carol);
	assert.equal(submitReview.status, 303);
	assert.equal(submitReview.res.headers.get('location'), '/workspace/stories?scope=mine&filter=review');
	const reviewLibrary = await (await fetch(base + '/workspace/stories?scope=mine&filter=review', { headers: { Cookie: carol } })).text();
	assert(reviewLibrary.includes('Review Me'));
	assert(reviewLibrary.includes('In review'));
	const adaStoryList = await (await fetch(base + '/workspace/stories', { headers: { Cookie: ada } })).text();
	assert(adaStoryList.includes('Review Me'));
	assert(adaStoryList.includes('In review'));
	let carolApprove = await postForm('/workspace/stories', { story_id: String(reviewStoryId), intent: 'approve' }, carol);
	assert.equal(carolApprove.status, 403);
	assert.match(carolApprove.text, /Forbidden/);
	let adaApprove = await postForm('/workspace/stories', { story_id: String(reviewStoryId), intent: 'approve' }, ada);
	assert.equal(adaApprove.status, 303);
	assert.equal(adaApprove.res.headers.get('location'), '/workspace/stories');
	const publishedReview = await (await fetch(base + `/story/${reviewStoryId}`)).text();
	assert(publishedReview.includes('Review Me'));
	assert(publishedReview.includes('Needs review'));
	const carolPublished = await (await fetch(base + '/workspace/stories?scope=mine&filter=published', { headers: { Cookie: carol } })).text();
	assert(carolPublished.includes('Review Me'));
	let editReview = await postForm('/api/autosave', { id: String(reviewStoryId), title: 'Review Me v2', subtitle: 'Needs review', tags: 'review', body: '<p>Second version</p>', cover_image: '' }, carol);
	assert.equal(editReview.status, 200);
	let legacyRevisions = await fetch(base + `/revisions/${reviewStoryId}`, { redirect: 'manual' });
	assert.equal(legacyRevisions.status, 302);
	assert.equal(legacyRevisions.headers.get('location'), `/workspace/story/${reviewStoryId}/revisions`);
	let oldRevisionsPage = await fetch(base + `/story/${reviewStoryId}/revisions`, { headers: { Cookie: carol }, redirect: 'manual' });
	assert.equal(oldRevisionsPage.status, 404, 'old revisions route should be removed in favor of /workspace');
	let revisionsPage = await fetch(base + `/workspace/story/${reviewStoryId}/revisions`, { headers: { Cookie: carol } });
	assert.equal(revisionsPage.status, 200);
	let revisionsHtml = await revisionsPage.text();
	assert(revisionsHtml.includes('Review Me'));
	assert(revisionsHtml.includes('Restore'));
	let revMatch = /name="revision_id" value="(\d+)"/.exec(revisionsHtml);
	assert(revMatch, 'revision list should expose a revision id');
	let restoreRev = await postForm(`/workspace/story/${reviewStoryId}/revisions`, { story_id: String(reviewStoryId), revision_id: revMatch[1] }, carol);
	assert.equal(restoreRev.status, 303);
	assert.equal(restoreRev.res.headers.get('location'), `/workspace/write?id=${reviewStoryId}`);
	const restoredStory = await (await fetch(base + `/story/${reviewStoryId}`)).text();
	assert(restoredStory.includes('Review Me'));
	assert(!restoredStory.includes('Review Me v2'));
	const restoredContent = JSON.parse(queryDb(`SELECT content_json FROM stories WHERE id = ${reviewStoryId}`));
	assert(Array.isArray(restoredContent.blocks) && restoredContent.blocks.some(b => b.type === 'paragraph' && b.html.includes('First version')), 'restoring a revision restores the content model');
	let staffRevisions = await fetch(base + `/workspace/story/${reviewStoryId}/revisions`, { headers: { Cookie: ada } });
	assert.equal(staffRevisions.status, 200);
	let revsForCompare = await (await fetch(base + `/workspace/story/${reviewStoryId}/revisions`, { headers: { Cookie: carol } })).text();
	assert(revsForCompare.includes('Compare'));
	const compareIdMatch = /name="revision_id" value="(\d+)"/.exec(revsForCompare);
	assert(compareIdMatch, 'compare revision id should exist');
	let comparePage = await fetch(base + `/workspace/story/${reviewStoryId}/revisions/compare?from=${compareIdMatch[1]}`, { headers: { Cookie: carol } });
	assert.equal(comparePage.status, 200);
	let compareHtml = await comparePage.text();
	assert(compareHtml.includes('Compare revisions'));
	assert(compareHtml.includes('Review Me v2'));
	assert(compareHtml.includes('Second version'));
	assert(compareHtml.includes('First version'));
	assert(compareHtml.includes('diff-del'));
	assert(compareHtml.includes('diff-add'));
	assert(compareHtml.includes('id="diff-to"') && compareHtml.includes('name="to"'), 'compare page should expose target revision selector');
	assert(compareHtml.includes('Compare with'));
	assert(compareHtml.includes('data-andvari-select="1"') && compareHtml.includes('data-select-item="1"'), 'target selector should be a custom Select');
	assert(/data-select-item="1"[^>]*data-value=""[^>]*aria-selected="true"/.test(compareHtml), 'current draft should be the default target');
	// Build another revision, then compare older revisions via the to parameter.
	let addCompareRev = await postForm('/api/autosave', { id: String(reviewStoryId), title: 'Review Me v3', subtitle: 'Needs review', tags: 'review', body: '<p>Third version</p>', cover_image: '' }, carol);
	assert.equal(addCompareRev.status, 200);
	const revsForSelector = await (await fetch(base + `/workspace/story/${reviewStoryId}/revisions`, { headers: { Cookie: carol } })).text();
	const selectorIds = [...new Set([...revsForSelector.matchAll(/name="revision_id" value="(\d+)"/g)].map(m => m[1]))];
	assert(selectorIds.length >= 2, 'need two revisions for target selector check');
	const compareFromSel = selectorIds[0];
	const compareToSel = selectorIds[1];
	let compareToPage = await fetch(base + `/workspace/story/${reviewStoryId}/revisions/compare?from=${compareFromSel}&to=${compareToSel}`, { headers: { Cookie: carol } });
	assert.equal(compareToPage.status, 200);
	const compareToHtml = await compareToPage.text();
	assert(compareToHtml.includes('Compare revisions'));
	assert(new RegExp(`data-select-item="1"[^>]*data-value="${compareToSel}"[^>]*aria-selected="true"`).test(compareToHtml), 'selected target revision should stay selected');
	assert(compareToHtml.includes('diff-del') && compareToHtml.includes('diff-add'));
	let compareBadTarget = await fetch(base + `/workspace/story/${reviewStoryId}/revisions/compare?from=${compareFromSel}&to=999999`, { headers: { Cookie: carol } });
	assert.equal(compareBadTarget.status, 200);
	const compareBadTargetHtml = await compareBadTarget.text();
	assert(compareBadTargetHtml.includes('Target revision not found'));
	let auditPage = await fetch(base + '/workspace/audit', { headers: { Cookie: ada } });
	assert.equal(auditPage.status, 200);
	let auditHtml = await auditPage.text();
	assert(auditHtml.includes('approved story'));
	assert(auditHtml.includes('restored revision'));
	let carolAudit = await fetch(base + '/workspace/audit', { headers: { Cookie: carol }, redirect: 'manual' });
	assert.equal(carolAudit.status, 303);
	assert.equal(carolAudit.headers.get('location'), '/workspace/stories');
	const auditRows = (html) => Array.from(html.matchAll(/<tr[^>]*audit-row[^>]*>[\s\S]*?<\/tr>/g)).map(m => m[0]).join(' ');
	const auditByAction = await (await fetch(base + '/workspace/audit?action=settings_update', { headers: { Cookie: ada } })).text();
	assert(auditRows(auditByAction).includes('updated site settings'), 'audit action filter should match');
	assert(auditByAction.includes('Action:'));
	assert(!auditRows(auditByAction).includes('approved story'), 'audit action filter should exclude other actions');
	const auditByActionStory = await (await fetch(base + '/workspace/audit?action=story_approve', { headers: { Cookie: ada } })).text();
	assert(auditRows(auditByActionStory).includes('approved story'));
	const auditByActor = await (await fetch(base + '/workspace/audit?actor=ada', { headers: { Cookie: ada } })).text();
	assert(auditRows(auditByActor).includes('approved story'));
	const auditByActorMiss = await (await fetch(base + '/workspace/audit?actor=zzznobody', { headers: { Cookie: ada } })).text();
	assert(!auditRows(auditByActorMiss).includes('approved story'));
	assert(auditByActorMiss.includes('No audit entries match these filters.'));
	const auditByTarget = await (await fetch(base + '/workspace/audit?target=settings', { headers: { Cookie: ada } })).text();
	assert(auditRows(auditByTarget).includes('updated site settings'));
	assert(!auditRows(auditByTarget).includes('approved story'));
	const auditQ = await (await fetch(base + '/workspace/audit?q=site', { headers: { Cookie: ada } })).text();
	assert(auditRows(auditQ).includes('updated site settings'));
	assert(auditQ.includes('Search:'));
	const auditQMiss = await (await fetch(base + '/workspace/audit?q=zzznomatch', { headers: { Cookie: ada } })).text();
	assert(auditQMiss.includes('No audit entries match these filters.'));
	const auditToday = await (await fetch(base + '/workspace/audit?period=today', { headers: { Cookie: ada } })).text();
	assert(auditToday.includes('Range:') && auditToday.includes('Last 24 hours'));
	const audit30d = await (await fetch(base + '/workspace/audit?period=30d', { headers: { Cookie: ada } })).text();
	assert(audit30d.includes('Last 30 days'));
	const auditPeriodInvalid = await (await fetch(base + '/workspace/audit?period=bogus', { headers: { Cookie: ada } })).text();
	assert(auditRows(auditPeriodInvalid).includes('approved story'), 'invalid audit period should fall back to all time');
	const auditClamp = await (await fetch(base + '/workspace/audit?page=99', { headers: { Cookie: ada } })).text();
	assert(auditRows(auditClamp).length > 0, 'out-of-range audit page should clamp to a populated page');
	assert(!auditClamp.includes('No audit entries match these filters.'), 'clamped audit page should not render the empty state');
	const auditCombined = await (await fetch(base + '/workspace/audit?actor=ada&action=settings_update&target=settings&q=site&period=30d', { headers: { Cookie: ada } })).text();
	assert(auditRows(auditCombined).includes('updated site settings'));
	assert(auditCombined.includes('Actor:') && auditCombined.includes('Target:') && auditCombined.includes('Range:'));
	const auditChipClear = await (await fetch(base + '/workspace/audit?q=site&actor=ada', { headers: { Cookie: ada } })).text();
	assert(auditChipClear.includes('audit-filter-chip'));
	const rangeFrom = new Date(Date.now() - 3600 * 1000).toISOString().slice(0, 16);
	const rangeTo = new Date(Date.now() + 3600 * 1000).toISOString().slice(0, 16);
	const auditRange = await (await fetch(base + `/workspace/audit?from=${encodeURIComponent(rangeFrom)}&to=${encodeURIComponent(rangeTo)}`, { headers: { Cookie: ada } })).text();
	assert(auditRows(auditRange).includes('approved story'), 'audit date/time range should include recent events');
	assert(auditRange.includes('From:') && auditRange.includes('To:'), 'audit range chips should render');
	const futureFrom = new Date(Date.now() + 3600 * 1000).toISOString().slice(0, 16);
	const auditRangeMiss = await (await fetch(base + `/workspace/audit?from=${encodeURIComponent(futureFrom)}`, { headers: { Cookie: ada } })).text();
	assert(!auditRows(auditRangeMiss).includes('approved story'), 'audit range should exclude events before from');
	assert(auditRangeMiss.includes('No audit entries match these filters.'));

	// ---- Notifications: comments, replies, mentions, editorial mail, read state, auth ----
	let notifAnon = await fetch(base + '/workspace/notifications', { redirect: 'manual' });
	assert.equal(notifAnon.status, 303);
	assert.equal(notifAnon.headers.get('location'), '/login');
	// Give Bob a verified email so notification email delivery + preferences can be exercised.
	let bobEmailSave = await postForm('/workspace/account', { intent: 'email', email: 'bob@example.com' }, bob);
	assert.equal(bobEmailSave.status, 303);
	await fetch(base + '/workspace/account', { headers: { Cookie: bob } });
	const bobVerifyLink = queryDb("SELECT invite_url FROM email_outbox WHERE kind = 'email_verify' AND to_email = 'bob@example.com' ORDER BY id DESC LIMIT 1");
	const bobEmailToken = accountTokenFromLink(bobVerifyLink, '/verify-email');
	const bobVerifyPage = await (await fetch(base + '/verify-email?token=' + bobEmailToken)).text();
	assert(bobVerifyPage.includes('Email verified'), 'bob email should verify');
	let bobNotifyComment = await postForm(`/story/${storyId}`, { story_id: String(storyId), body: 'Notify bob comment probe' }, bob);
	assert.equal(bobNotifyComment.status, 303);
	let adaNotifs = await fetch(base + '/workspace/notifications', { headers: { Cookie: ada } });
	assert.equal(adaNotifs.status, 200);
	let adaNotifsHtml = await adaNotifs.text();
	assert(adaNotifsHtml.includes('Notify bob comment probe'));
	assert(adaNotifsHtml.includes('responded to'));
	assert(adaNotifsHtml.includes('Admin Edited Title'));
	assert(adaNotifsHtml.includes('is-unread'));
	assert(adaNotifsHtml.includes('Mark all read'));
	const adaCommentMail = queryDb("SELECT status || '|' || subject || '|' || body || '|' || invite_url FROM email_outbox WHERE kind = 'notification' AND to_email = 'ada@example.com' ORDER BY id DESC LIMIT 1").split('|');
	assert.equal(adaCommentMail[0], 'sent', 'comment notification email should be sent via local outbox');
	assert(adaCommentMail[1].includes('New response'), 'comment email subject should describe a new response: ' + adaCommentMail[1]);
	assert(adaCommentMail[2].includes('Notify bob comment probe'), 'comment email body should include the comment');
	assert(adaCommentMail[3].includes(`/story/${storyId}#comment-`), 'comment email link should point at the comment');
	const adaHomeNav = await (await fetch(base + '/', { headers: { Cookie: ada } })).text();
	assert.match(adaHomeNav, /Inbox \(\d+\)/, 'unread notification count should show in nav');
	const notifCommentFilter = await (await fetch(base + '/workspace/notifications?filter=comment&q=Notify', { headers: { Cookie: ada } })).text();
	assert(notifCommentFilter.includes('Notify bob comment probe'));
	assert(notifCommentFilter.includes('Unread'));
	const notifQMiss = await (await fetch(base + '/workspace/notifications?q=zzznomatch', { headers: { Cookie: ada } })).text();
	assert(!notifQMiss.includes('Notify bob comment probe'));
	assert(notifQMiss.includes('No matching notifications.'));
	const notifIdMatch = /name="notification_id" value="(\d+)"/.exec(adaNotifsHtml);
	assert(notifIdMatch, 'notification id should render');
	const notifId = notifIdMatch[1];
	let bobSteal = await postForm('/workspace/notifications', { intent: 'read', notification_id: notifId }, bob);
	assert.equal(bobSteal.status, 400);
	assert.match(bobSteal.text, /Notification not found/);
	let adaReadOne = await postForm('/workspace/notifications', { intent: 'read', notification_id: notifId }, ada);
	assert.equal(adaReadOne.status, 303);
	assert.equal(adaReadOne.res.headers.get('location'), '/workspace/notifications');
	const adaAfterRead = await (await fetch(base + '/workspace/notifications', { headers: { Cookie: ada } })).text();
	assert(adaAfterRead.includes('Notify bob comment probe'));
	const notifRowMatch = new RegExp(`<article[^>]*id="notification-${notifId}"[^>]*>`).exec(adaAfterRead);
	assert(notifRowMatch, 'notification row should still render after read');
	assert(!notifRowMatch[0].includes('is-unread'), 'read notification row should not be marked unread');
	const threadForNotif = await (await fetch(base + `/story/${storyId}`)).text();
	let bobCommentId = '';
	for (const m of threadForNotif.matchAll(/<article[^>]*id="(\d+)"[^>]*>([\s\S]*?)<\/article>/g)) {
		if (m[2].includes('Notify bob comment probe')) bobCommentId = m[1];
	}
	assert(bobCommentId, 'bob comment id not found');
	let adaReplyNotify = await postForm(`/story/${storyId}`, { story_id: String(storyId), parent_id: bobCommentId, body: 'Reply notify probe' }, ada);
	assert.equal(adaReplyNotify.status, 303);
	const bobNotifs = await (await fetch(base + '/workspace/notifications', { headers: { Cookie: bob } })).text();
	assert(bobNotifs.includes('Reply notify probe'));
	assert(bobNotifs.includes('replied to your response on'));
	const bobReplyMail = queryDb("SELECT status || '|' || subject || '|' || body FROM email_outbox WHERE kind = 'notification' AND to_email = 'bob@example.com' ORDER BY id DESC LIMIT 1").split('|');
	assert.equal(bobReplyMail[0], 'sent', 'reply notification email should be sent');
	assert(bobReplyMail[1].includes('replied to your response'), 'reply email subject should mention reply: ' + bobReplyMail[1]);
	assert(bobReplyMail[2].includes('Reply notify probe'), 'reply email body should include the reply');
	// @mentions create in-app notifications + email and support a dedicated filter.
	let mentionComment = await postForm(`/story/${storyId}`, { story_id: String(storyId), body: 'Mention probe @bob please take a look' }, ada);
	assert.equal(mentionComment.status, 303);
	const bobMentionPage = await (await fetch(base + '/workspace/notifications?filter=mention', { headers: { Cookie: bob } })).text();
	assert(bobMentionPage.includes('Mention probe @bob'), 'mention filter should include the mention');
	assert(bobMentionPage.includes('mentioned you on'), 'mention notification should describe the mention');
	const bobMentionMail = queryDb("SELECT status || '|' || subject || '|' || body FROM email_outbox WHERE kind = 'notification' AND to_email = 'bob@example.com' ORDER BY id DESC LIMIT 1").split('|');
	assert.equal(bobMentionMail[0], 'sent', 'mention notification email should be sent');
	assert(bobMentionMail[1].includes('mentioned you'), 'mention email subject should mention mention: ' + bobMentionMail[1]);
	assert(bobMentionMail[2].includes('Mention probe @bob'), 'mention email body should include the comment');
	const bobReplyFilter = await (await fetch(base + '/workspace/notifications?filter=reply', { headers: { Cookie: bob } })).text();
	assert(bobReplyFilter.includes('Reply notify probe'));
	const bobNotifId = /name="notification_id" value="(\d+)"/.exec(bobReplyFilter)?.[1];
	assert(bobNotifId, 'bob notification id should render');
	let bobBulkEmpty = await postForm('/workspace/notifications', { intent: 'bulk_read', notification_ids: '' }, bob);
	assert.equal(bobBulkEmpty.status, 400);
	assert.match(bobBulkEmpty.text, /Select at least one notification/);
	let bobBulkRead = await postForm('/workspace/notifications', { intent: 'bulk_read', notification_ids: bobNotifId, return_href: '/workspace/notifications?filter=reply' }, bob);
	assert.equal(bobBulkRead.status, 303);
	assert.equal(bobBulkRead.res.headers.get('location'), '/workspace/notifications?filter=reply&bulk=done&count=1');
	const bobBulkPage = await (await fetch(base + '/workspace/notifications?filter=reply&bulk=done&count=1', { headers: { Cookie: bob } })).text();
	assert(bobBulkPage.includes('Updated 1 selected notification.'));
	let secondReplyNotify = await postForm(`/story/${storyId}`, { story_id: String(storyId), parent_id: bobCommentId, body: 'Second reply notify probe' }, ada);
	assert.equal(secondReplyNotify.status, 303);
	const bobSecondFilter = await (await fetch(base + '/workspace/notifications?filter=reply&q=Second%20reply', { headers: { Cookie: bob } })).text();
	const bobSecondId = /name="notification_id" value="(\d+)"/.exec(bobSecondFilter)?.[1];
	assert(bobSecondId, 'second reply notification id should render');
	let bobReadOne = await postForm('/workspace/notifications', { intent: 'read', notification_id: bobSecondId, return_href: '/workspace/notifications?filter=reply&q=Second%20reply' }, bob);
	assert.equal(bobReadOne.status, 303);
	assert.equal(bobReadOne.res.headers.get('location'), '/workspace/notifications?filter=reply&q=Second%20reply&updated=1', 'single notification action should preserve filters');
	const bobReadOnePage = await (await fetch(base + '/workspace/notifications?filter=reply&q=Second%20reply&updated=1', { headers: { Cookie: bob } })).text();
	assert(bobReadOnePage.includes('Notification updated.'));
	let bobReadAll = await postForm('/workspace/notifications', { intent: 'read_all' }, bob);
	assert.equal(bobReadAll.status, 303);
	assert.equal(bobReadAll.res.headers.get('location'), '/workspace/notifications');
	const bobAfterRead = await (await fetch(base + '/workspace/notifications', { headers: { Cookie: bob } })).text();
	assert(bobAfterRead.includes('All caught up.'));
	const bobHomeNav = await (await fetch(base + '/', { headers: { Cookie: bob } })).text();
	assert(!/Inbox \(\d+\)/.test(bobHomeNav), 'nav unread badge should clear after mark all read');

	// Notification email preferences persist and gate email delivery (in-app notifications stay).
	let bobPrefsOff = await postForm('/workspace/account', { intent: 'notifications', notify_comments: '1', notify_mentions: '1', notify_editorial: '1' }, bob);
	assert.equal(bobPrefsOff.status, 303);
	assert.equal(bobPrefsOff.res.headers.get('location'), '/workspace/account?prefs_saved=1');
	const bobPrefsPage = await (await fetch(base + '/workspace/account?prefs_saved=1', { headers: { Cookie: bob } })).text();
	assert(bobPrefsPage.includes('Notification preferences saved.'), 'preference save should show a flash');
	assert(bobPrefsPage.includes('name="notify_comments"') && bobPrefsPage.includes('name="notify_replies"') && bobPrefsPage.includes('name="notify_mentions"') && bobPrefsPage.includes('name="notify_editorial"'), 'account page should render notification preference checkboxes');
	assert.equal(queryDb("SELECT notify_email_comments || '|' || notify_email_replies || '|' || notify_email_mentions || '|' || notify_email_editorial FROM users WHERE username = 'bob'"), '1|0|1|1', 'notification prefs should persist unchecked categories');
	let suppressedReply = await postForm(`/story/${storyId}`, { story_id: String(storyId), parent_id: bobCommentId, body: 'Pref suppressed reply probe' }, ada);
	assert.equal(suppressedReply.status, 303);
	const bobSuppressedNotifs = await (await fetch(base + '/workspace/notifications', { headers: { Cookie: bob } })).text();
	assert(bobSuppressedNotifs.includes('Pref suppressed reply probe'), 'in-app reply notification should still appear when email pref is off');
	assert.equal(queryDb("SELECT COUNT(*) FROM email_outbox WHERE kind = 'notification' AND to_email = 'bob@example.com' AND body LIKE '%Pref suppressed reply probe%'"), '0', 'disabled reply email preference should suppress email');
	let bobPrefsOn = await postForm('/workspace/account', { intent: 'notifications', notify_comments: '1', notify_replies: '1', notify_mentions: '1', notify_editorial: '1' }, bob);
	assert.equal(bobPrefsOn.status, 303);
	assert.equal(queryDb("SELECT notify_email_comments || '|' || notify_email_replies || '|' || notify_email_mentions || '|' || notify_email_editorial FROM users WHERE username = 'bob'"), '1|1|1|1');
	let enabledReply = await postForm(`/story/${storyId}`, { story_id: String(storyId), parent_id: bobCommentId, body: 'Pref enabled reply probe' }, ada);
	assert.equal(enabledReply.status, 303);
	await fetch(base + '/workspace/notifications', { headers: { Cookie: bob } });
	assert.equal(queryDb("SELECT COUNT(*) FROM email_outbox WHERE kind = 'notification' AND to_email = 'bob@example.com' AND body LIKE '%Pref enabled reply probe%'"), '1', 're-enabled reply pref should queue email');

	// Editorial workflow notifications + email: submit review notifies staff, approval notifies author.
	let erinEditorial = await postForm('/workspace/write', { id: '', intent: 'save', title: 'Editorial Email Probe', subtitle: '', tags: '', body: '<p>Ready for editorial review</p>', cover_image: '' }, erin);
	assert.equal(erinEditorial.status, 303);
	const editorialId = Number(/id=(\d+)/.exec(erinEditorial.res.headers.get('location') || '')[1]);
	let erinSubmit = await postForm('/workspace/stories', { id: String(editorialId), filter: 'drafts', intent: 'submit_review' }, erin);
	assert.equal(erinSubmit.status, 303);
	const adaEditorialPage = await (await fetch(base + '/workspace/notifications?filter=editorial', { headers: { Cookie: ada } })).text();
	assert(adaEditorialPage.includes('Editorial Email Probe'), 'editorial filter should include submitted story');
	assert(adaEditorialPage.includes('sent an editorial update on'), 'editorial notification should describe editorial update');
	const adaSubmitMail = queryDb("SELECT status || '|' || subject || '|' || body || '|' || invite_url FROM email_outbox WHERE kind = 'notification' AND to_email = 'ada@example.com' ORDER BY id DESC LIMIT 1").split('|');
	assert.equal(adaSubmitMail[0], 'sent', 'editorial submit email should be sent');
	assert(adaSubmitMail[1].includes('Editorial update'), 'editorial email subject should mention editorial update: ' + adaSubmitMail[1]);
	assert(adaSubmitMail[2].includes('Submitted for review'), 'editorial email body should include the update');
	assert(adaSubmitMail[3].includes(`/story/${editorialId}`), 'editorial email link should point at the story');
	let adaApproveEditorial = await postForm('/workspace/stories', { story_id: String(editorialId), intent: 'approve' }, ada);
	assert.equal(adaApproveEditorial.status, 303);
	const erinEditorialNotifs = await (await fetch(base + '/workspace/notifications?filter=editorial', { headers: { Cookie: erin } })).text();
	assert(erinEditorialNotifs.includes('Editorial Email Probe'), 'author should receive editorial notification');
	assert(erinEditorialNotifs.includes('Approved and published'), 'author editorial notification should include approval detail');
	const erinEmailNow = queryDb("SELECT email FROM users WHERE username = 'erin'");
	const erinEditorialMail = queryDb("SELECT status || '|' || subject || '|' || body FROM email_outbox WHERE kind = 'notification' AND to_email = '" + erinEmailNow + "' ORDER BY id DESC LIMIT 1").split('|');
	assert.equal(erinEditorialMail[0], 'sent', 'editorial approval email should be sent to author');
	assert(erinEditorialMail[2].includes('Approved and published'), 'editorial approval email should include detail');

	// ---- Comment moderation page: staff list, hide/unhide, permissions ----
	let commentsAnon = await fetch(base + '/workspace/comments', { redirect: 'manual' });
	assert.equal(commentsAnon.status, 303);
	assert.equal(commentsAnon.headers.get('location'), '/login');
	let carolComments = await fetch(base + '/workspace/comments', { headers: { Cookie: carol }, redirect: 'manual' });
	assert.equal(carolComments.status, 303);
	assert.equal(carolComments.headers.get('location'), '/workspace/stories');
	let adminComments = await fetch(base + '/workspace/comments', { headers: { Cookie: ada } });
	assert.equal(adminComments.status, 200);
	let adminCommentsHtml = await adminComments.text();
	assert(adminCommentsHtml.includes('Notify bob comment probe'));
	assert(adminCommentsHtml.includes('Visible'));
	assert(adminCommentsHtml.includes('Hide'));
	let modHide = await postForm('/workspace/comments', { comment_id: bobCommentId, intent: 'hide' }, ada);
	assert.equal(modHide.status, 303);
	assert.equal(modHide.res.headers.get('location'), '/workspace/comments');
	const storyAfterModHide = await (await fetch(base + `/story/${storyId}`)).text();
	assert(!storyAfterModHide.includes('Notify bob comment probe'), 'hidden comment should disappear from story');
	let adminCommentsHidden = await (await fetch(base + '/workspace/comments', { headers: { Cookie: ada } })).text();
	assert(adminCommentsHidden.includes('Notify bob comment probe'));
	assert(adminCommentsHidden.includes('Hidden'));
	assert(adminCommentsHidden.includes('Unhide'));
	assert(adminCommentsHidden.includes('is-hidden-comment'));
	let modUnhide = await postForm('/workspace/comments', { comment_id: bobCommentId, intent: 'unhide' }, ada);
	assert.equal(modUnhide.status, 303);
	assert.equal(modUnhide.res.headers.get('location'), '/workspace/comments');
	const storyAfterModUnhide = await (await fetch(base + `/story/${storyId}`)).text();
	assert(storyAfterModUnhide.includes('Notify bob comment probe'), 'unhidden comment should return to story');
	let adminCommentsVisible = await (await fetch(base + '/workspace/comments', { headers: { Cookie: ada } })).text();
	assert(adminCommentsVisible.includes('Notify bob comment probe'));
	assert(adminCommentsVisible.includes('Visible'));
	// ---- Comment moderation filters, chips, and bulk hide/unhide ----
	const commentsHiddenFilter = await (await fetch(base + '/workspace/comments?status=hidden', { headers: { Cookie: ada } })).text();
	assert(!commentsHiddenFilter.includes('Notify bob comment probe'), 'hidden filter should not show visible comment');
	const commentsVisibleFilter = await (await fetch(base + '/workspace/comments?status=visible', { headers: { Cookie: ada } })).text();
	assert(commentsVisibleFilter.includes('Notify bob comment probe'), 'visible filter should include visible comment');
	const commentsQMatch = await (await fetch(base + '/workspace/comments?q=Notify%20bob', { headers: { Cookie: ada } })).text();
	assert(commentsQMatch.includes('Notify bob comment probe'));
	assert(commentsQMatch.includes('Search:'));
	const commentsQMiss = await (await fetch(base + '/workspace/comments?q=zzznomatch', { headers: { Cookie: ada } })).text();
	assert(!commentsQMiss.includes('Notify bob comment probe'));
	assert(commentsQMiss.includes('No comments match these filters.'));
	const commentsAuthorMatch = await (await fetch(base + '/workspace/comments?author=bob', { headers: { Cookie: ada } })).text();
	assert(commentsAuthorMatch.includes('Notify bob comment probe'));
	const commentsAuthorMiss = await (await fetch(base + '/workspace/comments?author=ada', { headers: { Cookie: ada } })).text();
	assert(!commentsAuthorMiss.includes('Notify bob comment probe'));
	const commentsClampPage = await (await fetch(base + '/workspace/comments?page=99', { headers: { Cookie: ada } })).text();
	assert(commentsClampPage.includes('Notify bob comment probe'), 'out-of-range page should clamp to last page');
	let singleHideReturn = await postForm('/workspace/comments', { comment_id: bobCommentId, intent: 'hide', return_href: '/workspace/comments?status=visible&q=Notify' }, ada);
	assert.equal(singleHideReturn.status, 303);
	assert.equal(singleHideReturn.res.headers.get('location'), '/workspace/comments?status=visible&q=Notify&updated=1', 'single comment actions should preserve filters');
	const singleHideReturnPage = await (await fetch(base + '/workspace/comments?status=visible&q=Notify&updated=1', { headers: { Cookie: ada } })).text();
	assert(singleHideReturnPage.includes('Comment updated.'));
	let singleUnhideReturn = await postForm('/workspace/comments', { comment_id: bobCommentId, intent: 'unhide', return_href: '/workspace/comments?status=hidden&q=Notify' }, ada);
	assert.equal(singleUnhideReturn.status, 303);
	assert.equal(singleUnhideReturn.res.headers.get('location'), '/workspace/comments?status=hidden&q=Notify&updated=1', 'single comment unhide should preserve filters');
	let bulkCommentReturn = await postForm('/workspace/comments', { comment_ids: String(bobCommentId), intent: 'bulk_hide', return_href: '/workspace/comments?status=visible&q=Notify' }, ada);
	assert.equal(bulkCommentReturn.status, 303);
	assert.equal(bulkCommentReturn.res.headers.get('location'), '/workspace/comments?status=visible&q=Notify&bulk=done&count=1', 'bulk comment actions should preserve filters');
	await postForm('/workspace/comments', { comment_ids: String(bobCommentId), intent: 'bulk_unhide', return_href: '/workspace/comments?status=hidden&q=Notify' }, ada);
	let bulkCommentEmpty = await postForm('/workspace/comments', { comment_ids: '', intent: 'bulk_hide' }, ada);
	assert.equal(bulkCommentEmpty.status, 400);
	assert.match(bulkCommentEmpty.text, /Select at least one comment/);
	let bulkCommentInvalid = await postForm('/workspace/comments', { comment_ids: '999999', intent: 'bulk_hide' }, ada);
	assert.equal(bulkCommentInvalid.status, 400);
	assert.match(bulkCommentInvalid.text, /Comment not found/);
	let bulkHide = await postForm('/workspace/comments', { comment_ids: String(bobCommentId), intent: 'bulk_hide' }, ada);
	assert.equal(bulkHide.status, 303);
	assert.equal(bulkHide.res.headers.get('location'), '/workspace/comments?bulk=done&count=1');
	const bulkHidePage = await (await fetch(base + '/workspace/comments?bulk=done&count=1&status=hidden', { headers: { Cookie: ada } })).text();
	assert(bulkHidePage.includes('Updated 1 selected comment.'));
	assert(bulkHidePage.includes('Notify bob comment probe'), 'hidden filter should contain bulk hidden comment');
	const storyAfterBulkHide = await (await fetch(base + `/story/${storyId}`)).text();
	assert(!storyAfterBulkHide.includes('Notify bob comment probe'));
	let bulkUnhide = await postForm('/workspace/comments', { comment_ids: String(bobCommentId), intent: 'bulk_unhide' }, ada);
	assert.equal(bulkUnhide.status, 303);
	assert.equal(bulkUnhide.res.headers.get('location'), '/workspace/comments?bulk=done&count=1');
	const storyAfterBulkUnhide = await (await fetch(base + `/story/${storyId}`)).text();
	assert(storyAfterBulkUnhide.includes('Notify bob comment probe'));
	// carol cannot invoke moderation action directly either (staff gate).
	let carolMod = await postForm('/workspace/comments', { comment_id: bobCommentId, intent: 'hide' }, carol);
	assert.equal(carolMod.status, 303);
	assert.equal(carolMod.res.headers.get('location'), '/workspace/stories');

	// ---- Bookmarks, RSS feed and sitemap ----
	let bookmarkAnon = await fetch(base + '/workspace/bookmarks', { redirect: 'manual' });
	assert.equal(bookmarkAnon.status, 303);
	assert.equal(bookmarkAnon.headers.get('location'), '/login');
	let bookmarkAdd = await postForm(`/story/${reviewStoryId}`, { story_id: String(reviewStoryId), intent: 'bookmark' }, carol);
	assert.equal(bookmarkAdd.status, 303);
	assert.equal(bookmarkAdd.res.headers.get('location'), `/story/${reviewStoryId}`);
	const bookmarkedStory = await (await fetch(base + `/story/${reviewStoryId}`, { headers: { Cookie: carol } })).text();
	assert(bookmarkedStory.includes('Saved'));
	const bookmarksPage = await (await fetch(base + '/workspace/bookmarks', { headers: { Cookie: carol } })).text();
	assert(bookmarksPage.includes('Saved stories'));
	assert(bookmarksPage.includes('Review Me'));
	let bookmarkRemove = await postForm(`/story/${reviewStoryId}`, { story_id: String(reviewStoryId), intent: 'bookmark' }, carol);
	assert.equal(bookmarkRemove.status, 303);
	const bookmarksAfter = await (await fetch(base + '/workspace/bookmarks', { headers: { Cookie: carol } })).text();
	assert(!bookmarksAfter.includes('Review Me'));
	let feedXml = await fetch(base + '/feed.xml');
	assert.equal(feedXml.status, 200);
	assert.match(feedXml.headers.get('content-type') || '', /application\/rss\+xml/);
	let feedText = await feedXml.text();
	assert(feedText.includes('<rss version="2.0">'));
	assert(feedText.includes('<title>Muninn</title>'));
	assert(feedText.includes('<item><title>'));
	assert(feedText.includes('/story/'));
	let feedPost = await postForm('/feed.xml', { probe: '1' });
	assert.equal(feedPost.status, 405);
	let sitemapXml = await fetch(base + '/sitemap.xml');
	assert.equal(sitemapXml.status, 200);
	assert.match(sitemapXml.headers.get('content-type') || '', /application\/xml/);
	let sitemapText = await sitemapXml.text();
	assert(sitemapText.includes('<urlset'));
	assert(sitemapText.includes('<loc>'));
	assert(sitemapText.includes('/story/'));

	// ---- Comment reports and moderation queue ----
	let reportOwn = await postForm(`/story/${storyId}`, { story_id: String(storyId), comment_id: bobCommentId, intent: 'report', reason: 'self report' }, bob);
	assert.equal(reportOwn.status, 400);
	assert.match(reportOwn.text, /cannot report your own response/);
	let reportFirst = await postForm(`/story/${storyId}`, { story_id: String(storyId), comment_id: bobCommentId, intent: 'report', reason: 'Spam probe' }, carol);
	assert.equal(reportFirst.status, 303);
	assert.equal(reportFirst.res.headers.get('location'), `/story/${storyId}`);
	let reportDup = await postForm(`/story/${storyId}`, { story_id: String(storyId), comment_id: bobCommentId, intent: 'report', reason: 'again' }, carol);
	assert.equal(reportDup.status, 400);
	assert.match(reportDup.text, /already reported/);
	let carolReports = await fetch(base + '/workspace/reports', { headers: { Cookie: carol }, redirect: 'manual' });
	assert.equal(carolReports.status, 303);
	assert.equal(carolReports.headers.get('location'), '/workspace/stories');
	let reportsPage = await fetch(base + '/workspace/reports', { headers: { Cookie: ada } });
	assert.equal(reportsPage.status, 200);
	let reportsHtml = await reportsPage.text();
	assert(reportsHtml.includes('Spam probe'));
	assert(reportsHtml.includes('Notify bob comment probe'));
	assert(reportsHtml.includes('Carol'));
	assert(reportsHtml.includes('Actions'));
	const reportsQ = await (await fetch(base + '/workspace/reports?q=Spam', { headers: { Cookie: ada } })).text();
	assert(reportsQ.includes('Spam probe'));
	assert(reportsQ.includes('Search:'));
	const reportsQMiss = await (await fetch(base + '/workspace/reports?q=zzznomatch', { headers: { Cookie: ada } })).text();
	assert(!reportsQMiss.includes('Spam probe'));
	assert(reportsQMiss.includes('No reports match these filters.'));
	const reportsReporterMatch = await (await fetch(base + '/workspace/reports?reporter=carol', { headers: { Cookie: ada } })).text();
	assert(reportsReporterMatch.includes('Spam probe'));
	const reportsReporterMiss = await (await fetch(base + '/workspace/reports?reporter=ada', { headers: { Cookie: ada } })).text();
	assert(!reportsReporterMiss.includes('Spam probe'));
	const reportsAuthorMatch = await (await fetch(base + '/workspace/reports?author=bob', { headers: { Cookie: ada } })).text();
	assert(reportsAuthorMatch.includes('Spam probe'));
	const reportsAuthorMiss = await (await fetch(base + '/workspace/reports?author=ada', { headers: { Cookie: ada } })).text();
	assert(!reportsAuthorMiss.includes('Spam probe'));
	const reportsClamp = await (await fetch(base + '/workspace/reports?page=99', { headers: { Cookie: ada } })).text();
	assert(reportsClamp.includes('Spam probe'), 'out-of-range report page should clamp');
	let reportIdMatch = /name="report_id" value="(\d+)"/.exec(reportsHtml);
	assert(reportIdMatch, 'report id should render');
	let reportId1 = reportIdMatch[1];
	let dismissReport = await postForm('/workspace/reports', { report_id: reportId1, intent: 'dismiss' }, ada);
	assert.equal(dismissReport.status, 303);
	assert.equal(dismissReport.res.headers.get('location'), '/workspace/reports');
	let reportsOpen = await (await fetch(base + '/workspace/reports', { headers: { Cookie: ada } })).text();
	assert(reportsOpen.includes('No reports in this view.'));
	let reportsResolved = await (await fetch(base + '/workspace/reports?filter=resolved', { headers: { Cookie: ada } })).text();
	assert(reportsResolved.includes('Spam probe'));
	assert(reportsResolved.includes('Dismissed'));
	let reportSecond = await postForm(`/story/${storyId}`, { story_id: String(storyId), comment_id: bobCommentId, intent: 'report', reason: 'Hide probe' }, ada);
	assert.equal(reportSecond.status, 303);
	let reportsHtml2 = await (await fetch(base + '/workspace/reports', { headers: { Cookie: ada } })).text();
	let reportIdMatch2 = /name="report_id" value="(\d+)"/.exec(reportsHtml2);
	assert(reportIdMatch2, 'second report id should render');
	let hideReported = await postForm('/workspace/reports', { report_id: reportIdMatch2[1], intent: 'hide', return_href: '/workspace/reports?filter=all&q=Notify&reporter=carol' }, ada);
	assert.equal(hideReported.status, 303);
	assert.equal(hideReported.res.headers.get('location'), '/workspace/reports?filter=all&q=Notify&reporter=carol&updated=1', 'single report action should preserve filters');
	const hideReportedPage = await (await fetch(base + '/workspace/reports?filter=all&q=Notify&reporter=carol&updated=1', { headers: { Cookie: ada } })).text();
	assert(hideReportedPage.includes('Report updated.'));
	const storyModerated = await (await fetch(base + `/story/${storyId}`)).text();
	assert(!storyModerated.includes('Notify bob comment probe'), 'actioned report should hide comment');
	let reportsResolved2 = await (await fetch(base + '/workspace/reports?filter=resolved', { headers: { Cookie: ada } })).text();
	assert(reportsResolved2.includes('Actioned'));
	let badReport = await postForm('/workspace/reports', { report_id: '999999', intent: 'dismiss' }, ada);
	assert.equal(badReport.status, 400);
	assert.match(badReport.text, /Report not found/);
	let bulkReportEmpty = await postForm('/workspace/reports', { report_ids: '', intent: 'bulk_dismiss' }, ada);
	assert.equal(bulkReportEmpty.status, 400);
	assert.match(bulkReportEmpty.text, /Select at least one report/);
	let reportThird = await postForm(`/story/${storyId}`, { story_id: String(storyId), comment_id: commentIds.ada, intent: 'report', reason: 'Bulk dismiss probe' }, bob);
	assert.equal(reportThird.status, 303);
	const reportThirdHtml = await (await fetch(base + '/workspace/reports', { headers: { Cookie: ada } })).text();
	const reportThirdId = /name="report_id" value="(\d+)"/.exec(reportThirdHtml)?.[1];
	assert(reportThirdId, 'third report id should render');
	let bulkDismiss = await postForm('/workspace/reports', { report_ids: reportThirdId, intent: 'bulk_dismiss', return_href: '/workspace/reports?filter=resolved' }, ada);
	assert.equal(bulkDismiss.status, 303);
	assert.equal(bulkDismiss.res.headers.get('location'), '/workspace/reports?filter=resolved&bulk=done&count=1');
	const reportBulkDismissed = await (await fetch(base + '/workspace/reports?filter=resolved&bulk=done&count=1', { headers: { Cookie: ada } })).text();
	assert(reportBulkDismissed.includes('Updated 1 selected report.'));
	assert(reportBulkDismissed.includes('Bulk dismiss probe'));
	let reportFourth = await postForm(`/story/${storyId}`, { story_id: String(storyId), comment_id: commentIds.ada, intent: 'report', reason: 'Bulk hide probe' }, carol);
	assert.equal(reportFourth.status, 303);
	const reportFourthHtml = await (await fetch(base + '/workspace/reports', { headers: { Cookie: ada } })).text();
	const reportFourthId = /name="report_id" value="(\d+)"/.exec(reportFourthHtml)?.[1];
	assert(reportFourthId, 'fourth report id should render');
	let bulkHideReport = await postForm('/workspace/reports', { report_ids: reportFourthId, intent: 'bulk_hide' }, ada);
	assert.equal(bulkHideReport.status, 303);
	assert.equal(bulkHideReport.res.headers.get('location'), '/workspace/reports?bulk=done&count=1');
	const bulkHideReportPage = await (await fetch(base + '/workspace/reports?filter=resolved&bulk=done&count=1', { headers: { Cookie: ada } })).text();
	assert(bulkHideReportPage.includes('Bulk hide probe'));
	const storyAfterBulkReportHide = await (await fetch(base + `/story/${storyId}`)).text();
	assert(!storyAfterBulkReportHide.includes('thoughtful response'), 'bulk hide report should hide the comment');
	let restoreReportedComment = await postForm('/workspace/comments', { comment_id: commentIds.ada, intent: 'unhide' }, ada);
	assert.equal(restoreReportedComment.status, 303);
	const storyAfterReportRestore = await (await fetch(base + `/story/${storyId}`)).text();
	assert(storyAfterReportRestore.includes('thoughtful response'));

	// ---- Draft preview links ----
	const dave = await register('dave');
	let draftPreview = await postForm('/workspace/write', { id: '', intent: 'save', title: 'Private Draft', subtitle: 'Unlisted', tags: 'notes', body: '<p>Secret draft body</p>', cover_image: '' }, carol);
	assert.equal(draftPreview.status, 303);
	const shareDraftId = Number(/id=(\d+)/.exec(draftPreview.res.headers.get('location') || '')[1]);
	let previewLink = await postForm('/workspace/stories', { id: String(shareDraftId), filter: 'drafts', intent: 'preview_link' }, carol);
	assert.equal(previewLink.status, 303);
	const previewLoc = previewLink.res.headers.get('location') || '';
	assert.match(previewLoc, /^\/story\/\d+\?preview=[0-9a-f]+$/);
	let previewAgain = await postForm('/workspace/stories', { id: String(shareDraftId), filter: 'drafts', intent: 'preview_link' }, carol);
	assert.equal(previewAgain.res.headers.get('location'), previewLoc, 'preview token should be stable');
	let previewPage = await fetch(base + previewLoc);
	assert.equal(previewPage.status, 200);
	let previewHtml = await previewPage.text();
	assert(previewHtml.includes('Private Draft'));
	assert(previewHtml.includes('Secret draft body'));
	assert(previewHtml.includes('Shared draft preview'));
	const draftNoToken = await (await fetch(base + `/story/${shareDraftId}`)).text();
	assert(!draftNoToken.includes('Secret draft body'));
	const draftBadToken = await (await fetch(base + `/story/${shareDraftId}?preview=deadbeef`)).text();
	assert(!draftBadToken.includes('Secret draft body'));
	let davePreview = await postForm('/workspace/stories', { id: String(shareDraftId), filter: 'drafts', intent: 'preview_link' }, dave);
	assert.equal(davePreview.status, 400);
	assert.match(davePreview.text, /only edit your own stories/);

	// ---- Responsive image srcset in story HTML/cover ----
	let variantStory = await postForm('/workspace/write', {
		id: '', intent: 'publish', title: 'Variant Story', subtitle: 'Responsive images',
		tags: 'media', body: `<figure><img src="${bigJson.url}" alt="wide"></figure><p>Wide image body</p>`, cover_image: bigJson.url,
	}, ada);
	assert.equal(variantStory.status, 303);
	const variantStoryId = Number(/story\/(\d+)/.exec(variantStory.res.headers.get('location') || '')[1]);
	const variantHtml = await (await fetch(base + `/story/${variantStoryId}`)).text();
	assert(variantHtml.includes('_thumb.png 320w'));
	assert(variantHtml.includes('_medium.png 640w'));
	assert(variantHtml.includes('_large.png 1280w'));
	assert(variantHtml.includes('sizes="(min-width: 760px) 720px, 100vw"'));
	assert(/<img[^>]*alt="wide"[^>]*loading="lazy"/.test(variantHtml), 'story body images should lazy-load offscreen');
	assert(variantHtml.includes('decoding="async"'), 'story images should decode asynchronously');
	assert(variantHtml.includes('fetchpriority="high"'), 'story cover should load with high priority');
	const mediaRefs = await (await fetch(base + '/workspace/media?q=Blue%20cover', { headers: { Cookie: ada } })).text();
	assert(/Used in \d+ place/.test(mediaRefs));
	assert(mediaRefs.includes('Admin Edited Title'));

	// ---- Editorial notes: add, reply, resolve/reopen, permissions ----
	let notesBefore = await fetch(base + `/workspace/story/${reviewStoryId}/notes`, { headers: { Cookie: carol } });
	assert.equal(notesBefore.status, 200);
	assert((await notesBefore.text()).includes('Editorial notes'));
	let noteAdd = await postForm(`/workspace/story/${reviewStoryId}/notes`, { story_id: String(reviewStoryId), intent: 'add', body: 'Tighten the opening paragraph' }, carol);
	assert.equal(noteAdd.status, 303);
	assert.equal(noteAdd.res.headers.get('location'), `/workspace/story/${reviewStoryId}/notes`);
	const notesHtml1 = await (await fetch(base + `/workspace/story/${reviewStoryId}/notes`, { headers: { Cookie: carol } })).text();
	assert(notesHtml1.includes('Tighten the opening paragraph'));
	const noteIdMatch = /name="note_id" value="(\d+)"/.exec(notesHtml1);
	assert(noteIdMatch, 'note id should render');
	const noteId = noteIdMatch[1];
	let noteReply = await postForm(`/workspace/story/${reviewStoryId}/notes`, { story_id: String(reviewStoryId), parent_id: noteId, intent: 'reply', body: 'On it, will revise' }, bob);
	assert.equal(noteReply.status, 303);
	const notesHtml2 = await (await fetch(base + `/workspace/story/${reviewStoryId}/notes`, { headers: { Cookie: carol } })).text();
	assert(notesHtml2.includes('On it, will revise'));
	assert(notesHtml2.includes('note-reply-card'));
	let noteResolve = await postForm(`/workspace/story/${reviewStoryId}/notes`, { story_id: String(reviewStoryId), note_id: noteId, intent: 'resolve' }, bob);
	assert.equal(noteResolve.status, 303);
	const notesHtml3 = await (await fetch(base + `/workspace/story/${reviewStoryId}/notes`, { headers: { Cookie: carol } })).text();
	assert(notesHtml3.includes('Resolved'));
	assert(notesHtml3.includes('Reopen'));
	let noteReopen = await postForm(`/workspace/story/${reviewStoryId}/notes`, { story_id: String(reviewStoryId), note_id: noteId, intent: 'reopen' }, carol);
	assert.equal(noteReopen.status, 303);
	let noteDenied = await postForm(`/workspace/story/${reviewStoryId}/notes`, { story_id: String(reviewStoryId), intent: 'add', body: 'Sneaky note' }, dave);
	assert.equal(noteDenied.status, 400);
	assert.match(noteDenied.text, /Only the author or editors/);
	let notesEmpty = await postForm(`/workspace/story/${reviewStoryId}/notes`, { story_id: String(reviewStoryId), intent: 'add', body: '   ' }, carol);
	assert.equal(notesEmpty.status, 400);
	assert.match(notesEmpty.text, /Write a note first/);
	let auditNotes = await (await fetch(base + '/workspace/audit', { headers: { Cookie: ada } })).text();
	assert(auditNotes.includes('added a note'));
	assert(auditNotes.includes('replied to a note'));
	assert(auditNotes.includes('resolved a note'));
	assert(auditNotes.includes('reopened a note'));

	// ---- Co-authors and editorial assignment ----
	let teamPage = await fetch(base + `/workspace/story/${reviewStoryId}/team`, { headers: { Cookie: carol } });
	assert.equal(teamPage.status, 200);
	let teamHtml = await teamPage.text();
	assert(teamHtml.includes('Story team'));
	assert(teamHtml.includes('Carol'));
	let addCollab = await postForm(`/workspace/story/${reviewStoryId}/team`, { story_id: String(reviewStoryId), intent: 'add_collab', username: 'dave' }, carol);
	assert.equal(addCollab.status, 303);
	assert.equal(addCollab.res.headers.get('location'), `/workspace/story/${reviewStoryId}/team`);
	const teamWithDave = await (await fetch(base + `/workspace/story/${reviewStoryId}/team`, { headers: { Cookie: carol } })).text();
	assert(teamWithDave.includes('Dave'));
	const daveProfile = await (await fetch(base + '/u/dave')).text();
	assert(daveProfile.includes('Review Me'), 'co-authored story should appear on collaborator profile');
	let daveWrite = await fetch(base + `/workspace/write?id=${reviewStoryId}`, { headers: { Cookie: dave } });
	assert.equal(daveWrite.status, 200, 'co-author should open the editor');
	let daveAuto = await postForm('/api/autosave', { id: String(reviewStoryId), title: 'Review Me', subtitle: 'Coauthored revision', tags: 'review', body: '<p>First version</p>', cover_image: '' }, dave);
	assert.equal(daveAuto.status, 200, 'co-author should edit the story');
	const coauthoredStory = await (await fetch(base + `/story/${reviewStoryId}`)).text();
	assert(coauthoredStory.includes('Coauthored revision'));
	assert(coauthoredStory.includes('with Dave'));
	let daveLibrary = await (await fetch(base + '/workspace/stories?scope=mine&filter=all', { headers: { Cookie: dave } })).text();
	assert(daveLibrary.includes('Review Me'), 'co-authored story should appear in collaborator library');
	let daveAddCollab = await postForm(`/workspace/story/${reviewStoryId}/team`, { story_id: String(reviewStoryId), intent: 'add_collab', username: 'bob' }, dave);
	assert.equal(daveAddCollab.status, 400);
	assert.match(daveAddCollab.text, /Only the author or editors/);
	const userIdMatch = /name="intent" value="remove_collab" \/>\s*<input type="hidden" name="user_id" value="(\d+)"/.exec(teamWithDave)
		|| /name="user_id" value="(\d+)"/.exec(teamWithDave);
	assert(userIdMatch, 'collaborator user id should render');
	let removeCollab = await postForm(`/workspace/story/${reviewStoryId}/team`, { story_id: String(reviewStoryId), intent: 'remove_collab', user_id: userIdMatch[1] }, carol);
	assert.equal(removeCollab.status, 303);
	let daveAutoAfter = await postForm('/api/autosave', { id: String(reviewStoryId), title: 'Review Me', subtitle: 'Coauthored revision', tags: 'review', body: '<p>First version</p>', cover_image: '' }, dave);
	assert.equal(daveAutoAfter.status, 400);
	assert.match(daveAutoAfter.text, /only edit your own stories/);
	let assignBob = await postForm(`/workspace/story/${reviewStoryId}/team`, { story_id: String(reviewStoryId), intent: 'assign_editor', username: 'bob' }, bob);
	assert.equal(assignBob.status, 303);
	const teamAssigned = await (await fetch(base + `/workspace/story/${reviewStoryId}/team`, { headers: { Cookie: carol } })).text();
	assert(teamAssigned.includes('Assigned to Bob'));
	const adminStoriesAssigned = await (await fetch(base + '/workspace/stories', { headers: { Cookie: ada } })).text();
	assert(adminStoriesAssigned.includes('Assigned to Bob'));
	let assignNonStaff = await postForm(`/workspace/story/${reviewStoryId}/team`, { story_id: String(reviewStoryId), intent: 'assign_editor', username: 'dave' }, bob);
	assert.equal(assignNonStaff.status, 400);
	assert.match(assignNonStaff.text, /Editors must be staff/);
	let assignUnknown = await postForm(`/workspace/story/${reviewStoryId}/team`, { story_id: String(reviewStoryId), intent: 'assign_editor', username: 'ghostuser' }, bob);
	assert.equal(assignUnknown.status, 400);
	assert.match(assignUnknown.text, /User not found/);
	let unassign = await postForm(`/workspace/story/${reviewStoryId}/team`, { story_id: String(reviewStoryId), intent: 'unassign_editor' }, ada);
	assert.equal(unassign.status, 303);
	const teamUnassigned = await (await fetch(base + `/workspace/story/${reviewStoryId}/team`, { headers: { Cookie: carol } })).text();
	assert(teamUnassigned.includes('No editor assigned'));
	let assignMe = await postForm('/workspace/stories', { story_id: String(reviewStoryId), intent: 'assign_me' }, bob);
	assert.equal(assignMe.status, 303);
	const teamAssignedMe = await (await fetch(base + `/workspace/story/${reviewStoryId}/team`, { headers: { Cookie: carol } })).text();
	assert(teamAssignedMe.includes('Assigned to Bob'));
	const auditTeam = await (await fetch(base + '/workspace/audit', { headers: { Cookie: ada } })).text();
	assert(auditTeam.includes('added a co-author'));
	assert(auditTeam.includes('removed a co-author'));
	assert(auditTeam.includes('assigned an editor'));
	assert(auditTeam.includes('unassigned an editor'));

	// ---- Scheduled publishing state machine ----
	let schedDraft = await postForm('/workspace/write', { id: '', intent: 'save', title: 'Scheduled Story', subtitle: 'Timed release', tags: 'plan', body: '<p>Queued body</p>', cover_image: '' }, carol);
	assert.equal(schedDraft.status, 303);
	const schedId = Number(/id=(\d+)/.exec(schedDraft.res.headers.get('location') || '')[1]);
	let schedPast = await postForm('/workspace/write', { id: String(schedId), intent: 'schedule', title: 'Scheduled Story', subtitle: 'Timed release', tags: 'plan', body: '<p>Queued body</p>', cover_image: '', scheduled_at: '2020-01-01T00:00' }, carol);
	assert.equal(schedPast.status, 400);
	assert.match(schedPast.text, /future/);
	const futureLocal = new Date(Date.now() + 3600 * 1000).toISOString().slice(0, 16);
	let schedSet = await postForm('/workspace/write', { id: String(schedId), intent: 'schedule', title: 'Scheduled Story', subtitle: 'Timed release', tags: 'plan', body: '<p>Queued body</p>', cover_image: '', scheduled_at: futureLocal }, carol);
	assert.equal(schedSet.status, 303);
	assert.equal(schedSet.res.headers.get('location'), `/workspace/write?id=${schedId}`);
	const scheduledLib = await (await fetch(base + '/workspace/stories?scope=mine&filter=scheduled', { headers: { Cookie: carol } })).text();
	assert(scheduledLib.includes('Scheduled Story'));
	const homeBeforeDue = await (await fetch(base + '/')).text();
	assert(!homeBeforeDue.includes('Scheduled Story'), 'scheduled story should not be published before due time');
	let schedCancel = await postForm('/workspace/write', { id: String(schedId), intent: 'unschedule', title: 'Scheduled Story', subtitle: 'Timed release', tags: 'plan', body: '<p>Queued body</p>', cover_image: '', scheduled_at: futureLocal }, carol);
	assert.equal(schedCancel.status, 303);
	const draftAfterCancel = await (await fetch(base + '/workspace/stories?scope=mine&filter=drafts', { headers: { Cookie: carol } })).text();
	assert(draftAfterCancel.includes('Scheduled Story'));
	const soonLocal = new Date(Date.now() + 1000).toISOString().slice(0, 19);
	let schedSoon = await postForm('/workspace/write', { id: String(schedId), intent: 'schedule', title: 'Scheduled Story', subtitle: 'Timed release', tags: 'plan', body: '<p>Queued body</p>', cover_image: '', scheduled_at: soonLocal }, carol);
	assert.equal(schedSoon.status, 303);
	await sleep(1400);
	await fetch(base + '/');
	const schedPublic = await fetch(base + `/story/${schedId}`);
	assert.equal(schedPublic.status, 200);
	const schedHtml = await schedPublic.text();
	assert(schedHtml.includes('Scheduled Story'));
	assert(schedHtml.includes('Queued body'));
	const scheduledAudit = await (await fetch(base + '/workspace/audit', { headers: { Cookie: ada } })).text();
	assert(scheduledAudit.includes('scheduled story'));
	assert(scheduledAudit.includes('unscheduled story'));

	// ---- Tag management: search, rename, merge, delete guard ----
	let tagStory = await postForm('/workspace/write', { id: '', intent: 'publish', title: 'Tag Admin Probe', subtitle: 'Tags', tags: 'tagprobe', body: '<p>Tag body</p>', cover_image: '' }, ada);
	assert.equal(tagStory.status, 303);
	// Pinning: staff-only, pinned stories lead the public home with a marker.
	const pinStoryId = Number(/\/story\/(\d+)/.exec(tagStory.res.headers.get('location') || '')[1]);
	let pinDenied = await postForm('/workspace/stories', { story_id: String(pinStoryId), intent: 'pin', return_href: '/workspace/stories' }, carol);
	assert.equal(pinDenied.status, 403, 'non-staff should not pin stories');
	let pinRes = await postForm('/workspace/stories', { story_id: String(pinStoryId), intent: 'pin', return_href: '/workspace/stories?scope=mine' }, ada);
	assert.equal(pinRes.status, 303);
	assert.equal(pinRes.res.headers.get('location'), '/workspace/stories?scope=mine&pinned=1');
	assert(Number(queryDb(`SELECT pinned_at FROM stories WHERE id = ${pinStoryId}`)) > 0, 'pin should set pinned_at');
	const pinnedHome = await (await fetch(base + '/')).text();
	const pinIndex = pinnedHome.indexOf('Tag Admin Probe');
	const homePinnedBefore = pinnedHome.indexOf('story-pin');
	assert(pinIndex > 0 && homePinnedBefore > 0 && homePinnedBefore < pinIndex, 'pinned story should lead home with a pinned marker');
	const pinnedAdmin = await (await fetch(base + '/workspace/stories', { headers: { Cookie: ada } })).text();
	assert(pinnedAdmin.includes('Unpin from home') && pinnedAdmin.includes('status-pinned'), 'workspace should expose pin state and toggle');
	let unpinRes = await postForm('/workspace/stories', { story_id: String(pinStoryId), intent: 'unpin', return_href: '/workspace/stories' }, ada);
	assert.equal(unpinRes.status, 303);
	assert.equal(unpinRes.res.headers.get('location'), '/workspace/stories?unpinned=1');
	assert.equal(Number(queryDb(`SELECT pinned_at FROM stories WHERE id = ${pinStoryId}`)), 0, 'unpin should clear pinned_at');
	// Pages: simple staff-managed title + rich text; slug manifest feeds the home Manifesto section.
	const deniedPages = await fetch(base + '/workspace/pages', { headers: { Cookie: carol }, redirect: 'manual' });
	assert.equal(deniedPages.status, 303, 'non-staff cannot open pages workspace');
	assert.equal(deniedPages.headers.get('location'), '/workspace/stories');
	const deniedPagePost = await postForm('/workspace/pages', { id: '', slug: 'manifest', title: 'Nope', body: '<p>Nope</p>', intent: 'publish' }, carol);
	assert.equal(deniedPagePost.status, 303, 'non-staff page writes are redirected by the staff guard');
	let pageBad = await postForm('/workspace/pages', { id: '', slug: 'manifest', title: '', excerpt: '', body: '<p><br></p>', intent: 'publish' }, ada);
	assert.equal(pageBad.status, 400);
	assert.match(pageBad.text, /Add a title before publishing/);
	let pageSave = await postForm('/workspace/pages', { id: '', slug: 'manifest', title: '慢一点写，大声一点想。', excerpt: 'Muninn 的编辑宣言', body: '<p>写作不是把想法倒进一个容器。</p><h2>我们相信</h2><blockquote>慢一点读。</blockquote><script>alert(1)</script>', intent: 'publish' }, ada);
	assert.equal(pageSave.status, 303);
	const pageLocation = pageSave.res.headers.get('location') || '';
	const pageId = Number(/id=(\d+)/.exec(pageLocation)?.[1] || 0);
	assert(pageId > 0 && pageLocation.endsWith(`id=${pageId}&saved=1`), 'page save should redirect back to the editor');
	assert.equal(queryDb(`SELECT status || '|' || slug FROM pages WHERE id = ${pageId}`), 'published|manifest');
	const storedPageBody = queryDb(`SELECT body FROM pages WHERE id = ${pageId}`);
	assert(!storedPageBody.includes('<script'), 'page body should be sanitized before storage');
	const publicPage = await fetch(base + '/p/manifest');
	assert.equal(publicPage.status, 200);
	const publicPageHtml = await publicPage.text();
	assert(publicPageHtml.includes('慢一点写，大声一点想。') && publicPageHtml.includes('写作不是把想法倒进一个容器。'), 'public page should render title and body');
	assert(!publicPageHtml.includes('<script>alert'), 'public page must not emit stored scripts');
	const missingPage = await fetch(base + '/p/no-such-page');
	assert.equal(missingPage.status, 404);
	const manifestHome = await (await fetch(base + '/')).text();
	assert(manifestHome.includes('manifesto-strip') && manifestHome.includes('慢一点写，大声一点想。') && manifestHome.includes('/p/manifest'), 'published manifest page should populate the home Manifesto section');
	const storyWithManifest = await (await fetch(base + `/story/${storyId}`)).text();
	assert(storyWithManifest.includes('story-manifesto') && storyWithManifest.includes('慢一点写，大声一点想。') && storyWithManifest.includes('/p/manifest'), 'published manifest page should also render at the bottom of story pages');
	const pagesAdmin = await (await fetch(base + '/workspace/pages', { headers: { Cookie: ada } })).text();
	assert(pagesAdmin.includes('慢一点写，大声一点想。') && pagesAdmin.includes('Manifesto') && pagesAdmin.includes('/p/manifest'), 'pages workspace should list the manifest page');
	const pageEdit = await (await fetch(base + `/workspace/pages?id=${pageId}`, { headers: { Cookie: ada } })).text();
	assert(pageEdit.includes('data-editor-form') && pageEdit.includes('data-editor-content') && pageEdit.includes('data-editor-source') && pageEdit.includes('慢一点写，大声一点想。'), 'page editor should reuse the write rich text editor');
	let pageDup = await postForm('/workspace/pages', { id: '', slug: 'manifest', title: 'Duplicate', body: '<p>Duplicate</p>', intent: 'publish' }, ada);
	assert.equal(pageDup.status, 400);
	assert.match(pageDup.text, /already used/);
	let pageDraft = await postForm('/workspace/pages', { id: String(pageId), slug: 'manifest', title: '慢一点写，大声一点想。', excerpt: '', body: '<p>updated draft</p>', intent: 'save_draft' }, ada);
	assert.equal(pageDraft.status, 303);
	assert.equal(queryDb(`SELECT status FROM pages WHERE id = ${pageId}`), 'draft');
	assert.equal((await fetch(base + '/p/manifest')).status, 404, 'draft page should not be public');
	assert(!(await (await fetch(base + '/')).text()).includes('manifesto-strip'), 'draft manifest page should hide the home manifesto');
	let pageRepublish = await postForm('/workspace/pages', { id: String(pageId), slug: 'manifest', title: '慢一点写，大声一点想。', excerpt: 'Muninn 的编辑宣言', body: '<p>re-published</p>', intent: 'publish' }, ada);
	assert.equal(pageRepublish.status, 303);
	assert((await (await fetch(base + '/p/manifest')).text()).includes('re-published'));
	let pageDelete = await postForm('/workspace/pages', { id: String(pageId), intent: 'delete' }, ada);
	assert.equal(pageDelete.status, 303);
	assert.equal(pageDelete.res.headers.get('location'), '/workspace/pages?deleted=1');
	assert.equal((await fetch(base + '/p/manifest')).status, 404, 'deleted page should disappear');
	let tagListHtml = await (await fetch(base + '/workspace/tags', { headers: { Cookie: ada } })).text();
	assert(tagListHtml.includes('tagprobe'));
	assert(tagListHtml.includes('Rename'));
	const tagSearchPage = await (await fetch(base + '/workspace/tags?q=tagprobe', { headers: { Cookie: ada } })).text();
	assert(tagSearchPage.includes('tagprobe'));
	assert(tagSearchPage.includes('name="description"') && tagSearchPage.includes('Save description'), 'admin tags should expose description editing');
	const tagSearchMiss = await (await fetch(base + '/workspace/tags?q=zzznomatch', { headers: { Cookie: ada } })).text();
	assert(!tagSearchMiss.includes('tagprobe'));
	assert(tagSearchMiss.includes('No tags match this search.'));
	const daveTags = await fetch(base + '/workspace/tags', { headers: { Cookie: dave }, redirect: 'manual' });
	assert.equal(daveTags.status, 303);
	assert.equal(daveTags.headers.get('location'), '/workspace/stories');
	const tagIdMatch = /name="tag_id" value="(\d+)"/.exec(tagSearchPage);
	assert(tagIdMatch, 'tag id should render');
	let renameTagRes = await postForm('/workspace/tags', { tag_id: tagIdMatch[1], intent: 'rename', new_name: 'Tag Probe Renamed' }, ada);
	assert.equal(renameTagRes.status, 303);
	assert.equal(renameTagRes.res.headers.get('location'), '/workspace/tags?updated=1');
	const renamedPage = await (await fetch(base + '/workspace/tags?q=Tag%20Probe', { headers: { Cookie: ada } })).text();
	assert(renamedPage.includes('Tag Probe Renamed'));
	assert(renamedPage.includes('tag-probe-renamed'));
	let renameConflict = await postForm('/workspace/tags', { tag_id: tagIdMatch[1], intent: 'rename', new_name: 'writing' }, ada);
	assert.equal(renameConflict.status, 400);
	assert.match(renameConflict.text, /already exists/);
	let mergeTagRes = await postForm('/workspace/tags', { tag_id: tagIdMatch[1], intent: 'merge', target_slug: 'writing' }, ada);
	assert.equal(mergeTagRes.status, 303);
	const mergedTagPage = await (await fetch(base + '/workspace/tags?q=tag-probe-renamed', { headers: { Cookie: ada } })).text();
	assert(mergedTagPage.includes('No tags match this search.'));
	const writingPage = await (await fetch(base + '/workspace/tags?q=writing', { headers: { Cookie: ada } })).text();
	const writingId = /name="tag_id" value="(\d+)"/.exec(writingPage)?.[1];
	assert(writingId, 'writing tag id should render');
	let deleteInUse = await postForm('/workspace/tags', { tag_id: writingId, intent: 'delete' }, ada);
	assert.equal(deleteInUse.status, 400);
	assert.match(deleteInUse.text, /still in use/);
	let badTagMerge = await postForm('/workspace/tags', { tag_id: tagIdMatch[1], intent: 'merge', target_slug: 'zzzmissing' }, ada);
	assert.equal(badTagMerge.status, 400);
	assert.match(badTagMerge.text, /Target tag not found|Tag not found/);
	// Public tag detail pages + tag descriptions.
	const securityTagPage = await (await fetch(base + '/tag/security')).text();
	assert(securityTagPage.includes('Stories tagged #Security on Muninn.'), 'tag page should fall back to a sensible description');
	const tagPageMissing = await fetch(base + '/tag/zzz-not-a-tag');
	assert.equal(tagPageMissing.status, 200);
	const tagPageMissingHtml = await tagPageMissing.text();
	assert(tagPageMissingHtml.includes('Topic not found'));
	assert(tagPageMissingHtml.includes('There is no topic named #zzz-not-a-tag yet.'));
	const tagDesc = 'Essays on craft, process, and thoughtful writing.';
	let describeTag = await postForm('/workspace/tags', { tag_id: writingId, intent: 'describe', description: tagDesc }, ada);
	assert.equal(describeTag.status, 303);
	assert.equal(describeTag.res.headers.get('location'), '/workspace/tags?updated=1');
	let describeTagReturn = await postForm('/workspace/tags', { tag_id: writingId, intent: 'describe', description: tagDesc, return_href: '/workspace/tags?q=writing' }, ada);
	assert.equal(describeTagReturn.status, 303);
	assert.equal(describeTagReturn.res.headers.get('location'), '/workspace/tags?q=writing&updated=1', 'tag action should preserve search');
	const describeTagReturnPage = await (await fetch(base + '/workspace/tags?q=writing&updated=1', { headers: { Cookie: ada } })).text();
	assert(describeTagReturnPage.includes('Tags updated.'));
	assert(describeTagReturnPage.includes(tagDesc));
	let describeTooLong = await postForm('/workspace/tags', { tag_id: writingId, intent: 'describe', description: 'x'.repeat(241) }, ada);
	assert.equal(describeTooLong.status, 400);
	assert.match(describeTooLong.text, /Tag description is too long/);
	let describeBadTag = await postForm('/workspace/tags', { tag_id: '999999', intent: 'describe', description: 'Nope' }, ada);
	assert.equal(describeBadTag.status, 400);
	assert.match(describeBadTag.text, /Tag not found/);
	const describedAdmin = await (await fetch(base + '/workspace/tags?q=writing', { headers: { Cookie: ada } })).text();
	assert(describedAdmin.includes(tagDesc), 'admin tag row should keep the saved description');
	const writingTagPage = await fetch(base + '/tag/writing');
	assert.equal(writingTagPage.status, 200);
	const writingTagHtml = await writingTagPage.text();
	assert(writingTagHtml.includes(tagDesc), 'public tag page should show the saved description');
	assert(writingTagHtml.includes('Tag Admin Probe'), 'merged story should appear on the target tag page');
	assert(writingTagHtml.includes('published stories') || writingTagHtml.includes('published story'));
	assert(writingTagHtml.includes('tag-sort-link'), 'tag page should expose sort controls');
	const writingTagPopular = await (await fetch(base + '/tag/writing?sort=popular')).text();
	assert(writingTagPopular.includes('Tag Admin Probe'));
	const writingTagUpper = await (await fetch(base + '/tag/WRITING')).text();
	assert(writingTagUpper.includes(tagDesc), 'tag page lookup should be case-insensitive');
	const tagSitemap = await (await fetch(base + '/sitemap.xml')).text();
	assert(tagSitemap.includes('/tag/writing'), 'sitemap should include public tag pages');
	const tagAudit = await (await fetch(base + '/workspace/audit', { headers: { Cookie: ada } })).text();
	assert(tagAudit.includes('renamed tag'));
	assert(tagAudit.includes('merged tags'));
	assert(tagAudit.includes('updated tag description'));

	// ---- Global comments toggle hides UI and rejects new responses ----
	const anonStoryHtml = await (await fetch(base + `/story/${storyId}`)).text();
	assert(!anonStoryHtml.includes('<div class="story-react"') && !anonStoryHtml.includes('<button class="clap-btn"') && !anonStoryHtml.includes('<button class="bookmark-btn"'), 'signed-out story page should hide clap and bookmark controls');
	const enabledStoryHtml = await (await fetch(base + `/story/${storyId}`, { headers: { Cookie: ada } })).text();
	assert(/<section[^>]*class="comments"/.test(enabledStoryHtml), 'comments section should be visible while enabled');
	assert(!enabledStoryHtml.includes('<huginn-if'), 'SSR-only story page should not emit conditional wrappers');
	let disableComments = await postForm('/workspace/settings/general', { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', prefetch_enabled: '1', registration_mode: 'open' }, ada);
	assert.equal(disableComments.status, 303);
	const disabledStoryHtml = await (await fetch(base + `/story/${storyId}`, { headers: { Cookie: ada } })).text();
	assert(!/<section[^>]*class="comments"/.test(disabledStoryHtml), 'disabled comments should omit the comments section');
	assert(disabledStoryHtml.includes('clap-btn'), 'disabling comments should keep claps');
	const disabledAdminHtml = await (await fetch(base + '/workspace/overview', { headers: { Cookie: ada } })).text();
	assert(disabledAdminHtml.includes('Comments are disabled site-wide'), 'admin dashboard should note disabled comments');
	const disabledModHtml = await (await fetch(base + '/workspace/comments', { headers: { Cookie: ada } })).text();
	assert(disabledModHtml.includes('Comments are disabled site-wide'), 'comment moderation should note disabled comments');
	let blockedComment = await postForm(`/story/${storyId}`, { story_id: String(storyId), parent_id: '0', body: 'Should not post while disabled' }, ada);
	assert.equal(blockedComment.status, 400);
	assert.match(blockedComment.text, /Comments are disabled/);
	const stillDisabled = await (await fetch(base + `/story/${storyId}`)).text();
	assert(!stillDisabled.includes('Should not post while disabled'), 'disabled comments must not persist new responses');
	let reenableComments = await postForm('/workspace/settings/general', { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', comments_enabled: '1', prefetch_enabled: '1', registration_mode: 'open' }, ada);
	assert.equal(reenableComments.status, 303);
	const reenabledStoryHtml = await (await fetch(base + `/story/${storyId}`)).text();
	assert(/<section[^>]*class="comments"/.test(reenabledStoryHtml), 'comments should reappear once re-enabled');

	// ---- Global claps toggle hides UI and rejects new claps ----
	let disableClaps = await postForm('/workspace/settings/general', { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', comments_enabled: '1', claps_enabled: '0', prefetch_enabled: '1', registration_mode: 'open' }, ada);
	assert.equal(disableClaps.status, 303);
	const clapsOffStory = await (await fetch(base + `/story/${storyId}`, { headers: { Cookie: ada } })).text();
	assert(!clapsOffStory.includes('clap-btn') && clapsOffStory.includes('bookmark-btn'), 'disabling claps should hide clap controls but keep bookmarking');
	let blockedClap = await clapPost({ story_id: String(storyId), count: '1' }, ada);
	assert.equal(blockedClap.status, 400);
	assert.match(blockedClap.text, /Claps are disabled/);
	let enableClaps = await postForm('/workspace/settings/general', { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', comments_enabled: '1', claps_enabled: '1', prefetch_enabled: '1', registration_mode: 'open' }, ada);
	assert.equal(enableClaps.status, 303);
	const clapsOnStory = await (await fetch(base + `/story/${storyId}`, { headers: { Cookie: ada } })).text();
	assert(clapsOnStory.includes('clap-btn'), 'claps should reappear once re-enabled');

	// ---- Link prefetch control (SSR marker read by Huginn.load) ----
	let disablePrefetch = await postForm('/workspace/settings/general', { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', comments_enabled: '1', registration_mode: 'open' }, ada);
	assert.equal(disablePrefetch.status, 303);
	const prefetchOffHome = await (await fetch(base + '/')).text();
	assert(prefetchOffHome.includes('data-huginn-prefetch="off"'), 'disabled prefetch should emit data-huginn-prefetch=off');
	assert(!prefetchOffHome.includes('data-huginn-prefetch="on"'), 'disabled prefetch should not emit on');
	let enablePrefetch = await postForm('/workspace/settings/general', { site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '', comments_enabled: '1', prefetch_enabled: '1', registration_mode: 'open' }, ada);
	assert.equal(enablePrefetch.status, 303);
	const prefetchOnAgainHome = await (await fetch(base + '/')).text();
	assert(prefetchOnAgainHome.includes('data-huginn-prefetch="on"'), 'prefetch should re-enable from settings');

	// ---- Orphan upload cleanup (old unreferenced files; referenced ones survive) ----
	const uploadsDir = path.join(tmp, 'uploads');
	const orphan = path.join(uploadsDir, 'orphan.png');
	fs.writeFileSync(orphan, png);
	const old = new Date(Date.now() - 3 * 24 * 3600 * 1000);
	fs.utimesSync(orphan, old, old);
	const referenced = path.join(uploadsDir, path.basename(upJson.url));
	assert(fs.existsSync(referenced));
	process.env.MUNINN_SITE_NAME = 'Muninn Test Site';
	process.env.MUNINN_PREFETCH_ENABLED = '0';
	await restartServer();
	const customHome = await (await fetch(base + '/')).text();
	assert(customHome.includes('Muninn Test Site'), 'MUNINN_SITE_NAME should override the site brand');
	assert(customHome.includes('data-huginn-prefetch="off"'), 'MUNINN_PREFETCH_ENABLED=0 should disable prefetch');
	const customHealth = await (await fetch(base + '/healthz')).json();
	assert.equal(customHealth.site, 'Muninn Test Site');
	delete process.env.MUNINN_SITE_NAME;
	delete process.env.MUNINN_PREFETCH_ENABLED;
	assert(!fs.existsSync(orphan), 'old unreferenced upload should be pruned');
	assert(fs.existsSync(referenced), 'referenced upload must be kept');

	await stopServer();
	console.log('api smoke: OK');
} finally {
	await stopServer();
	fs.rmSync(tmp, { recursive: true, force: true });
}
