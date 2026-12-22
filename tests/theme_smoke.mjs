// Theme package smoke test: CLI scaffold/check/pack/install, deterministic
// archives, DB-stored themes, scoped CSS, asset serving, custom theme rendering
// and fragment navigation.
// Usage: node tests/theme_smoke.mjs [server_bin]
import { spawn, execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert';

const serverBin = path.resolve(process.argv[2] || './build/app');
const port = 18600 + Math.floor(Math.random() * 80);
const base = `http://127.0.0.1:${port}`;
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'muninn-theme-smoke-'));
const env = { ...process.env, MUNINN_CONFIG: path.join(tmp, 'muninn.toml') };
const sleep = ms => new Promise(r => setTimeout(r, ms));

function cli(...args) {
	return execFileSync(serverBin, ['theme', ...args], { cwd: tmp, env, encoding: 'utf8' });
}
function cliFails(...args) {
	let failed = false;
	try { execFileSync(serverBin, ['theme', ...args], { cwd: tmp, env, encoding: 'utf8', stdio: 'pipe' }); } catch { failed = true; }
	return failed;
}
function sha256(buf) {
	return crypto.createHash('sha256').update(buf).digest('hex');
}
function cookieOf(res) {
	const list = typeof res.headers.getSetCookie === 'function'
		? res.headers.getSetCookie()
		: [res.headers.get('set-cookie') || ''];
	const raw = list.find(x => x && x.includes('muninn_session=')) || '';
	const m = /muninn_session=([^;]+)/.exec(raw);
	return m ? `muninn_session=${m[1]}` : '';
}
async function postForm(urlPath, fields, cookie = '') {
	const body = new URLSearchParams();
	for (const [k, v] of Object.entries(fields)) body.append(k, v);
	const res = await fetch(base + urlPath, {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded', ...(cookie ? { Cookie: cookie } : {}) },
		body: body.toString(),
		redirect: 'manual',
	});
	return { res, status: res.status, text: await res.text(), cookie: cookieOf(res) };
}

let server = null;
try {
	server = spawn(serverBin, [String(port)], { cwd: tmp, env, stdio: 'ignore' });
	for (let i = 0; i < 80; i++) {
		try { if ((await fetch(base + '/')).ok) break; } catch {}
		await sleep(100);
	}
	const setup = await postForm('/setup', {
		site_name: 'Atlas Site', site_tagline: 'Field notes', base_url: '', db_path: '', uploads_dir: 'uploads',
		storage_backend: 'filesystem', s3_endpoint: '', s3_bucket: '', s3_region: '', s3_access_key: '', s3_secret_key: '', s3_prefix: '',
		admin_username: 'ada', admin_display_name: 'Ada Lovelace', admin_password: 'secret12',
	});
	assert.equal(setup.status, 303, 'setup should succeed');
	const ada = setup.cookie;
	const auto = await postForm('/api/autosave', { id: '', title: 'Custom Theme Story', subtitle: 'A test dek', tags: 'atlas, notes', body: '<p>Hello <strong>world</strong></p>', cover_image: '' }, ada);
	const storyId = JSON.parse(auto.text).id;
	const pub = await postForm('/workspace/write', { id: String(storyId), intent: 'publish', title: 'Custom Theme Story', subtitle: 'A test dek', tags: 'atlas, notes', body: '<p>Hello <strong>world</strong></p>', cover_image: '' }, ada);
	assert.equal(pub.status, 303, 'publish should succeed');

	// ---- CLI scaffold / validation / deterministic pack ----
	cli('init', 'atlas', '--name', 'Atlas Notes');
	fs.mkdirSync(path.join(tmp, 'atlas', 'assets'), { recursive: true });
	fs.writeFileSync(path.join(tmp, 'atlas', 'assets', 'logo.svg'), '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10"/></svg>');
	assert.match(cli('check', 'atlas'), /theme check: OK — atlas \(Atlas Notes\)/);
	cli('pack', 'atlas', '-o', 'atlas-a.tar.gz');
	cli('pack', 'atlas', '-o', 'atlas-b.tar.gz');
	const packA = fs.readFileSync(path.join(tmp, 'atlas-a.tar.gz'));
	const packB = fs.readFileSync(path.join(tmp, 'atlas-b.tar.gz'));
	assert.deepEqual(packA, packB, 'theme packages should be deterministic');
	const tarList = execFileSync('tar', ['tzf', path.join(tmp, 'atlas-a.tar.gz')], { encoding: 'utf8' }).trim().split('\n');
	assert.deepEqual(tarList.sort(), ['assets/logo.svg', 'theme.hg', 'theme.toml']);

	// Invalid themes are rejected at check time.
	const badDir = path.join(tmp, 'bad');
	fs.mkdirSync(badDir, { recursive: true });
	fs.writeFileSync(path.join(badDir, 'theme.toml'), '[theme]\napi = 1\nslug = "bad-theme"\nname = "Bad"\n');
	fs.writeFileSync(path.join(badDir, 'theme.hg'), '<template name="layout"><script>alert(1)</script></template>');
	assert(cliFails('check', badDir), 'templates containing script must be rejected');
	fs.writeFileSync(path.join(badDir, 'theme.hg'), '<template name="layout"><p>hi</p></template>');
	assert(cliFails('check', badDir), 'themes missing required fragments must be rejected');
	fs.writeFileSync(path.join(badDir, 'theme.hg'), '<template name="layout"><p>hi</p></template><template name="home"></template><template name="story"></template><template name="profile"></template><template name="tag"></template><style>@import url("https://evil.example/x.css");</style>');
	assert(cliFails('check', badDir), 'remote CSS imports must be rejected');

	cli('install', 'atlas-a.tar.gz', '--activate');
	assert.match(cli('list'), /atlas — Atlas Notes v0\.1\.0 \*/);
	assert.match(cli('list'), /neobrutalism/);

	// Settings cache refreshes within a second after an external CLI change.
	await sleep(1200);
	const home = await fetch(base + '/');
	assert.equal(home.status, 200);
	const homeHtml = await home.text();
	assert(homeHtml.includes('class="site theme-atlas"'), 'body should carry the custom theme class');
	assert(homeHtml.includes('Atlas Site'), 'site name should render through the template context');
	assert(homeHtml.includes('Custom Theme Story'), 'home should list published stories');
	assert(homeHtml.includes('data-theme-fragments="layout home"'), 'fragment set should include layout and home');
	const cssMatch = /\/themes\/atlas\/([0-9a-f]+)\/theme\.css/.exec(homeHtml);
	assert(cssMatch, 'theme stylesheet URL should be fingerprinted');
	const hash = cssMatch[1];
	const cssRes = await fetch(base + cssMatch[0]);
	assert.equal(cssRes.status, 200);
	assert.match(cssRes.headers.get('content-type') || '', /text\/css/);
	assert.match(cssRes.headers.get('cache-control') || '', /immutable/);
	const css = await cssRes.text();
	assert(css.includes('.theme-atlas'), 'tokens should be scoped to the theme class');
	assert(css.includes('.theme-atlas .t-page'), 'layout styles should be scoped to the theme');
	assert(css.includes('--paper: #f3f0e7'), 'manifest tokens should be emitted');

	const assetRes = await fetch(base + `/themes/atlas/${hash}/logo.svg`);
	assert.equal(assetRes.status, 200);
	assert.match(assetRes.headers.get('content-type') || '', /image\/svg\+xml/);
	assert.match(assetRes.headers.get('cache-control') || '', /immutable/);
	assert((await assetRes.text()).includes('<svg'));
	assert.equal((await fetch(base + `/themes/atlas/${hash}/missing.svg`)).status, 404);
	assert.equal((await fetch(base + `/themes/atlas/wronghash/logo.svg`)).status, 404);

	const story = await (await fetch(base + `/story/${storyId}`)).text();
	assert(story.includes('class="site theme-atlas"'));
	assert(story.includes('Custom Theme Story'));
	assert(story.includes('A test dek'));
	assert(story.includes('Hello <strong>world</strong>'), 'story body HTML should be emitted raw');
	assert(story.includes('data-theme-fragments="layout story slot:clap slot:bookmark slot:comments slot:comments-form"'));
	const profile = await (await fetch(base + '/u/ada')).text();
	assert(profile.includes('Ada Lovelace'));
	assert(profile.includes('Custom Theme Story'));
	assert(profile.includes('data-theme-fragments="layout profile"'));
	const tag = await (await fetch(base + '/tag/atlas')).text();
	assert(tag.includes('#atlas'));
	assert(tag.includes('Custom Theme Story'));
	assert(tag.includes('data-theme-fragments="layout tag"'));

	// Fragment navigation uses the same envelope as compiled routes.
	const frag = await (await fetch(base + `/story/${storyId}`, { headers: { 'X-Huginn-Fragment': '1' } })).text();
	assert(frag.includes('<template data-huginn-head>'));
	assert(frag.includes('name="huginn-fragment-layouts" content="ThemeLayout"'));
	assert(frag.includes('name="huginn-theme-fragments"'));
	assert(frag.includes(`/themes/atlas/${hash}/theme.css`));
	assert(frag.includes('data-huginn-route="1"'));
	assert(!frag.includes('<!doctype html>'), 'fragment responses should not include a full document shell');

	// Admin settings lists the installed theme for activation.
	const settings = await (await fetch(base + '/workspace/settings/general', { headers: { Cookie: ada } })).text();
	assert(settings.includes('value="atlas"'), 'settings should list the installed theme');
	assert(settings.includes('Atlas Notes'), 'settings should show the installed theme label');

	// Switch back to a built-in theme (legacy alias blogware normalizes).
	cli('activate', 'blogware');
	assert.match(cli('list'), /neobrutalism — Neobrutalism — bold grid, hard edges \*/);
	await sleep(1200);
	const back = await (await fetch(base + '/')).text();
	assert(back.includes('theme-neobrutalism'), 'built-in theme should render again');
	console.log('theme smoke: OK');
} finally {
	if (server) server.kill('SIGKILL');
	fs.rmSync(tmp, { recursive: true, force: true });
}
