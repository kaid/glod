// Headless Helium + CDP smoke test: WYSIWYG selection toolbar, link popover,
// inline code, image upload, cover upload, publish/render and screenshots.
// Usage: node tests/ui_smoke.mjs [server_bin] [screenshot_dir]
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert';

const serverBin = path.resolve(process.argv[2] || './build/app');
const shotDir = process.argv[3] ? path.resolve(process.argv[3]) : '';
const helium = process.env.HELIUM_BIN || '/Applications/Helium.app/Contents/MacOS/Helium';
const serverPort = 18210 + Math.floor(Math.random() * 40);
const cdpPort = 9355 + Math.floor(Math.random() * 25);
const base = `http://127.0.0.1:${serverPort}`;
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'muninn-ui-smoke-'));
const tiny = path.join(tmp, 'tiny.png');
fs.writeFileSync(tiny, Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=', 'base64'));
if (shotDir) fs.mkdirSync(shotDir, { recursive: true });
const server = spawn(serverBin, [String(serverPort)], {
	env: { ...process.env, MUNINN_CONFIG: path.join(tmp, 'muninn.toml'), MUNINN_DB: path.join(tmp, 'app.db'), MUNINN_UPLOADS: path.join(tmp, 'uploads') },
	stdio: 'ignore',
});
const browser = spawn(helium, ['--headless=new', '--disable-gpu', '--no-sandbox', '--disable-dev-shm-usage', `--remote-debugging-port=${cdpPort}`,
	`--user-data-dir=${path.join(tmp, 'profile')}`, '--no-first-run', '--no-default-browser-check', '--window-size=1440,1000', 'about:blank'], { stdio: 'ignore' });
const sleep = ms => new Promise(r => setTimeout(r, ms));
let ws, seq = 0;
const pending = new Map(), errors = [];
const send = (method, params = {}) => new Promise((resolve, reject) => {
	const id = ++seq; pending.set(id, { resolve, reject });
	ws.send(JSON.stringify({ id, method, params }));
});
const ev = async expression => {
	const r = await send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
	if (r.exceptionDetails) throw new Error('eval: ' + JSON.stringify(r.exceptionDetails));
	return r.result.value;
};
const wait = async (expr, timeout = 9000) => {
	const t = Date.now();
	while (Date.now() - t < timeout) {
		try { if (await ev(expr)) return; } catch {}
		await sleep(100);
	}
	throw new Error('timeout: ' + expr);
};
async function loadedScriptPaths() {
	const raw = await ev(`JSON.stringify(performance.getEntriesByType('resource').map(r => { try { return new URL(r.name).pathname; } catch (e) { return ''; } }).filter(p => p.endsWith('.js')))`);
	return JSON.parse(raw);
}
const LAZY_SCRIPTS = ['/editor.js', '/interactions.js', '/media.js', '/presence.js', '/presence-list.js', '/admin-stories.js', '/setup.js', '/theme.js'];
const ICON_RE = '\\/icons\\.svg\\?v=[0-9a-f]+';
async function waitForScript(path, timeout = 4000) {
	const start = Date.now();
	while (Date.now() - start < timeout) {
		const state = await ev(`(() => { const s = document.querySelector('script[data-muninn-lazy="${path}"]'); if (!s) return 'missing'; return s.getAttribute('data-muninn-loaded') === '1' ? 'loaded' : 'loading'; })()`).catch(() => 'missing');
		if (state === 'loaded') return true;
		await sleep(30);
	}
	return false;
}
async function assertLazyScripts(expected, label) {
	const list = await loadedScriptPaths();
	for (const s of expected) assert(list.includes(s), `${label}: expected ${s} to load`);
	for (const s of LAZY_SCRIPTS) if (!expected.includes(s)) assert(!list.includes(s), `${label}: ${s} should not load`);
}

const goto = async url => {
	const u = new URL(url);
	const cond = `location.origin === ${JSON.stringify(u.origin)} && location.pathname === ${JSON.stringify(u.pathname)} && location.search === ${JSON.stringify(u.search)} && document.readyState === 'complete'`;
	for (let attempt = 0; attempt < 4; attempt++) {
		try { await ev(`location.assign(${JSON.stringify(url)})`); } catch {}
		try { await wait(cond, 2500); return; } catch {}
		try { await send('Page.navigate', { url }); } catch {}
		try { await wait(cond, 2500); return; } catch {}
		await sleep(150);
	}
	throw new Error('goto failed: ' + url);
};
const chooseSelect = async (triggerSelector, value) => {
	await wait(`!!document.querySelector(${JSON.stringify(triggerSelector)})?.closest('[data-andvari-select]')`, 3000);
	await ev(`(() => {
		const trig = document.querySelector(${JSON.stringify(triggerSelector)});
		const root = trig.closest('[data-andvari-select]');
		if (!root.open) trig.click();
		const item = Array.from(root.querySelectorAll('[data-select-item]')).find(el => el.getAttribute('data-value') === ${JSON.stringify(value)});
		if (!item) return false;
		item.click();
		return true;
	})()`);
	await wait(`(() => { const trig = document.querySelector(${JSON.stringify(triggerSelector)}); const root = trig?.closest('[data-andvari-select]'); return !!root && root.querySelector('input[name]')?.value === ${JSON.stringify(value)}; })()`, 3000);
};
const chooseCombobox = async (rootSelector, value) => {
	await wait(`!!document.querySelector(${JSON.stringify(rootSelector)})`, 3000);
	await ev(`(() => { const root = document.querySelector(${JSON.stringify(rootSelector)}); if (!root.open) root.querySelector('summary').click(); })()`);
	await wait(`document.querySelector(${JSON.stringify(rootSelector)})?.open === true`, 2000);
	await ev(`(() => { const root = document.querySelector(${JSON.stringify(rootSelector)}); const item = Array.from(root.querySelectorAll('[data-combobox-item]')).find(el => el.getAttribute('data-value') === ${JSON.stringify(value)}); if (!item) return false; item.click(); return true; })()`);
	await wait(`document.querySelector(${JSON.stringify(rootSelector)})?.querySelector('[data-combobox-value]')?.value === ${JSON.stringify(value)}`, 3000);
};
const EDITOR_READY = `location.pathname === '/workspace/write' && document.readyState === 'complete' && performance.now() > 2200 && !!document.querySelector('[data-editor-content][data-editor-ready="1"]') && !!document.querySelector('huginn-island[data-huginn-route][data-huginn-hydrated="1"]')`;
// Headless Chromium occasionally restarts a freshly committed navigation; wait for a
// document that survives a short observation window before driving the editor.
const stableEditor = async (timeout = 15000) => {
	const start = Date.now();
	while (Date.now() - start < timeout) {
		try {
			if (await ev(EDITOR_READY)) {
				const origin1 = await ev('performance.timeOrigin');
				await sleep(800);
				const origin2 = await ev('performance.timeOrigin');
				if (origin1 === origin2 && await ev(EDITOR_READY)) return;
			}
		} catch {}
		await sleep(150);
	}
	throw new Error('editor did not stabilise');
};
const click = async sel => { await ev(`document.querySelector(${JSON.stringify(sel)}).click()`); await sleep(140); };
const select = async word => {
	await ev(`(() => {
		const root = document.querySelector('[data-editor-content]');
		const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
		let n;
		while ((n = w.nextNode())) {
			const i = n.nodeValue.indexOf(${JSON.stringify(word)});
			if (i >= 0) {
				const r = document.createRange(); r.setStart(n, i); r.setEnd(n, i + ${JSON.stringify(word)}.length);
				const s = getSelection(); s.removeAllRanges(); s.addRange(r);
				document.dispatchEvent(new MouseEvent('mouseup', { bubbles: true }));
				return true;
			}
		}
		return false;
	})()`);
	await sleep(220);
};
const shot = async name => {
	if (!shotDir) return;
	await ev(`(() => {
		if (!document.getElementById('__shot_freeze')) {
			const st = document.createElement('style');
			st.id = '__shot_freeze';
			st.textContent = 'html{scrollbar-width:none!important}html::-webkit-scrollbar,body::-webkit-scrollbar{display:none!important;width:0!important;height:0!important}*,*::before,*::after,*::backdrop{animation:none!important;transition:none!important;caret-color:transparent!important}';
			document.head.appendChild(st);
		}
		if (!window.__shotRestore) {
			const pats = [
				[/\b(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+\d{1,2},\s+\d{4}(?:\s*·\s*\d{1,2}:\d{2})?/g, 'Jan 1, 2026'],
				[/\b(?:January|February|March|April|May|June|July|August|September|October|November|December)\s+\d{4}\b/g, 'January 2026'],
				[/\b\d{1,2}:\d{2}\b/g, '00:00'],
				[/[0-9a-fA-F]{4,}…[0-9a-fA-F]+\.png/g, 'image.png'],
			];
			const rest = [];
			document.querySelectorAll('.media-name').forEach(el => {
				const t = el.firstChild;
				if (t && t.nodeType === 3) { rest.push([t, t.nodeValue]); t.nodeValue = 'image.png'; }
			});
			const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
			let n;
			while ((n = w.nextNode())) {
				const orig = n.nodeValue;
				if (!orig) continue;
				let out = orig;
				for (const [re, rep] of pats) out = out.replace(re, rep);
				if (out !== orig) { rest.push([n, orig]); n.nodeValue = out; }
			}
			window.__shotRestore = rest;
		}
	})()`);
	const r = await send('Page.captureScreenshot', { format: 'png', fromSurface: true, captureBeyondViewport: false });
	await ev(`(() => { if (window.__shotRestore) { for (const [n, s] of window.__shotRestore) { try { n.nodeValue = s; } catch (e) {} } window.__shotRestore = null; } })()`);
	fs.writeFileSync(path.join(shotDir, name + '.png'), Buffer.from(r.data, 'base64'));
};
try {
	for (let i = 0; i < 60; i++) { try { if ((await fetch(base + '/')).ok) break; } catch {} await sleep(100); }
	let target;
	for (let i = 0; i < 60 && !target; i++) {
		try { target = (await (await fetch(`http://127.0.0.1:${cdpPort}/json/list`)).json()).find(t => t.type === 'page'); } catch {}
		if (!target) await sleep(100);
	}
	if (!target) throw new Error('no CDP target');
	ws = new WebSocket(target.webSocketDebuggerUrl);
	await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
	ws.onmessage = e => {
		const m = JSON.parse(e.data);
		if (m.id && pending.has(m.id)) {
			const p = pending.get(m.id); pending.delete(m.id);
			m.error ? p.reject(new Error(JSON.stringify(m.error))) : p.resolve(m.result);
		} else if (m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.text);
	};
	await send('Page.enable'); await send('Runtime.enable'); await send('DOM.enable');
	// First-run setup page renders before configuration.
	await goto(base + '/setup');
	await wait(`!!document.querySelector('.setup-wrap') && Array.from(document.querySelectorAll('.setup-title')).some(e => e.textContent === 'Configure Muninn')`);
	await waitForScript('/setup.js');
	await assertLazyScripts(['/setup.js'], 'setup');
	assert(await ev(`!!document.querySelector('.setup-form input[name="site_name"]') && !!document.querySelector('.setup-form [data-andvari-select] input[name="storage_backend"]') && !!document.querySelector('.setup-form [data-andvari-select] [data-select-trigger]') && !!document.querySelector('.setup-form input[name="admin_username"]')`), 'setup form should expose site, custom backend Select, and admin fields');
	assert(await ev(`!!document.querySelector('[data-setup-s3]') && document.querySelector('[data-setup-s3]').hidden`), 'S3 settings should be hidden for the filesystem backend');
	await chooseSelect('#setup-backend', 's3');
	assert(await ev(`!document.querySelector('[data-setup-s3]')?.hidden`), 'S3 settings should show when S3 backend is selected');
	await ev(`document.querySelector('#setup-backend').click()`);
	await sleep(120);
	await shot('setup_select');
	await chooseSelect('#setup-backend', 'filesystem');
	assert(await ev(`document.querySelector('[data-setup-s3]')?.hidden`), 'S3 settings should hide again for the filesystem backend');

	// Run first-run setup over HTTP and hand the admin session cookie to the browser.
	const setupBody = new URLSearchParams({
		site_name: 'Muninn', base_url: '', db_path: '', uploads_dir: 'uploads',
		storage_backend: 'filesystem', s3_endpoint: '', s3_bucket: '', s3_region: '', s3_access_key: '', s3_secret_key: '', s3_prefix: '',
		admin_username: 'ada', admin_display_name: 'Ada Lovelace', admin_password: 'secret12',
	});
	const setupRes = await fetch(base + '/setup', {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
		body: setupBody.toString(),
		redirect: 'manual',
	});
	if (setupRes.status !== 303) throw new Error('setup failed: ' + setupRes.status);
	const rawCookie = (setupRes.headers.getSetCookie() || []).find(c => c.includes('muninn_session=')) || '';
	const session = /muninn_session=([^;]+)/.exec(rawCookie);
	if (!session) throw new Error('no session cookie');
	await send('Network.enable');
	await send('Network.setCookie', { name: 'muninn_session', value: session[1], domain: '127.0.0.1', path: '/' });
	// Second account used to verify editor presence + editing lease takeover.
	const peerReg = await fetch(base + '/register', {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
		body: new URLSearchParams({ username: 'presence_peer', display_name: 'Pat Presence', password: 'secret12' }).toString(),
		redirect: 'manual',
	});
	if (peerReg.status !== 303) throw new Error('presence peer register failed: ' + peerReg.status);
	const peerRaw = (peerReg.headers.getSetCookie() || []).find(c => c.includes('muninn_session=')) || '';
	const peerMatch = /muninn_session=([^;]+)/.exec(peerRaw);
	if (!peerMatch) throw new Error('no peer session cookie');
	const peerCookie = 'muninn_session=' + peerMatch[1];
	await goto(base + '/workspace/write');
	await stableEditor();
	assert(await ev(`!document.querySelector('huginn-if')`), 'interactive editor page should not render huginn-if wrappers');
	await waitForScript('/presence.js');
	await assertLazyScripts(['/editor.js', '/presence.js'], 'editor');
	await sleep(200);
	assert(await ev(`Array.from(document.querySelectorAll('.editor-actions button[value="publish"]')).some(b => b.getClientRects().length > 0) && !Array.from(document.querySelectorAll('.editor-actions button[value="unpublish"]')).some(b => b.getClientRects().length > 0)`), 'draft editor should show Publish and not Unpublish');
	assert(await ev(`['history','notes','team'].every(k => document.querySelector('[data-editor-' + k + ']')?.classList.contains('is-hidden'))`), 'new draft should hide History/Notes/Team until saved');
	assert(await ev(`/^\\/icons\\.svg\\?v=[0-9a-f]+#undo$/.test(document.querySelector('.editor-meta-row [data-editor-undo] use')?.getAttribute('href') || '') && /^\\/icons\\.svg\\?v=[0-9a-f]+#redo$/.test(document.querySelector('.editor-meta-row [data-editor-redo] use')?.getAttribute('href') || '')`), 'undo/redo icon buttons should live in the meta row');
	await ev(`(() => {
		const t = document.querySelector('input[name="title"]');
		t.value = 'Rich Story With Images'; t.dispatchEvent(new Event('input', { bubbles: true }));
		const sub = document.querySelector('input[name="subtitle"]');
		sub.value = 'Notes on building a complete story editor'; sub.dispatchEvent(new Event('input', { bubbles: true }));
		const c = document.querySelector('[data-editor-content]'); c.focus();
		document.execCommand('insertText', false, 'Hello world sample');
	})()`);
	await sleep(120);
	// TagInput: add multiple tags with Enter/comma, remove a chip, and re-add.
	await ev(`(() => {
		const f = document.querySelector('.andvari-tag-field');
		f.focus();
		f.value = 'Writing'; f.dispatchEvent(new Event('input', { bubbles: true }));
		f.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
		f.value = 'Huginn'; f.dispatchEvent(new Event('input', { bubbles: true }));
		f.dispatchEvent(new KeyboardEvent('keydown', { key: ',', bubbles: true, cancelable: true }));
	})()`);
	await wait(`document.querySelector('input[name="tags"]')?.value === 'Writing, Huginn' && document.querySelectorAll('.andvari-tag-input [data-tag-chip]').length === 2`, 3000);
	await ev(`Array.from(document.querySelectorAll('.andvari-tag-input [data-tag-remove]')).at(-1).click()`);
	await wait(`document.querySelector('input[name="tags"]')?.value === 'Writing' && document.querySelectorAll('.andvari-tag-input [data-tag-chip]').length === 1`, 3000);
	await ev(`(() => {
		const f = document.querySelector('.andvari-tag-field');
		f.value = 'Huginn'; f.dispatchEvent(new Event('input', { bubbles: true }));
		f.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
	})()`);
	await wait(`document.querySelector('input[name="tags"]')?.value === 'Writing, Huginn' && document.querySelectorAll('.andvari-tag-input [data-tag-chip]').length === 2`, 3000);
	assert(await ev(`!document.querySelector('input[type="datetime-local"]') && !!document.querySelector('[data-andvari-datetime-picker]')`), 'schedule should use the custom date-time picker');
	await ev(`document.querySelector('.editor-meta-row').scrollIntoView({ block: 'center' })`);
	await ev(`document.querySelector('[data-dtp-trigger]').click()`);
	await wait(`document.querySelector('[data-dtp-panel]')?.hidden === false && document.querySelectorAll('[data-dtp-day]').length >= 28`, 3000);
	assert.equal(await ev(`document.querySelector('[data-andvari-datetime-picker]')?.getAttribute('data-state')`), 'open', 'date-time picker should expose data-state=open');
	assert(await ev(`!!document.querySelector('[data-dtp-month]')?.textContent.trim()`), 'calendar should render the current month');
	assert(await ev(`(() => { const p = document.querySelector('[data-dtp-panel]'); const cs = getComputedStyle(p); const day = document.querySelector('[data-dtp-day]'); const nav = document.querySelector('[data-dtp-prev]'); const link = document.querySelector('[data-dtp-today]'); return cs.borderRadius === '0px' && parseFloat(cs.borderTopWidth) >= 2 && getComputedStyle(day).borderRadius === '0px' && getComputedStyle(nav).borderRadius === '0px' && getComputedStyle(link).borderRadius === '0px'; })()`), 'workspace date-time picker should use the square Neobrutalism Admin style');
	await ev(`(() => {
		const day = Array.from(document.querySelectorAll('[data-dtp-day]')).find(b => b.getAttribute('data-dtp-day') === '15');
		if (!day) return false;
		day.click();
		const t = document.querySelector('[data-dtp-time]'); t.value = '10:30'; t.dispatchEvent(new Event('input', { bubbles: true })); t.dispatchEvent(new Event('change', { bubbles: true }));
		return true;
	})()`);
	await wait(`/^\\d{4}-\\d{2}-15T10:30$/.test(document.querySelector('input[name="scheduled_at"]')?.value || '') && document.querySelector('[data-dtp-panel]')?.hidden === false`, 3000);
	await shot('editor_schedule');
	await ev(`document.querySelector('[data-dtp-clear]').click()`);
	await wait(`document.querySelector('input[name="scheduled_at"]')?.value === '' && document.querySelector('[data-dtp-panel]')?.hidden === true`, 3000);
	assert.equal(await ev(`document.querySelector('[data-andvari-datetime-picker]')?.getAttribute('data-state')`), 'closed', 'date-time picker should expose data-state=closed');
	await ev(`document.querySelector('[data-dtp-trigger]').click()`);
	await wait(`document.querySelector('[data-dtp-panel]')?.hidden === false`, 3000);
	await ev(`document.querySelector('[data-dtp-today]').click()`);
	await wait(`/^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}$/.test(document.querySelector('input[name="scheduled_at"]')?.value || '') && document.querySelector('[data-dtp-panel]')?.hidden === true`, 3000);
	await ev(`document.querySelector('.editor-meta-row').scrollIntoView({ block: 'center' }); window.scrollTo(0, 0)`);
	await sleep(120);
	// Icon sprite: workspace shell, active Write nav, and inline SVG symbols from /icons.svg.
	assert(await ev(`/^\\/icons\\.svg\\?v=[0-9a-f]+#bold$/.test(document.querySelector('[data-sel="bold"] use')?.getAttribute('href') || '')`), 'bold tool icon should use a versioned sprite URL');
	assert(await ev(`/^\\/icons\\.svg\\?v=[0-9a-f]+#settings$/.test(document.querySelector('.admin-sidebar a[href="/workspace/account"] use')?.getAttribute('href') || '')`), 'sidebar settings icon should use a versioned sprite URL');
	assert(await ev(`!!document.querySelector('.admin-shell .admin-sidebar a.is-active[href="/workspace/write"]')`), 'editor should live inside the workspace shell with Write active');
	await ev(`document.querySelector('.editor-tags-input .andvari-tag-field').focus()`);
	assert(await ev(`getComputedStyle(document.querySelector('.editor-tags-input')).outlineStyle === 'none' && getComputedStyle(document.querySelector('.editor-tags-input .andvari-tag-field')).outlineStyle === 'none'`), 'editor tag input focus should not draw a blue outline');
	assert(await ev(`(() => { const t = document.querySelector('.editor-tags-input'); const f = t && t.querySelector('.andvari-tag-field'); return !!t && !!f && parseFloat(getComputedStyle(t).borderTopWidth) >= 1 && parseFloat(getComputedStyle(f).borderTopWidth) === 0; })()`), 'editor tag input should render a single outer frame');
	assert(await ev(`!!document.querySelector('.admin-topbar-search[data-dialog-open="command-dialog"]')`), 'workspace command palette trigger should render');
	await ev(`document.dispatchEvent(new KeyboardEvent('keydown', { key: 'k', code: 'KeyK', metaKey: true, bubbles: true, cancelable: true }))`);
	await wait(`document.getElementById('command-dialog')?.open === true`, 3000);
	await wait(`document.activeElement?.matches?.('#command-dialog [data-andvari-command-input]') === true`, 2000);
	assert(await ev(`(() => { const p = document.querySelector('#command-dialog .andvari-dialog-panel'); const cs = getComputedStyle(p); const item = document.querySelector('#command-dialog [data-command-item]'); const ics = getComputedStyle(item); const title = document.querySelector('#command-dialog .andvari-dialog-title'); const row = document.querySelector('#command-dialog [data-andvari-command] > div:first-child'); const close = document.querySelector('#command-dialog [data-dialog-close]'); const use = close && close.querySelector('svg.icon use'); return cs.borderRadius === '0px' && cs.boxShadow === 'none' && parseFloat(cs.borderTopWidth) >= 2 && ics.borderRadius === '0px' && parseFloat(getComputedStyle(title).borderBottomWidth) === 0 && parseFloat(getComputedStyle(row).borderBottomWidth) === 0 && !!use && (use.getAttribute('href') || '').includes('/icons.svg') && (use.getAttribute('href') || '').endsWith('#x'); })()`), 'workspace command palette should use the square Neobrutalism dialog style, borderless input row and sprite close icon');
	await shot('command_palette');
	assert.equal(await ev(`document.body.style.overflow`), 'hidden', 'opening command palette should lock body scroll');
	assert.equal(await ev(`document.body.getAttribute('data-andvari-scroll-lock')`), '1');
	const paletteFiltered = await ev(`(() => {
		const input = document.querySelector('#command-dialog [data-andvari-command-input]');
		input.value = 'saved stories';
		input.dispatchEvent(new Event('input', { bubbles: true }));
		const visible = Array.from(document.querySelectorAll('#command-dialog [data-command-item]')).filter(el => el.style.display !== 'none');
		return visible.length === 1 && visible[0].textContent.includes('Saved stories');
	})()`);
	assert.equal(paletteFiltered, true, 'command palette should filter to the Saved stories action');
	await ev(`document.querySelector('#command-dialog [data-dialog-close]').click()`); await wait(`document.getElementById('command-dialog')?.open === false`, 3000);
	assert.equal(await ev(`document.body.style.overflow`), '', 'closing command palette should restore body scroll');
	assert.equal(await ev(`document.body.hasAttribute('data-andvari-scroll-lock')`), false);
	assert.equal(await ev(`document.querySelector('#command-dialog [data-andvari-command-input]').value`), '', 'closing command palette should reset its query');
	await ev(`document.querySelector('.admin-topbar-search').click()`); await wait(`document.getElementById('command-dialog')?.open === true`, 3000);
	await wait(`document.activeElement?.matches?.('#command-dialog [data-andvari-command-input]') === true`, 2000);
	await ev(`document.querySelector('#command-dialog [data-dialog-close]').click()`); await wait(`document.getElementById('command-dialog')?.open === false`, 3000);
	// Fallback dialog path (no showModal): open attr, Tab wrap, Escape close, focus restore.
	const fallbackOpened = await ev(`(() => {
		const dialog = document.getElementById('command-dialog');
		const trigger = document.querySelector('.admin-topbar-search');
		dialog.showModal = undefined;
		trigger.focus();
		trigger.click();
		return dialog.open === true || dialog.hasAttribute('open');
	})()`);
	assert.equal(fallbackOpened, true, 'fallback dialog should open without showModal');
	assert.equal(await ev(`document.body.style.overflow`), 'hidden', 'fallback dialog should also lock body scroll');
	await wait(`document.activeElement?.matches?.('#command-dialog [data-andvari-command-input]') === true`, 2000);
	const tabTrap = await ev(`(() => {
		const dialog = document.getElementById('command-dialog');
		const list = Array.from(dialog.querySelectorAll('a[href], button:not([disabled]), input:not([disabled]):not([type="hidden"]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])')).filter(el => el.getClientRects().length > 0);
		if (list.length < 2) return false;
		window.__andvariTrapFirst = list[0];
		window.__andvariTrapLast = list[list.length - 1];
		window.__andvariTrapLast.focus();
		window.__andvariTrapLast.dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', bubbles: true, cancelable: true }));
		if (document.activeElement !== window.__andvariTrapFirst) return false;
		window.__andvariTrapFirst.focus();
		window.__andvariTrapFirst.dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', shiftKey: true, bubbles: true, cancelable: true }));
		return document.activeElement === window.__andvariTrapLast;
	})()`);
	assert.equal(tabTrap, true, 'fallback dialog Tab should wrap between first and last focusable elements');
	await ev(`(() => {
		const dialog = document.getElementById('command-dialog');
		window.__andvariTrapFirst.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
		delete dialog.showModal;
		delete window.__andvariTrapFirst; delete window.__andvariTrapLast;
	})()`);
	await wait(`document.getElementById('command-dialog')?.open === false`, 3000);
	assert.equal(await ev(`document.body.style.overflow`), '', 'closing fallback dialog should restore body scroll');
	await wait(`document.activeElement === document.querySelector('.admin-topbar-search')`, 2000);
	assert(await ev(`/^\\/icons\\.svg\\?v=[0-9a-f]+#arrow-left$/.test(document.querySelector('.editor-back use')?.getAttribute('href') || '')`), 'editor back icon should use a versioned sprite URL');
	assert.equal(await ev(`document.querySelectorAll('.editor-toolbar').length`), 0, 'fixed toolbar should be gone');
	const sprite = await fetch(base + '/icons.svg');
	assert.equal(sprite.status, 200);
	assert.match(sprite.headers.get('content-type') || '', /image\/svg\+xml/);
	assert((await sprite.text()).includes('<symbol id="clap"'), 'sprite must expose the clap symbol');
	await select('world');
	assert(await ev(`!document.querySelector('[data-selection-toolbar]').classList.contains('is-hidden')`), 'selection toolbar not visible');
	assert(await ev(`/^\\/icons\\.svg\\?v=[0-9a-f]+#code$/.test(document.querySelector('[data-sel="code"] use')?.getAttribute('href') || '')`), 'code tool icon should use a versioned sprite URL');
	await click('[data-sel="bold"]');
	await select('sample');
	await click('[data-sel="link"]');
	assert(await ev(`!document.querySelector('[data-link-popover]').classList.contains('is-hidden')`), 'link popover not visible');
	await ev(`(() => { document.querySelector('[data-link-url]').value = 'https://example.com'; document.querySelector('[data-link-apply]').click(); })()`);
	await sleep(180);
	assert(await ev(`!!document.querySelector('[data-editor-content] a[href="https://example.com"]')`), 'link not created');
	await select('sample');
	await sleep(140);
	const linkOnlyButtons = await ev(`(() => {
		const state = k => { const b = document.querySelector('[data-sel="' + k + '"]'); return { active: b.classList.contains('is-active'), mixed: b.classList.contains('is-mixed') }; };
		return { bold: state('bold'), italic: state('italic'), code: state('code'), link: state('link') };
	})()`);
	assert.equal(linkOnlyButtons.link.active, true, 'link toolbar button should be active on linked text: ' + JSON.stringify(linkOnlyButtons));
	assert.equal(linkOnlyButtons.bold.active, false, 'plain link must not activate bold: ' + JSON.stringify(linkOnlyButtons));
	assert.equal(linkOnlyButtons.italic.active, false, 'plain link must not activate italic');
	assert.equal(linkOnlyButtons.code.active, false, 'plain link must not activate code');
	const linkEditorStyle = await ev(`(() => {
		const a = document.querySelector('[data-editor-content] a[href="https://example.com"]');
		const root = document.querySelector('[data-editor-content]');
		if (!a || !root) return null;
		const cs = getComputedStyle(a), rs = getComputedStyle(root);
		return { deco: cs.textDecorationLine, color: cs.color, bg: cs.backgroundColor, ink: rs.color };
	})()`);
	assert(linkEditorStyle && linkEditorStyle.deco.includes('underline'), 'editor link should be underlined: ' + JSON.stringify(linkEditorStyle));
	assert(linkEditorStyle.color !== linkEditorStyle.ink, 'editor link color should differ from body text: ' + JSON.stringify(linkEditorStyle));
	assert(!/rgba\(0, 0, 0, 0\)|transparent/.test(linkEditorStyle.bg), 'editor link should have a visible highlight background: ' + JSON.stringify(linkEditorStyle));
	await select('sample');
	await click('[data-sel="link"]');
	await ev(`document.querySelector('[data-link-remove]').click()`);
	await sleep(180);
	assert(await ev(`!document.querySelector('[data-editor-content] a[href="https://example.com"]')`), 'unlink should remove the anchor');
	await select('sample');
	await click('[data-sel="link"]');
	await ev(`(() => { document.querySelector('[data-link-url]').value = 'https://example.com'; document.querySelector('[data-link-apply]').click(); })()`);
	await sleep(180);
	assert(await ev(`!!document.querySelector('[data-editor-content] a[href="https://example.com"]')`), 'link should be reapplied after unlink');
	await select('Hello');
	await click('[data-sel="code"]');
	assert(await ev(`!!document.querySelector('[data-editor-content] code')`), 'inline code not created');

