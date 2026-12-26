// Theme CDN/S3 smoke: `assets sync` uploads content-versioned theme package
// CSS/JS to S3-compatible storage and rendered HTML points at the CDN base.
// Usage: node tests/theme_cdn_test.mjs [server_bin]
import { spawn } from 'node:child_process';
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert';

const serverBin = path.resolve(process.argv[2] || './build/app');
const appPort = 18520 + Math.floor(Math.random() * 20);
const s3Port = 19520 + Math.floor(Math.random() * 20);
const base = `http://127.0.0.1:${appPort}`;
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'muninn-theme-cdn-'));
const objects = new Map();
const puts = [];
const s3 = http.createServer((req, res) => {
	const u = new URL(req.url, `http://127.0.0.1:${s3Port}`);
	const key = decodeURIComponent(u.pathname);
	if (req.method === 'GET' && key === '/exound0') {
		res.writeHead(200, { 'Content-Type': 'application/xml' });
		res.end('<?xml version="1.0" encoding="UTF-8"?><ListBucketResult></ListBucketResult>');
		return;
	}
	if (req.method === 'PUT') {
		const chunks = [];
		req.on('data', c => chunks.push(c));
		req.on('end', () => {
			const body = Buffer.concat(chunks);
			const objectKey = key.replace(/^\/[^/]+\//, '');
			objects.set(objectKey, body);
			puts.push({ key: objectKey, auth: req.headers.authorization || '', type: req.headers['content-type'] || '' });
			res.writeHead(200);
			res.end();
		});
		return;
	}
	if (req.method === 'GET') {
		const v = objects.get(key);
		if (!v) { res.writeHead(404); res.end('not found'); return; }
		res.writeHead(200); res.end(v);
		return;
	}
	res.writeHead(405); res.end();
});
const env = {
	...process.env,
	MUNINN_CONFIG: path.join(tmp, 'muninn.toml'),
	MUNINN_DB: path.join(tmp, 'muninn.db'),
	MUNINN_UPLOADS: path.join(tmp, 'uploads'),
	QINGSTOR_ENDPOINT: `http://127.0.0.1:${s3Port}`,
	QINGSTOR_ACCESS_KEY: 'qs-access',
	QINGSTOR_SECRET_KEY: 'qs-secret',
	QINGSTOR_BUCKET: 'exound0',
	QINGSTOR_ZONE: 'pek3b',
	QINGSTOR_HOST: 'static.exound.com',
	MUNINN_THEME_CDN_BASE: 'https://static.exound.com',
};
const sleep = ms => new Promise(r => setTimeout(r, ms));
let server = null;
try {
	await new Promise(resolve => s3.listen(s3Port, '127.0.0.1', resolve));
	const syncOut = await new Promise((resolve, reject) => {
		const child = spawn(serverBin, ['assets', 'sync'], { cwd: tmp, env, stdio: ['ignore', 'pipe', 'pipe'] });
		let out = '', err = '';
		child.stdout.on('data', d => { out += d.toString(); });
		child.stderr.on('data', d => { err += d.toString(); });
		child.once('exit', code => code === 0 ? resolve(out) : reject(new Error(err || 'assets sync failed: ' + code)));
		child.once('error', reject);
	});
	assert.match(syncOut, /synced \d+ theme assets/);
	assert(puts.length > 0, 'assets sync should upload theme assets');
	const cssPut = puts.find(p => p.key.startsWith('theme-packages/neobrutalism.') && p.key.endsWith('.css'));
	const jsPut = puts.find(p => p.key.startsWith('theme-packages/neobrutalism.') && p.key.endsWith('.js'));
	const workspacePut = puts.find(p => p.key.startsWith('theme-packages/workspace.') && p.key.endsWith('.css'));
	assert(cssPut, 'built-in theme CSS should be uploaded: ' + puts.map(p => p.key).join(','));
	assert(jsPut, 'built-in theme JS should be uploaded');
	assert(workspacePut, 'workspace theme package CSS should be uploaded');
	assert.match(cssPut.auth, /^AWS4-HMAC-SHA256 Credential=qs-access\/\d{8}\/pek3b\/s3\/aws4_request/);
	assert.match(cssPut.type, /text\/css/);
	assert.match(jsPut.type, /javascript/);
	assert.match(objects.get(cssPut.key).toString(), /\.theme-neobrutalism/);
	assert.match(objects.get(jsPut.key).toString(), /syncThemePages/);
	assert.match(objects.get(workspacePut.key).toString(), /admin-shell|\.admin-content/);

	server = spawn(serverBin, [String(appPort)], { cwd: tmp, env, stdio: 'ignore' });
	for (let i = 0; i < 80; i++) {
		try { if ((await fetch(base + '/setup')).ok) break; } catch {}
		await sleep(100);
	}
	const fields = new URLSearchParams({
		site_name: 'Muninn', base_url: '', db_path: '', uploads_dir: 'uploads',
		storage_backend: 'qingstor', s3_endpoint: '', s3_bucket: '', s3_region: '', s3_access_key: '', s3_secret_key: '', s3_prefix: '',
		admin_username: 'ada', admin_display_name: 'Ada', admin_password: 'secret12',
	});
	const setup = await fetch(base + '/setup', { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: fields.toString(), redirect: 'manual' });
	assert.equal(setup.status, 303, 'setup should succeed with QingStor CDN config');
	const raw = (setup.headers.getSetCookie() || []).find(c => c.includes('muninn_session=')) || '';
	const cookie = /muninn_session=([^;]+)/.exec(raw)[1];
	const home = await (await fetch(base + '/')).text();
	const cdnCss = new RegExp(`https://static\\.exound\\.com/theme-packages/neobrutalism\\.[0-9a-f]+\\.css`).exec(home);
	const cdnJs = new RegExp(`https://static\\.exound\\.com/theme-packages/neobrutalism\\.[0-9a-f]+\\.js`).exec(home);
	assert(cdnCss, 'home should link theme CSS from CDN');
	assert(cdnJs, 'home should load theme JS from CDN');
	assert(!home.includes('"/theme-packages/neobrutalism.css'), 'local theme CSS URL should not be emitted when CDN is configured');
	const cdnKey = cdnCss[0].replace('https://static.exound.com/', '');
	assert(objects.has(cdnKey), 'rendered CDN CSS URL should match an uploaded object');
	const workspace = await (await fetch(base + '/workspace/settings', { headers: { Cookie: `muninn_session=${cookie}` } })).text();
	assert(new RegExp(`https://static\\.exound\\.com/theme-packages/workspace\\.[0-9a-f]+\\.css`).test(workspace), 'workspace theme package CSS should use CDN');
	console.log('theme cdn test: OK');
} finally {
	if (server) server.kill('SIGKILL');
	await sleep(100);
	s3.close();
	fs.rmSync(tmp, { recursive: true, force: true });
}
