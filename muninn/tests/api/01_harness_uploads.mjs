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
	assert(!/<link[^>]*href="\/theme-packages\/workspace\.css/.test(homeHtmlHead), 'public pages should not load the workspace-only stylesheet');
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

