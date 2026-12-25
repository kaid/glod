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
	const cssEtag = cssRes.headers.get('etag');
	assert(cssEtag, 'theme stylesheet should emit an ETag');
	const cssCached = await fetch(base + cssMatch[0], { headers: { 'If-None-Match': cssEtag } });
	assert.equal(cssCached.status, 304, 'unchanged theme stylesheet should revalidate with 304');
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

	cli('activate', 'neobrutalism');
	assert.match(cli('list'), /neobrutalism — Neobrutalism — bold grid, hard edges \*/);
	await sleep(1200);
	const back = await (await fetch(base + '/')).text();
	assert(back.includes('theme-neobrutalism'), 'built-in theme should render again');
	const builtinCss = /<link[^>]*href="(\/theme-packages\/neobrutalism\.css\?v=[0-9a-f]+|\/themes\/neobrutalism\/[0-9a-f]+\/theme\.css)"/.exec(back);
	assert(builtinCss, 'built-in theme should link its package stylesheet');
	const builtinCssRes = await fetch(base + builtinCss[1], { headers: { 'Accept-Encoding': 'gzip' } });
	assert.equal(builtinCssRes.status, 200);
	assert.match(builtinCssRes.headers.get('content-type') || '', /text\/css/);
	assert.match(builtinCssRes.headers.get('cache-control') || '', /immutable/);
	assert.match(builtinCssRes.headers.get('content-encoding') || '', /gzip/);
	const builtinCssText = await builtinCssRes.text();
	assert(builtinCssText.includes('.theme-neobrutalism'), 'active theme CSS should contain its theme rules');
	assert(!builtinCssText.includes('.theme-swiss') && !builtinCssText.includes('.theme-marathon'), 'active theme CSS should not bundle inactive themes');
	cli('activate', 'marathon');
	await sleep(1200);
	const marathonHome = await (await fetch(base + '/')).text();
	const marathonCss = /<link[^>]*href="(\/theme-packages\/marathon\.css\?v=[0-9a-f]+|\/themes\/marathon\/[0-9a-f]+\/theme\.css)"/.exec(marathonHome);
	assert(marathonCss, 'switching built-in theme should link that theme package stylesheet');
	const marathonCssRes = await fetch(base + marathonCss[1]);
	assert.equal(marathonCssRes.status, 200);
	assert((await marathonCssRes.text()).includes('.theme-marathon'), 'active marathon CSS should contain marathon rules');
	cli('activate', 'neobrutalism');
	await sleep(1200);

	// ---- Admin themes page: list, upload install, activate, remove ----
	cli('init', 'studio', '--name', 'Studio Notes');
	cli('pack', 'studio', '-o', 'studio.tar.gz');
	const themesPage = await (await fetch(base + '/workspace/settings/themes', { headers: { Cookie: ada } })).text();
	assert(themesPage.includes('Public themes'), 'admin themes page should render');
	assert(themesPage.includes('Neobrutalism'), 'admin themes page should list built-in themes');
	assert(themesPage.includes('admin-theme-upload-form'), 'admin themes page should expose upload form');
	const uploadForm = new FormData();
	uploadForm.append('intent', 'install');
	uploadForm.append('package', new Blob([fs.readFileSync(path.join(tmp, 'studio.tar.gz'))], { type: 'application/gzip' }), 'studio.tar.gz');
	const uploadRes = await fetch(base + '/workspace/settings/themes', { method: 'POST', headers: { Cookie: ada }, body: uploadForm, redirect: 'manual' });
	assert.equal(uploadRes.status, 303, 'theme upload should redirect');
	assert.equal(uploadRes.headers.get('location'), '/workspace/settings/themes?installed=1');
	assert.equal(execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), "SELECT COUNT(*) FROM themes WHERE slug='studio'"], { encoding: 'utf8' }).trim(), '1', 'uploaded theme should be stored in SQLite');
	const afterUpload = await (await fetch(base + '/workspace/settings/themes?installed=1', { headers: { Cookie: ada } })).text();
	assert(afterUpload.includes('Studio Notes') && afterUpload.includes('Theme installed'), 'uploaded theme should be listed with a flash');
	const activateRes = await postForm('/workspace/settings/themes', { intent: 'activate', slug: 'studio' }, ada);
	assert.equal(activateRes.status, 303);
	assert.equal(activateRes.res.headers.get('location'), '/workspace/settings/themes?activated=1');
	const studioHome = await (await fetch(base + '/')).text();
	assert(studioHome.includes('class="site theme-studio"'), 'admin activation should switch the public theme immediately');
	const deleteRes = await postForm('/workspace/settings/themes', { intent: 'delete', slug: 'studio' }, ada);
	assert.equal(deleteRes.status, 303);
	assert.equal(execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), "SELECT COUNT(*) FROM themes WHERE slug='studio'"], { encoding: 'utf8' }).trim(), '0', 'removing a theme should delete it');
	await postForm('/workspace/settings/themes', { intent: 'activate', slug: 'neobrutalism' }, ada);
	assert((await (await fetch(base + '/')).text()).includes('theme-neobrutalism'), 'admin activation should restore neobrutalism');

	// ---- MUNINN_THEME_DEV preview command with live reload ----
	const previewPort = port + 1;
	const preview = spawn(serverBin, ['theme', 'preview', 'atlas', '--port', String(previewPort)], { cwd: tmp, env, stdio: 'ignore' });
	try {
		const previewBase = `http://127.0.0.1:${previewPort}`;
		for (let i = 0; i < 80; i++) {
			try { if ((await fetch(previewBase + '/')).ok) break; } catch {}
			await sleep(100);
		}
		const devHome = await (await fetch(previewBase + '/')).text();
		assert(devHome.includes('class="site theme-atlas"'), 'preview should render the local dev theme');
		assert(devHome.includes('t-page'), 'preview should use the dev theme template');
		const devCss = /\/themes\/atlas\/[0-9a-f]+\/theme\.css/.exec(devHome);
		assert(devCss, 'dev theme should link its compiled CSS');
		const devCssRes = await fetch(previewBase + devCss[0]);
		assert.equal(devCssRes.status, 200);
		assert((await devCssRes.text()).includes('.theme-atlas'), 'dev theme CSS should be scoped');
		// Live edit: template hash changes and the next request reflects the change.
		const tplPath = path.join(tmp, 'atlas', 'theme.hg');
		fs.writeFileSync(tplPath, fs.readFileSync(tplPath, 'utf8').replace('<h1>{ctx.home.heading}</h1>', '<h1>DEV {ctx.home.heading}</h1>'));
		const editedHome = await (await fetch(previewBase + '/')).text();
		assert(editedHome.includes('DEV Latest stories'), 'preview should pick up local template edits without restarting');
		assert(editedHome.includes('/themes/atlas/'), 'edited dev theme should still link fingerprinted CSS');
	} finally {
		preview.kill('SIGKILL');
	}
	console.log('theme smoke: OK');
} finally {
	if (server) server.kill('SIGKILL');
	fs.rmSync(tmp, { recursive: true, force: true });
}
