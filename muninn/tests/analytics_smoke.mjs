// Visitor analytics contract smoke test: middleware pageview capture, cookie
// identity, bot/prefetch/DNT skip rules, beacon behavior events, admin-only
// snapshot JSON and analytics toggle.
import { spawn, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert';

const serverBin = path.resolve(process.argv[2] || './build/app');
const port = 18560 + Math.floor(Math.random() * 100);
const base = `http://127.0.0.1:${port}`;
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'muninn-analytics-smoke-'));
let server = null;

function startServer() {
	server = spawn(serverBin, [String(port)], { cwd: tmp, env: { ...process.env, MUNINN_CONFIG: path.join(tmp, 'muninn.toml') }, stdio: 'ignore' });
}
async function waitServer() {
	for (let i = 0; i < 80; i++) {
		try { if ((await fetch(base + '/healthz')).ok) return; } catch {}
		await new Promise(r => setTimeout(r, 100));
	}
	throw new Error('server did not start');
}
function setCookies(res) {
	return typeof res.headers.getSetCookie === 'function' ? res.headers.getSetCookie() : [res.headers.get('set-cookie') || ''];
}
function cookieFrom(res, name) {
	const raw = setCookies(res).find(x => x && x.includes(name + '=')) || '';
	const m = new RegExp(name + '=([^;]+)').exec(raw);
	return m ? `${name}=${m[1]}` : '';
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
	return { res, status: res.status, text: await res.text() };
}
function queryDb(sql) {
	return execFileSync('sqlite3', [path.join(tmp, 'analytics.db'), sql], { encoding: 'utf8' }).trim();
}

try {
	startServer();
	await waitServer();
	const setup = await postForm('/setup', {
		site_name: 'Muninn', base_url: '', db_path: '', uploads_dir: 'uploads',
		storage_backend: 'filesystem', s3_endpoint: '', s3_bucket: '', s3_region: '', s3_access_key: '', s3_secret_key: '', s3_prefix: '',
		admin_username: 'ada', admin_display_name: 'Ada Lovelace', admin_password: 'secret12',
	});
	assert.equal(setup.status, 303, 'setup should succeed');
	const adminCookie = cookieFrom(setup.res, 'muninn_session');
	assert(adminCookie, 'admin session cookie');

	// Home page should load analytics.js when analytics is enabled.
	const homeRes = await fetch(base + '/?utm_source=newsletter', {
		headers: { 'User-Agent': 'Mozilla/5.0 (Macintosh) Chrome/120 Safari/537.36', 'CF-Ray': '1', 'CF-IPCountry': 'JP', Referer: 'https://example.com/article?id=1' },
	});
	assert.equal(homeRes.status, 200);
	const homeHtml = await homeRes.text();
	assert.match(homeHtml, /src="\/analytics\.js\?v=[0-9a-f]+"/, 'theme pages should load analytics.js');
	assert(homeHtml.includes('data-theme-toggle'), 'theme page present');
	const visitor = cookieFrom(homeRes, 'muninn_vid');
	const session = cookieFrom(homeRes, 'muninn_asid');
	assert(visitor && session, 'analytics cookies should be set');
	const allCookies = setCookies(homeRes).join('\n');
	assert(/HttpOnly/i.test(allCookies), 'analytics cookies should be HttpOnly');
	assert(/SameSite=Lax/i.test(allCookies), 'analytics cookies should be SameSite=Lax');
	assert(fs.existsSync(path.join(tmp, 'analytics.db')), 'analytics uses its own SQLite database');
	assert.equal(queryDb('SELECT COUNT(*) FROM analytics_pageviews'), '1', 'one pageview captured');
	assert.equal(queryDb('SELECT COUNT(*) FROM analytics_pageviews WHERE visitor != \'\''), '1');
	assert.equal(queryDb('SELECT country FROM analytics_pageviews LIMIT 1'), 'JP');
	assert.equal(queryDb('SELECT referrer_host FROM analytics_pageviews LIMIT 1'), 'example.com');
	assert.equal(queryDb('SELECT utm_source FROM analytics_pageviews LIMIT 1'), 'newsletter');
	assert.equal(queryDb('SELECT device FROM analytics_pageviews LIMIT 1'), 'desktop');
	assert(!queryDb('SELECT session FROM analytics_pageviews LIMIT 1').includes('?'), 'no query in stored path');

	// Prefetch, bots and DNT must not be recorded or set cookies.
	const beforeCount = Number(queryDb('SELECT COUNT(*) FROM analytics_pageviews'));
	const prefetchRes = await fetch(base + '/', { headers: { 'User-Agent': 'Mozilla/5.0 Chrome/120', 'X-Huginn-Prefetch': '1', Cookie: visitor + '; ' + session } });
	assert.equal(prefetchRes.status, 200);
	assert.equal(cookieFrom(prefetchRes, 'muninn_vid'), '', 'prefetch should not mint cookies');
	const botRes = await fetch(base + '/', { headers: { 'User-Agent': 'Googlebot/2.1' } });
	assert.equal(botRes.status, 200);
	const dntRes = await fetch(base + '/', { headers: { 'User-Agent': 'Mozilla/5.0 Chrome/120', DNT: '1' } });
	assert.equal(dntRes.status, 200);
	assert.equal(Number(queryDb('SELECT COUNT(*) FROM analytics_pageviews')), beforeCount, 'prefetch/bot/DNT skipped');

	// Another pageview with the existing visitor cookie increments counts without new cookies.
	const secondRes = await fetch(base + '/', { headers: { 'User-Agent': 'Mozilla/5.0 Chrome/120', Cookie: visitor + '; ' + session } });
	assert.equal(secondRes.status, 200);
	assert.equal(Number(queryDb('SELECT COUNT(*) FROM analytics_pageviews')), beforeCount + 1);

	// Behavior beacon: valid event recorded; invalid event and oversized body rejected.
	const beacon = await postForm('/api/analytics/beacon', { event: 'dwell', path: '/', value: '1234' }, visitor + '; ' + session, { 'User-Agent': 'Mozilla/5.0 Chrome/120' });
	assert.equal(beacon.status, 200, 'valid beacon accepted');
	const badBeacon = await postForm('/api/analytics/beacon', { event: 'evil', path: '/', value: '1' }, visitor + '; ' + session);
	assert.equal(badBeacon.status, 400, 'unknown event rejected');
	const badPath = await postForm('/api/analytics/beacon', { event: 'click', path: '/workspace', target: 'nav.settings' }, visitor + '; ' + session);
	assert.equal(badPath.status, 400, 'workspace path rejected');
	const big = await fetch(base + '/api/analytics/beacon', {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded', Cookie: visitor + '; ' + session },
		body: 'event=click&path=/&target=' + 'a'.repeat(2100),
	});
	assert.equal(big.status, 400, 'oversized beacon rejected');
	const clickBeacon = await postForm('/api/analytics/beacon', { event: 'click', path: '/', target: 'nav.home' }, visitor + '; ' + session);
	assert.equal(clickBeacon.status, 200);
	const softPageview = await postForm('/api/analytics/beacon', { event: 'pageview', path: '/story/1' }, visitor + '; ' + session);
	assert.equal(softPageview.status, 200, 'soft navigation pageview accepted');
	const softWorkspace = await postForm('/api/analytics/beacon', { event: 'pageview', path: '/workspace/stories' }, visitor + '; ' + session);
	assert.equal(softWorkspace.status, 400, 'soft navigation pageview to workspace rejected');
	assert.equal(queryDb("SELECT COUNT(*) FROM analytics_events WHERE event='dwell' AND value=1234"), '1');
	assert.equal(queryDb("SELECT COUNT(*) FROM analytics_events WHERE event='click' AND target='nav.home'"), '1');
	assert.equal(queryDb("SELECT COUNT(*) FROM analytics_pageviews WHERE path='/story/1'"), '1');

	// Analytics route and data endpoint are admin-only.
	const anonPage = await fetch(base + '/workspace/analytics', { redirect: 'manual' });
	assert.equal(anonPage.status, 303);
	const anonData = await fetch(base + '/workspace/analytics/data', { redirect: 'manual' });
	assert.equal(anonData.status, 303);
	const pageRes = await fetch(base + '/workspace/analytics', { headers: { Cookie: adminCookie } });
	assert.equal(pageRes.status, 200);
	const pageHtml = await pageRes.text();
	assert(pageHtml.includes('data-analytics-ui="1"'), 'analytics page shell present');
	assert(pageHtml.includes('data-analytics-endpoint="/workspace/analytics/data"'), 'analytics endpoint attribute');
	assert(pageHtml.includes('href="/workspace/analytics"'), 'admin nav link present');
	const dataRes = await fetch(base + '/workspace/analytics/data?days=7', { headers: { Cookie: adminCookie } });
	assert.equal(dataRes.status, 200);
	const data = await dataRes.json();
	assert.equal(data.ok, true);
	assert.equal(data.days, 7);
	assert(data.summary.pageviews >= 3, 'summary pageviews include soft navigation');
	assert(data.summary.visitors >= 1);
	assert(data.summary.events >= 2);
	assert(data.pages.some(p => p[0] === '/' && p[1] >= 2), 'top page includes /');
	assert(data.pages.some(p => p[0] === '/story/1' && p[1] === 1), 'soft navigation page in top pages');
	assert(data.countries.some(c => c[0] === 'JP' && c[1] >= 1 && c[2] >= 1), 'country JP captured with unique visitors');
	assert(data.referrers.some(r => r[0] === 'example.com'), 'referrer captured');
	assert(data.devices.some(d => d[0] === 'desktop'), 'device captured');
	assert(data.events.some(e => e[0] === 'dwell' && e[1] === 1), 'dwell event in snapshot');
	assert(data.clicks.some(c => c[0] === 'nav.home' && c[1] === 1), 'click target in snapshot');
	const clamped = await (await fetch(base + '/workspace/analytics/data?days=999', { headers: { Cookie: adminCookie } })).json();
	assert.equal(clamped.days, 90, 'days clamped to 90');
	const zero = await (await fetch(base + '/workspace/analytics/data?days=0', { headers: { Cookie: adminCookie } })).json();
	assert.equal(zero.days, 1, 'days clamped to 1');

	// Disable analytics through site settings; no pageviews, no script, no beacons.
	const toggle = await postForm('/workspace/settings/general', {
		site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '',
		comments_enabled: '0', comments_enabled: '1',
		claps_enabled: '0', claps_enabled: '1',
		analytics_enabled: '0',
		registration_mode: 'open', public_theme: 'neobrutalism',
		prefetch_enabled: '0', prefetch_enabled: '1',
	}, adminCookie);
	assert(toggle.status === 303 || toggle.status === 302, 'settings save redirects: ' + toggle.status);
	assert.equal(toggle.res.headers.get('location')?.split('?')[0] || '', '/workspace/settings/general');
	const disabledRes = await fetch(base + '/', { headers: { 'User-Agent': 'Mozilla/5.0 Chrome/120', Cookie: visitor + '; ' + session } });
	assert.equal(disabledRes.status, 200);
	const disabledHtml = await disabledRes.text();
	assert(!/<script src="\/analytics\.js/.test(disabledHtml), 'analytics.js not loaded when disabled');
	const disabledBeacon = await postForm('/api/analytics/beacon', { event: 'dwell', path: '/', value: '100' }, visitor + '; ' + session);
	assert.equal(disabledBeacon.status, 400, 'beacon rejected when disabled');
	// Re-enable so the DB state is clean for future runs.
	await postForm('/workspace/settings/general', {
		site_name: 'Muninn', base_url: '', site_tagline: '', site_description: '',
		comments_enabled: '0', comments_enabled: '1',
		claps_enabled: '0', claps_enabled: '1',
		analytics_enabled: '0', analytics_enabled: '1',
		registration_mode: 'open', public_theme: 'neobrutalism',
		prefetch_enabled: '0', prefetch_enabled: '1',
	}, adminCookie);
	const enabledRes = await fetch(base + '/', { headers: { 'User-Agent': 'Mozilla/5.0 Chrome/120', Cookie: visitor + '; ' + session } });
	assert(/<script src="\/analytics\.js/.test(await enabledRes.text()), 'analytics.js returns when enabled');

	console.log('analytics smoke: OK');
} finally {
	if (server && server.exitCode === null) {
		server.kill('SIGKILL');
		await new Promise(r => setTimeout(r, 150));
	}
	try { fs.rmSync(tmp, { recursive: true, force: true }); } catch {}
}
