// S3-compatible storage backend smoke test: setup with S3 config, signed
// PUT/GET/HEAD/DELETE + ListObjectsV2 against a tiny local fake S3 server.
import { spawn } from 'node:child_process';
import http from 'node:http';
import zlib from 'node:zlib';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert';

const serverBin = path.resolve(process.argv[2] || './build/app');
const appPort = 18450 + Math.floor(Math.random() * 20);
const s3Port = 19450 + Math.floor(Math.random() * 20);
const base = `http://127.0.0.1:${appPort}`;
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'muninn-s3-test-'));
const objects = new Map();
const seen = [];
const s3 = http.createServer((req, res) => {
	const u = new URL(req.url, `http://127.0.0.1:${s3Port}`);
	const key = decodeURIComponent(u.pathname);
	seen.push({ method: req.method, key, query: u.search, auth: req.headers.authorization || '' });
	if (req.method === 'GET' && key === '/testbucket') {
		const prefix = u.searchParams.get('prefix') || '';
		const parts = [];
		for (const [k, v] of objects) {
			if (!k.startsWith('/testbucket/' + prefix)) continue;
			const objKey = k.slice('/testbucket/'.length);
			parts.push(`<Contents><Key>${objKey}</Key><Size>${v.length}</Size></Contents>`);
		}
		const xml = `<?xml version="1.0" encoding="UTF-8"?><ListBucketResult>${parts.join('')}</ListBucketResult>`;
		res.writeHead(200, { 'Content-Type': 'application/xml' });
		res.end(xml);
		return;
	}
	if (req.method === 'PUT') {
		const chunks = [];
		req.on('data', c => chunks.push(c));
		req.on('end', () => {
			objects.set(key, Buffer.concat(chunks));
			res.writeHead(200); res.end();
		});
		return;
	}
	if (req.method === 'GET') {
		const v = objects.get(key);
		if (!v) { res.writeHead(404); res.end('not found'); return; }
		res.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Length': String(v.length) });
		res.end(v);
		return;
	}
	if (req.method === 'HEAD') {
		const v = objects.get(key);
		res.writeHead(v ? 200 : 404, v ? { 'Content-Length': String(v.length) } : {});
		res.end();
		return;
	}
	if (req.method === 'DELETE') {
		objects.delete(key);
		res.writeHead(204); res.end();
		return;
	}
	res.writeHead(405); res.end();
});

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
	for (let x = 0; x < w; x++) { row[1 + x * 4] = 20; row[1 + x * 4 + 1] = 100; row[1 + x * 4 + 2] = 180; row[1 + x * 4 + 3] = 255; }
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
	return Buffer.concat([Buffer.from([137,80,78,71,13,10,26,10]), chunk('IHDR', ihdr), chunk('IDAT', zlib.deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}

const sleep = ms => new Promise(r => setTimeout(r, ms));
const server = spawn(serverBin, [String(appPort)], {
	cwd: tmp,
	env: { ...process.env, MUNINN_CONFIG: path.join(tmp, 'muninn.toml') },
	stdio: 'ignore',
});
try {
	await new Promise((resolve) => s3.listen(s3Port, '127.0.0.1', resolve));
	for (let i = 0; i < 80; i++) {
		try { if ((await fetch(base + '/setup')).ok) break; } catch {}
		await sleep(100);
	}
	const fields = new URLSearchParams({
		site_name: 'Muninn', base_url: '', db_path: '', uploads_dir: 'uploads',
		storage_backend: 's3', s3_endpoint: `http://127.0.0.1:${s3Port}`, s3_bucket: 'testbucket',
		s3_region: 'us-east-1', s3_access_key: 'testkey', s3_secret_key: 'testsecret', s3_prefix: 'uploads/',
		admin_username: 'ada', admin_display_name: 'Ada', admin_password: 'secret12',
	});
	const setup = await fetch(base + '/setup', { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: fields.toString(), redirect: 'manual' });
	const setupText = await setup.text();
	assert.equal(setup.status, 303, 'S3 setup should succeed: ' + setupText);
	const raw = (setup.headers.getSetCookie() || []).find(c => c.includes('muninn_session=')) || '';
	const cookie = /muninn_session=([^;]+)/.exec(raw)[1];
	const listCall = seen.find(s => s.method === 'GET' && s.key === '/testbucket' && s.query.includes('list-type=2'));
	assert(listCall, 'setup should probe S3 storage');
	assert.match(listCall.auth, /^AWS4-HMAC-SHA256 Credential=testkey/);
	const png = makePng(1600, 900);
	const up = await fetch(base + '/api/uploads', { method: 'POST', headers: { Cookie: `muninn_session=${cookie}`, 'Content-Type': 'image/png' }, body: png });
	assert.equal(up.status, 200);
	const upJson = await up.json();
	assert.equal(upJson.ok, true);
	assert.equal(upJson.width, 1600);
	assert.match(upJson.variants.thumb || '', /_thumb\.png$/);
	assert.match(upJson.variants.large || '', /_large\.png$/);
	const name = path.basename(upJson.url);
	for (const key of [`uploads/${name}`, `uploads/${name.replace('.png', '_thumb.png')}`, `uploads/${name.replace('.png', '_large.png')}`]) {
		assert(objects.has('/testbucket/' + key), 'missing S3 object ' + key);
	}
	const putCall = seen.find(s => s.method === 'PUT');
	assert.match(putCall.auth, /^AWS4-HMAC-SHA256/);
	const img = await fetch(base + upJson.url);
	assert.equal(img.status, 200);
	assert.equal(img.headers.get('content-type'), 'image/png');
	assert.deepEqual(Buffer.from(await img.arrayBuffer()), png);
	const media = await (await fetch(base + '/workspace/media', { headers: { Cookie: `muninn_session=${cookie}` } })).text();
	assert(media.includes('3 variants'));
	const del = await fetch(base + '/workspace/media', { method: 'POST', headers: { Cookie: `muninn_session=${cookie}`, 'Content-Type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams({ name }).toString(), redirect: 'manual' });
	assert.equal(del.status, 303);
	assert(!objects.has('/testbucket/uploads/' + name));
	assert(!objects.has('/testbucket/uploads/' + name.replace('.png', '_thumb.png')));
	assert(seen.some(s => s.method === 'DELETE'));
	console.log('s3 storage test: OK');
} finally {
	server.kill('SIGKILL');
	s3.close();
	fs.rmSync(tmp, { recursive: true, force: true });
}
