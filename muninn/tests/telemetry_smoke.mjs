// Telemetry smoke test: in-process collector API + Huginn Trace explorer UI.
// Usage: node tests/telemetry_smoke.mjs [server_bin]
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert';

const serverBin = path.resolve(process.argv[2] || './build/app');
const shotDir = process.argv[3] ? path.resolve(process.argv[3]) : '';
if (shotDir) fs.mkdirSync(shotDir, { recursive: true });
const port = 18700 + Math.floor(Math.random() * 60);
const cdpPort = 9380 + Math.floor(Math.random() * 20);
const base = `http://127.0.0.1:${port}`;
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'muninn-telemetry-smoke-'));
const env = { ...process.env, MUNINN_CONFIG: path.join(tmp, 'muninn.toml'), MUNINN_TELEMETRY: '1' };
const helium = process.env.HELIUM_BIN || '/Applications/Helium.app/Contents/MacOS/Helium';
const sleep = ms => new Promise(r => setTimeout(r, ms));

function cookieOf(res) {
	const list = typeof res.headers.getSetCookie === 'function' ? res.headers.getSetCookie() : [res.headers.get('set-cookie') || ''];
	const raw = list.find(x => x && x.includes('muninn_session=')) || '';
	const m = /muninn_session=([^;]+)/.exec(raw);
	return m ? `muninn_session=${m[1]}` : '';
}
async function postForm(p, fields, cookie = '') {
	const body = new URLSearchParams();
	for (const [k, v] of Object.entries(fields)) body.append(k, v);
	const res = await fetch(base + p, { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', ...(cookie ? { Cookie: cookie } : {}) }, body: body.toString(), redirect: 'manual' });
	return { res, status: res.status, text: await res.text(), cookie: cookieOf(res) };
}

let server = null;
let browser = null;
let ws = null;
try {
	server = spawn(serverBin, [String(port)], { cwd: tmp, env, stdio: 'ignore' });
	for (let i = 0; i < 80; i++) { try { if ((await fetch(base + '/')).ok) break; } catch {} await sleep(100); }
	const setup = await postForm('/setup', {
		site_name: 'Telemetry Site', base_url: '', db_path: '', uploads_dir: 'uploads', storage_backend: 'filesystem',
		s3_endpoint: '', s3_bucket: '', s3_region: '', s3_access_key: '', s3_secret_key: '', s3_prefix: '',
		admin_username: 'ada', admin_display_name: 'Ada Lovelace', admin_password: 'secret12',
	});
	assert.equal(setup.status, 303);
	const ada = setup.cookie;

	const unauth = await fetch(base + '/workspace/settings/telemetry/data', { redirect: 'manual' });
	assert.equal(unauth.status, 303, 'telemetry API must require sign-in');
	const pageRes = await fetch(base + '/workspace/settings/telemetry', { headers: { Cookie: ada } });
	assert.equal(pageRes.status, 200);
	const pageHtml = await pageRes.text();
	assert(pageHtml.includes('data-telemetry-ui="1"'), 'telemetry page should mount the lazy UI hook');
	assert(pageHtml.includes('data-enabled="1"'), 'telemetry enabled state should be rendered');
	assert(pageHtml.includes('/workspace/settings/telemetry/data'), 'telemetry endpoint should be in page data');

	// Generate requests + nested spans.
	await (await fetch(base + '/')).text();
	const auto = await postForm('/api/autosave', { id: '', title: 'Telemetry Story', subtitle: 'Dek', tags: 'telemetry', body: '<p>hello</p>', cover_image: '' }, ada);
	const sid = JSON.parse(auto.text).id;
	await postForm('/workspace/write', { id: String(sid), intent: 'publish', title: 'Telemetry Story', subtitle: 'Dek', tags: 'telemetry', body: '<p>hello</p>', cover_image: '' }, ada);
	const home = await fetch(base + '/');
	assert.match(home.headers.get('x-huginn-trace-id') || '', /^[0-9a-f]{16}$/, 'responses should expose trace id when telemetry is enabled');
	await (await fetch(base + '/story/' + sid, { headers: { Cookie: ada } })).text();
	const attributed = await fetch(base + '/story/' + sid, {
		headers: { Cookie: ada, 'X-Huginn-Interaction': 'click:story.open', 'X-Huginn-Interaction-Context': 'story=' + sid },
	});
	assert.equal(attributed.status, 200);
	// Dev HMR endpoints must never be traced (long-lived SSE roots would leak orphan child spans).
	await fetch(base + '/__huginn_hmr', { redirect: 'manual' }).then(r => r.text()).catch(() => {});

	const dataRes = await fetch(base + '/workspace/settings/telemetry/data', { headers: { Cookie: ada } });
	assert.equal(dataRes.status, 200);
	assert.match(dataRes.headers.get('content-type') || '', /application\/json/);
	const data = await dataRes.json();
	assert.equal(data.enabled, true);
	assert(data.total_spans > 5, 'spans should be collected');
	assert(data.ops && Object.values(data.ops).includes('GET /'), 'route op should be registered');
	assert(!Object.values(data.ops).some(op => String(op).includes('/__huginn_')), 'dev HMR endpoints should be skipped');
	assert(data.ops && Object.values(data.ops).includes('theme.render'), 'theme render span should be registered');
	assert(data.ops && Object.values(data.ops).includes('db.feed_query'), 'feed query span should be registered');
	assert(data.ops && Object.values(data.ops).includes('db.get_story'), 'story query span should be registered');
	assert(data.edges.length > 3, 'topology edges should be aggregated');
	const edge = data.edges.find(e => e.op && data.ops[e.op] === 'theme.render');
	assert(edge && edge.count > 0 && edge.p99_ns > 0, 'edge histograms should be populated');
	assert(data.spans.some(s => s.parent && s.parent_op), 'child spans should carry parent ids');
	assert(data.spans.some(s => s.op && data.ops[s.op] === 'GET /story/:id'), 'story route should normalize to :id');
	const attributedSpan = data.spans.find(s => s.origin === 'click:story.open');
	assert(attributedSpan, 'request interaction origin should be recorded on the root span');
	assert.equal(attributedSpan.parent, 0, 'origin should be on the root span');
	assert(String(attributedSpan.context || '').includes('story=' + sid), 'interaction context should be recorded');
	assert(String(attributedSpan.context || '').includes('user=1'), 'downstream annotations should be appended to trace context');

	// UI: headless browser loads the Huginn telemetry page and renders topology/trace/waterfall.
	browser = spawn(helium, ['--headless=new', '--disable-gpu', '--no-sandbox', '--disable-dev-shm-usage', `--remote-debugging-port=${cdpPort}`,
		`--user-data-dir=${path.join(tmp, 'profile')}`, '--no-first-run', '--no-default-browser-check', '--window-size=1440,1000', 'about:blank'], { stdio: 'ignore' });
	let target;
	for (let i = 0; i < 80 && !target; i++) {
		try { target = (await (await fetch(`http://127.0.0.1:${cdpPort}/json/list`)).json()).find(t => t.type === 'page'); } catch {}
		if (!target) await sleep(100);
	}
	assert(target, 'browser should expose a CDP target');
	ws = new WebSocket(target.webSocketDebuggerUrl);
	await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
	let seq = 0;
	const pending = new Map();
	const errors = [];
	ws.onmessage = ev => {
		const m = JSON.parse(ev.data);
		if (m.id && pending.has(m.id)) { const p = pending.get(m.id); pending.delete(m.id); m.error ? p.reject(new Error(JSON.stringify(m.error))) : p.resolve(m.result); }
		else if (m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.text);
	};
	const send = (method, params = {}) => new Promise((resolve, reject) => { const id = ++seq; pending.set(id, { resolve, reject }); ws.send(JSON.stringify({ id, method, params })); });
	const ev = async expression => {
		const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
		if (r.exceptionDetails) throw new Error('eval: ' + JSON.stringify(r.exceptionDetails));
		return r.result.value;
	};
	const wait = async (expr, timeout = 9000) => {
		const t = Date.now();
		while (Date.now() - t < timeout) { try { if (await ev(expr)) return; } catch {} await sleep(100); }
		throw new Error('timeout: ' + expr);
	};
	await send('Page.enable'); await send('Runtime.enable');
	await send('Network.enable');
	const cookieVal = (/muninn_session=([^;]+)/.exec(ada) || [])[1] || '';
	const shot = async name => { if (!shotDir) return; const r = await send('Page.captureScreenshot', { format: 'png', fromSurface: true, captureBeyondViewport: false }); fs.writeFileSync(path.join(shotDir, name + '.png'), Buffer.from(r.data, 'base64')); };
	await send('Network.setCookie', { name: 'muninn_session', value: cookieVal, url: base + '/', httpOnly: true, sameSite: 'Lax' });
	await send('Page.navigate', { url: base + '/workspace/settings/telemetry' });
	await wait(`!!document.querySelector('#telemetry-app[data-telemetry-ui="1"]') && document.querySelectorAll('.telemetry-trace-row').length > 0 && document.querySelectorAll('.telemetry-wf-row').length > 0`, 9000);
	await wait(`document.readyState === 'complete'`, 3000);
	await sleep(250);
	assert(await ev(`Array.from(document.querySelectorAll('.telemetry-trace-row')).some(e => e.textContent.includes('/'))`), 'trace list should show route ops');
	assert(await ev(`Array.from(document.querySelectorAll('.telemetry-trace-row')).some(e => e.textContent.includes('click:story.open'))`), 'trace list should show interaction origin chips');
	assert(await ev(`!!document.querySelector('.telemetry-detail-head .telemetry-status-chip') && document.querySelectorAll('.telemetry-wf-row .telemetry-wf-bar').length > 0`), 'trace detail should render status and waterfall bars');
	// Click a waterfall span -> inspector shows span timing details.
	await ev(`document.querySelector('.telemetry-wf-row').dispatchEvent(new MouseEvent('click', { bubbles: true }))`);
	await wait(`document.querySelector('.telemetry-inspector-body')?.textContent.includes('duration')`, 3000);
	await shot('trace_explorer');
	await wait(`document.querySelector('.telemetry-inspector-body')?.textContent.includes('p50')`, 3000);
	// Expand/collapse control on a parent span if present.
	if (await ev(`!!document.querySelector('.telemetry-wf-toggle:not(.is-empty)')`)) {
		await ev(`document.querySelector('.telemetry-wf-toggle:not(.is-empty)').click()`);
		await sleep(80);
		assert(await ev(`document.querySelectorAll('.telemetry-wf-row').length > 0`), 'collapsing a span should keep the tree usable');
	}
	// Switch to topology tab -> graph + edge inspector render.
	await ev(`document.querySelector('[data-tm="tab-topology"]').click()`);
	await wait(`!document.querySelector('[data-tm="view-topology"]').hidden && document.querySelectorAll('.telemetry-topology svg .tm-edge').length > 0 && document.querySelectorAll('.telemetry-edge-row').length > 1`, 3000);
	assert(await ev(`document.querySelector('.telemetry-topology svg .tm-node')?.textContent?.length > 0`), 'topology nodes should render');
	await ev(`document.querySelector('.telemetry-topology svg .tm-edge').dispatchEvent(new MouseEvent('click', { bubbles: true }))`);
	await wait(`document.querySelector('[data-tm="topology-inspector"]')?.textContent.includes('p50')`, 3000);
	await shot('topology');
	// Pause/resume toggle works.
	await ev(`document.querySelector('[data-tm="toggle-pause"]').click()`);
	assert(await ev(`document.querySelector('[data-tm="status"]').textContent === 'paused'`), 'pause should stop refresh label');
	await ev(`document.querySelector('[data-tm="toggle-pause"]').click()`);
	// Browser click attribution: a click on a data-ui-id element labels the fetch it triggers.
	await ev(`(() => {
		const btn = document.createElement('button');
		btn.type = 'button';
		btn.setAttribute('data-ui-id', 'test.attrib');
		btn.setAttribute('data-ui-context', 'story=42');
		btn.style.display = 'none';
		document.body.appendChild(btn);
		btn.addEventListener('click', () => {
			window.__attribFetch = fetch('/workspace/settings/telemetry', { headers: { 'X-Huginn-Fragment': '1' } }).then(() => true);
		});
		btn.click();
	})()`);
	await wait(`window.__attribFetch`, 4000);
	await sleep(150);
	const attribTrace = await ev(`fetch('/workspace/settings/telemetry/data').then(r => r.json()).then(j => j.spans.some(s => s.origin === 'click:test.attrib' && String(s.context || '').includes('story=42')))`);
	assert(attribTrace, 'browser click should attach its data-ui-id origin and context to the request');
	assert.deepEqual(errors, [], 'telemetry page should not throw runtime errors');
	console.log('telemetry smoke: OK');
} finally {
	if (ws) try { ws.close(); } catch {}
	if (browser) browser.kill('SIGKILL');
	if (server) server.kill('SIGKILL');
	await sleep(120);
	fs.rmSync(tmp, { recursive: true, force: true });
}
