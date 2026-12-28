// Theme smoke test: built-in compile-time themes, scoped CSS activation,
// public route rendering, fragment navigation and the admin themes page.
// Usage: node tests/theme_smoke.mjs [server_bin]
import { spawn, execFileSync } from 'node:child_process';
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
function queryDb(sql) {
	return execFileSync('sqlite3', [path.join(tmp, 'muninn.db'), sql], { encoding: 'utf8' }).trim();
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
	assert.equal(queryDb("SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name IN ('themes','theme_assets');"), '0', 'runtime theme tables should not exist');
	const auto = await postForm('/api/autosave', { id: '', title: 'Theme Story', subtitle: 'A test dek', tags: 'atlas, notes', body: '<p>Hello <strong>world</strong></p>', cover_image: '' }, ada);
	const storyId = JSON.parse(auto.text).id;
	const pub = await postForm('/workspace/write', { id: String(storyId), intent: 'publish', title: 'Theme Story', subtitle: 'A test dek', tags: 'atlas, notes', body: '<p>Hello <strong>world</strong></p>', cover_image: '' }, ada);
	assert.equal(pub.status, 303, 'publish should succeed');

	// Default built-in theme.
	const home = await fetch(base + '/');
	assert.equal(home.status, 200);
	const homeHtml = await home.text();
	assert(homeHtml.includes('class="site theme-neobrutalism"'), 'default home should use neobrutalism');
	assert(homeHtml.includes('Atlas Site'), 'site name should render');
	assert(homeHtml.includes('Theme Story'), 'home should list published stories');
	const builtinCss = /<link[^>]*href="(\/theme-packages\/neobrutalism\.css\?v=[0-9a-f]+|\/themes\/neobrutalism\/[0-9a-f]+\/theme\.css)"/.exec(homeHtml);
	assert(builtinCss, 'built-in theme should link its stylesheet');
	const builtinCssRes = await fetch(base + builtinCss[1], { headers: { 'Accept-Encoding': 'gzip' } });
	assert.equal(builtinCssRes.status, 200);
	assert.match(builtinCssRes.headers.get('content-type') || '', /text\/css/);
	assert.match(builtinCssRes.headers.get('cache-control') || '', /immutable/);
	assert.match(builtinCssRes.headers.get('content-encoding') || '', /gzip/);
	const builtinCssText = await builtinCssRes.text();
	assert(builtinCssText.includes('.theme-neobrutalism'), 'active theme CSS should contain its rules');
	assert(!builtinCssText.includes('.theme-swiss') && !builtinCssText.includes('.theme-marathon'), 'active theme CSS should not bundle inactive themes');
	assert(homeHtml.includes('name="ThemeNeobrutalismHome"') && homeHtml.includes('name="ThemeNeobrutalismLayout"'), 'home should render through the SFC home and layout components');
	assert(homeHtml.includes('<link rel="icon" href="/site-icon.svg" />'), 'default favicon falls back to the generated site icon');
	const generatedIcon = await fetch(base + '/site-icon.svg');
	assert.equal(generatedIcon.status, 200, 'generated site icon endpoint renders');
	assert.match(generatedIcon.headers.get('content-type') || '', /image\/svg\+xml/);
	const generatedIconText = await generatedIcon.text();
	assert(generatedIconText.includes('>A<') && generatedIconText.includes('Atlas Site'), 'generated icon uses the site initial');
	const faviconRedirect = await fetch(base + '/favicon.ico', { redirect: 'manual' });
	assert.equal(faviconRedirect.status, 302, 'favicon.ico redirects to the active icon');
	assert.equal(faviconRedirect.headers.get('location'), '/site-icon.svg');
	const themeScript = /<script[^>]*src="(\/theme-packages\/neobrutalism\.js\?v=[0-9a-f]+)"[^>]*>/.exec(homeHtml);
	assert(themeScript, 'active theme should load its own package script');
	const themeScriptRes = await fetch(base + themeScript[1]);
	assert.equal(themeScriptRes.status, 200);
	assert.match(themeScriptRes.headers.get('content-type') || '', /javascript/);
	assert((await themeScriptRes.text()).includes('syncThemePages'), 'theme package script should carry the theme runtime');

	const story = await (await fetch(base + `/story/${storyId}`)).text();
	assert(story.includes('class="site theme-neobrutalism"'));
	assert(story.includes('name="ThemeNeobrutalismStory"') && story.includes('name="ThemeNeobrutalismLayout"'), 'story should render through the SFC story and layout components');
	assert(story.includes('Theme Story'));
	assert(story.includes('A test dek'));
	assert(story.includes('Hello <strong>world</strong>'), 'story body HTML should be emitted raw');
	const profileRedirect = await fetch(base + '/u/ada', { redirect: 'manual' });
	assert.equal(profileRedirect.status, 301);
	assert.equal(profileRedirect.headers.get('location'), '/');
	const tag = await (await fetch(base + '/tag/atlas')).text();
	assert(tag.includes('#atlas') && tag.includes('Theme Story'));
	assert(tag.includes('name="ThemeNeobrutalismTag"'), 'tag page should render through the SFC tag component');

	// Fragment navigation uses the same envelope as compiled routes.
	const frag = await (await fetch(base + `/story/${storyId}`, { headers: { 'X-Huginn-Fragment': '1' } })).text();
	assert(frag.includes('<template data-huginn-head>'));
	assert(frag.includes('name="huginn-fragment-layouts" content="ThemeNeobrutalismLayout"'));
		assert(frag.includes('data-huginn-route="1"'));
	assert(!frag.includes('<!doctype html>'), 'fragment responses should not include a full document shell');

	// Admin themes page lists compile-time themes and has no runtime upload/remove UI.
	const themesPage = await (await fetch(base + '/workspace/settings/themes', { headers: { Cookie: ada } })).text();
	assert(themesPage.includes('Public themes'), 'admin themes page should render');
	assert(themesPage.includes('Neobrutalism') && themesPage.includes('Swiss Grid') && themesPage.includes('Marathon'), 'admin themes page should list built-in themes');
	assert(!themesPage.includes('admin-theme-upload-form') && !themesPage.includes('Install a theme package'), 'admin themes page should not expose runtime upload');
	assert(!themesPage.includes('data-ui-id="theme.remove"'), 'admin themes page should not expose runtime remove');

	// Activate built-in themes through the admin page.
	const swissRes = await postForm('/workspace/settings/themes', { intent: 'activate', slug: 'swiss' }, ada);
	assert.equal(swissRes.status, 303);
	assert.equal(swissRes.res.headers.get('location'), '/workspace/settings/themes?activated=1');
	const swissHome = await (await fetch(base + '/')).text();
	assert(swissHome.includes('class="site theme-swiss"'), 'activation should switch the public theme');
	assert(/<script[^>]*src="\/theme-packages\/neobrutalism\.js\?v=[0-9a-f]+"/.test(swissHome), 'inherited theme should fall back to its parent theme script');
	const swissCss = /<link[^>]*href="(\/theme-packages\/swiss\.css\?v=[0-9a-f]+|\/themes\/swiss\/[0-9a-f]+\/theme\.css)"/.exec(swissHome);
	assert(swissCss, 'swiss theme should link its package stylesheet');
	assert((await (await fetch(base + swissCss[1])).text()).includes('.theme-swiss'), 'swiss CSS should contain swiss rules');
	await postForm('/workspace/settings/themes', { intent: 'activate', slug: 'marathon' }, ada);
	const marathonHome = await (await fetch(base + '/')).text();
	const marathonCss = /<link[^>]*href="(\/theme-packages\/marathon\.css\?v=[0-9a-f]+|\/themes\/marathon\/[0-9a-f]+\/theme\.css)"/.exec(marathonHome);
	assert(marathonCss, 'marathon theme should link its package stylesheet');
	assert((await (await fetch(base + marathonCss[1])).text()).includes('.theme-marathon'), 'marathon CSS should contain marathon rules');

	// Legacy runtime theme assets are gone.
	assert.equal((await fetch(base + '/themes/atlas/abcdef/theme.css')).status, 404, 'runtime theme stylesheet should not exist');
	assert.equal((await fetch(base + `/themes/atlas/abcdef/logo.svg`)).status, 404, 'runtime theme asset should not exist');

	// Branding management: custom logo/icon feed themes and favicon fallback.
	const brandingPage = await (await fetch(base + '/workspace/settings/branding', { headers: { Cookie: ada } })).text();
	assert(brandingPage.includes('branding-page') && brandingPage.includes('data-branding-form') && brandingPage.includes('data-branding-upload="logo"') && brandingPage.includes('data-branding-upload="icon"'), 'branding settings page renders upload controls');
	const saveLogo = await postForm('/workspace/settings/branding', { site_logo: '/uploads/custom-logo.png', site_icon: '' }, ada);
	assert.equal(saveLogo.status, 303, 'saving custom logo redirects');
	const customHome = await (await fetch(base + '/')).text();
	assert(customHome.includes('brand-custom-logo') && customHome.includes('src="/uploads/custom-logo.png"'), 'custom logo renders in the active theme and workspace');
	assert(customHome.includes('<link rel="icon" href="/uploads/custom-logo.png" />'), 'favicon falls back to the custom logo');
	const saveIcon = await postForm('/workspace/settings/branding', { site_logo: '/uploads/custom-logo.png', site_icon: '/uploads/custom-icon.png' }, ada);
	assert.equal(saveIcon.status, 303, 'saving custom icon redirects');
	const iconHome = await (await fetch(base + '/')).text();
	assert(iconHome.includes('<link rel="icon" href="/uploads/custom-icon.png" />'), 'custom site icon overrides favicon');
	assert(iconHome.includes('src="/uploads/custom-logo.png"'), 'logo remains independent from the site icon');
	const badBranding = await postForm('/workspace/settings/branding', { site_logo: 'javascript:alert(1)', site_icon: '' }, ada);
	assert.equal(badBranding.status, 400, 'unsafe branding URLs are rejected');
	await postForm('/workspace/settings/branding', { site_logo: '', site_icon: '' }, ada);
	const resetHome = await (await fetch(base + '/')).text();
	assert(resetHome.includes('<link rel="icon" href="/site-icon.svg" />') && !resetHome.includes('brand-custom-logo'), 'clearing branding restores generated defaults');

	// General settings lists the active theme option.
	const settings = await (await fetch(base + '/workspace/settings/general', { headers: { Cookie: ada } })).text();
	assert(settings.includes('value="marathon"'), 'general settings should list compile-time themes');
	assert(settings.includes('Marathon'), 'general settings should show theme labels');
	await postForm('/workspace/settings/themes', { intent: 'activate', slug: 'neobrutalism' }, ada);
	assert((await (await fetch(base + '/')).text()).includes('theme-neobrutalism'), 'activation should restore neobrutalism');
	console.log('theme smoke: OK');
} finally {
	if (server) server.kill('SIGKILL');
	await sleep(100);
	fs.rmSync(tmp, { recursive: true, force: true });
}
