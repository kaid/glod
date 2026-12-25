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
			st.textContent = '*,*::before,*::after,*::backdrop{animation:none!important;transition:none!important;caret-color:transparent!important}';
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

	// Toggles: pressing the same format twice must remove it again.
	const hasBold = `!!Array.from(document.querySelectorAll('[data-editor-content] strong, [data-editor-content] b')).find(e => e.textContent === 'world')`;
	await select('world');
	await click('[data-sel="bold"]');
	assert.equal(await ev(hasBold), false, 'bold toggle off failed');
	await click('[data-sel="bold"]');
	assert.equal(await ev(hasBold), true, 'bold toggle on failed');

	const hasSampleCode = `!!Array.from(document.querySelectorAll('[data-editor-content] code')).find(e => e.textContent === 'sample')`;
	await select('sample');
	await click('[data-sel="code"]');
	assert.equal(await ev(hasSampleCode), true, 'inline code wrap failed');
	await click('[data-sel="code"]');
	assert.equal(await ev(hasSampleCode), false, 'inline code toggle off failed');

	// Multi-line inline code should wrap each block/line separately (never block nodes inside code).
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const p1 = document.createElement('p'); p1.textContent = 'Multi code one';
		const p2 = document.createElement('p'); p2.textContent = 'Multi code two';
		const p3 = document.createElement('p'); p3.textContent = 'Multi code three';
		c.appendChild(p1); c.appendChild(p2); c.appendChild(p3);
		const r = document.createRange();
		r.setStart(p1.firstChild, 0);
		r.setEnd(p3.firstChild, p3.firstChild.nodeValue.length);
		const s = getSelection(); s.removeAllRanges(); s.addRange(r);
	})()`);
	await click('[data-sel="code"]');
	const multiLineCode = await ev(`(() => {
		const blocks = Array.from(document.querySelectorAll('[data-editor-content] p')).filter(p => p.textContent.startsWith('Multi code'));
		return {
			count: blocks.length,
			each: blocks.every(p => p.querySelectorAll(':scope > code').length === 1),
			nestedBlock: !!document.querySelector('[data-editor-content] code p, [data-editor-content] code div, [data-editor-content] code br'),
			texts: blocks.map(p => p.querySelector(':scope > code')?.textContent || '')
		};
	})()`);
	assert.equal(multiLineCode.count, 3);
	assert.equal(multiLineCode.each, true, 'multi-line code should create one inline code per paragraph: ' + JSON.stringify(multiLineCode));
	assert.equal(multiLineCode.nestedBlock, false, 'inline code must not contain block elements or br');
	assert.equal(multiLineCode.texts.join('|'), 'Multi code one|Multi code two|Multi code three');
	await click('[data-sel="code"]');
	const multiLineCodeOff = await ev(`Array.from(document.querySelectorAll('[data-editor-content] p')).filter(p => p.textContent.startsWith('Multi code')).every(p => !p.querySelector('code'))`);
	assert.equal(multiLineCodeOff, true, 'multi-line code toggle off should remove all per-line code wrappers');
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const pb = document.createElement('p'); pb.innerHTML = 'Line br one<br>Line br two';
		c.appendChild(pb);
		const r = document.createRange();
		r.setStart(pb.firstChild, 0);
		r.setEnd(pb.lastChild, pb.lastChild.nodeValue.length);
		const s = getSelection(); s.removeAllRanges(); s.addRange(r);
	})()`);
	await click('[data-sel="code"]');
	const brLineCode = await ev(`(() => {
		const p = Array.from(document.querySelectorAll('[data-editor-content] p')).find(p => p.textContent.includes('Line br one'));
		if (!p) return null;
		return { codes: Array.from(p.querySelectorAll('code')).map(c => c.textContent), nestedBr: !!p.querySelector('code br') };
	})()`);
	assert.deepEqual(brLineCode, { codes: ['Line br one', 'Line br two'], nestedBr: false }, 'inline code should split at line breaks');
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		Array.from(c.querySelectorAll('p')).filter(p => p.textContent.startsWith('Multi code') || p.textContent.includes('Line br')).forEach(p => p.remove());
		if (!c.firstElementChild) c.innerHTML = '<p><br></p>';
	})()`);

	// Interleaved inline styles: link + bold + mixed selection state.
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const p = document.createElement('p'); p.textContent = 'Overlap alpha beta';
		c.appendChild(p);
	})()`);
	await select('alpha');
	await click('[data-sel="link"]');
	await ev(`(() => { document.querySelector('[data-link-url]').value = 'https://overlap.example'; document.querySelector('[data-link-apply]').click(); })()`);
	await sleep(180);
	await select('alpha');
	await click('[data-sel="bold"]');
	await sleep(120);
	await select('alpha');
	await sleep(120);
	const overlapState = await ev(`(() => {
		const p = Array.from(document.querySelectorAll('[data-editor-content] p')).find(p => p.textContent.includes('Overlap alpha'));
		const a = p && Array.from(p.querySelectorAll('a')).find(a => a.textContent.includes('alpha'));
		const strong = p && Array.from(p.querySelectorAll('strong, b')).find(e => e.textContent.includes('alpha'));
		const state = k => { const b = document.querySelector('[data-sel="' + k + '"]'); return { active: b.classList.contains('is-active'), mixed: b.classList.contains('is-mixed') }; };
		return { hasLink: !!a, href: a?.getAttribute('href'), hasBold: !!strong, bold: state('bold'), link: state('link') };
	})()`);
	assert.equal(overlapState.href, 'https://overlap.example', 'overlap link href should persist: ' + JSON.stringify(overlapState));
	assert.equal(overlapState.hasBold, true, 'bold should nest with link: ' + JSON.stringify(overlapState));
	assert.equal(overlapState.bold.active, true, 'bold button should be active on bold+link text: ' + JSON.stringify(overlapState));
	assert.equal(overlapState.link.active, true, 'link button should stay active on bold+link text: ' + JSON.stringify(overlapState));
	// Mixed selection across styled and plain text should show mixed, not fully active.
	await ev(`(() => {
		const p = Array.from(document.querySelectorAll('[data-editor-content] p')).find(p => p.textContent.includes('Overlap alpha'));
		if (!p) return;
		const walker = document.createTreeWalker(p, NodeFilter.SHOW_TEXT);
		let alpha = null, beta = null, n;
		while ((n = walker.nextNode())) {
			if (n.nodeValue.includes('alpha')) alpha = n;
			if (n.nodeValue.includes('beta')) beta = n;
		}
		if (!alpha || !beta) return;
		const r = document.createRange();
		r.setStart(alpha, alpha.nodeValue.indexOf('alpha'));
		r.setEnd(beta, beta.nodeValue.indexOf('beta') + 4);
		const sel = getSelection(); sel.removeAllRanges(); sel.addRange(r);
	})()`);
	await sleep(140);
	const mixedState = await ev(`(() => {
		const state = k => { const b = document.querySelector('[data-sel="' + k + '"]'); return { active: b.classList.contains('is-active'), mixed: b.classList.contains('is-mixed') }; };
		return { bold: state('bold'), link: state('link') };
	})()`);
	assert.equal(mixedState.bold.mixed, true, 'mixed bold selection should be marked mixed: ' + JSON.stringify(mixedState));
	assert.equal(mixedState.bold.active, false, 'mixed bold selection must not be fully active');
	assert.equal(mixedState.link.mixed, true, 'mixed link selection should be marked mixed: ' + JSON.stringify(mixedState));
	assert.equal(mixedState.link.active, false, 'mixed link selection must not be fully active');
	// Toggling bold off on linked text keeps the link, removes bold.
	await select('alpha');
	await click('[data-sel="bold"]');
	await sleep(120);
	const unBold = await ev(`(() => {
		const p = Array.from(document.querySelectorAll('[data-editor-content] p')).find(p => p.textContent.includes('Overlap alpha'));
		const a = p && Array.from(p.querySelectorAll('a')).find(a => a.textContent.includes('alpha'));
		const strong = p && Array.from(p.querySelectorAll('strong, b')).find(e => e.textContent.includes('alpha'));
		return { hasLink: !!a, href: a?.getAttribute('href'), hasBold: !!strong };
	})()`);
	assert.equal(unBold.hasLink, true, 'removing bold should preserve link: ' + JSON.stringify(unBold));
	assert.equal(unBold.hasBold, false, 'bold toggle off should remove bold around linked text');
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		Array.from(c.querySelectorAll('p')).filter(p => p.textContent.includes('Overlap alpha')).forEach(p => p.remove());
	})()`);

	const press = (key, code, mods) => ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		c.focus();
		c.dispatchEvent(new KeyboardEvent('keydown', ${JSON.stringify({ key, code, bubbles: true, cancelable: true, ctrlKey: true, altKey: false, shiftKey: false, metaKey: false, ...mods })}));
		return true;
	})()`);
	const blockTag = `document.querySelector('[data-editor-content]').firstElementChild.tagName`;
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const p = c.querySelector('p');
		if (!p) return false;
		const r = document.createRange();
		const walker = document.createTreeWalker(p, NodeFilter.SHOW_TEXT);
		const node = walker.nextNode();
		if (node && node.nodeValue.length > 0) { r.setStart(node, Math.min(1, node.nodeValue.length)); r.collapse(true); }
		else { r.selectNodeContents(p); r.collapse(true); }
		const s = getSelection(); s.removeAllRanges(); s.addRange(r);
		return true;
	})()`);
	await press('7', 'Digit7', { shiftKey: true });
	assert.equal(await ev(blockTag), 'UL', 'list toggle on failed');
	await press('7', 'Digit7', { shiftKey: true });
	assert.equal(await ev(blockTag), 'P', 'list toggle off failed');
	await press('2', 'Digit2', { altKey: true });
	assert.equal(await ev(blockTag), 'H2', 'heading toggle on failed');
	await press('2', 'Digit2', { altKey: true });
	assert.equal(await ev(blockTag), 'P', 'heading toggle off failed');

	// Markdown input shortcuts + slash-menu filtering/keyboard selection.
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const p = document.createElement('p'); p.innerHTML = '<br>'; c.appendChild(p); c.focus();
		const r = document.createRange(); r.setStart(p, 0); r.collapse(true);
		const s = getSelection(); s.removeAllRanges(); s.addRange(r);
	})()`);
	await send('Input.insertText', { text: '# ' }); await sleep(120);
	await send('Input.insertText', { text: 'Shortcut Heading' }); await sleep(150);
	assert(await ev(`!!Array.from(document.querySelectorAll('[data-editor-content] h2')).find(h => h.textContent === 'Shortcut Heading')`), 'markdown heading shortcut failed');
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const p = document.createElement('p'); p.innerHTML = '<br>'; c.appendChild(p); c.focus();
		const r = document.createRange(); r.setStart(p, 0); r.collapse(true);
		const s = getSelection(); s.removeAllRanges(); s.addRange(r);
	})()`);
	await send('Input.insertText', { text: '/sub' }); await sleep(250);
	const slash = await ev(`(() => {
		const m = document.querySelector('[data-slash-menu]');
		const items = Array.from(m.querySelectorAll('.slash-item')).filter(e => e.style.display !== 'none');
		return { open: !m.classList.contains('is-hidden'), labels: items.map(e => e.textContent.trim()) };
	})()`);
	assert.equal(slash.open, true); assert.equal(slash.labels.length, 1); assert.match(slash.labels[0], /Subheading/);
	await send('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13, nativeVirtualKeyCode: 13 });
	await send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13, nativeVirtualKeyCode: 13 });
	await sleep(200);
	await send('Input.insertText', { text: 'Subheading via slash' }); await sleep(150);
	assert(await ev(`!!Array.from(document.querySelectorAll('[data-editor-content] h3')).find(h => h.textContent === 'Subheading via slash')`), 'slash menu keyboard selection failed');

	// Undo/redo toolbar + keyboard history.
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const p = document.createElement('p'); p.innerHTML = '<br>'; c.appendChild(p); c.focus();
		const r = document.createRange(); r.setStart(p, 0); r.collapse(true);
		const s = getSelection(); s.removeAllRanges(); s.addRange(r);
		return true;
	})()`);
	await send('Input.insertText', { text: 'Undo Probe' }); await sleep(550);
	assert(await ev(`document.querySelector('[data-editor-content]').textContent.includes('Undo Probe')`), 'probe text not inserted');
	assert.equal(await ev(`document.querySelector('[data-editor-undo]').disabled`), false, 'undo button should enable');
	await ev(`document.querySelector('[data-editor-undo]').click()`); await sleep(180);
	assert(!(await ev(`document.querySelector('[data-editor-content]').textContent.includes('Undo Probe')`)), 'undo did not remove typed text');
	assert.equal(await ev(`document.querySelector('[data-editor-redo]').disabled`), false, 'redo button should enable');
	await ev(`document.querySelector('[data-editor-redo]').click()`); await sleep(180);
	assert(await ev(`document.querySelector('[data-editor-content]').textContent.includes('Undo Probe')`), 'redo did not restore typed text');
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const p = Array.from(c.querySelectorAll('p')).find(x => x.textContent.includes('Undo Probe'));
		if (!p) return false;
		const r = document.createRange();
		const node = p.firstChild || p;
		r.selectNodeContents(p); r.collapse(false);
		const s = getSelection(); s.removeAllRanges(); s.addRange(r);
		c.focus();
		const ev = new KeyboardEvent('keydown', { key: 'z', code: 'KeyZ', bubbles: true, cancelable: true, ctrlKey: true, metaKey: false, altKey: false, shiftKey: false });
		c.dispatchEvent(ev);
		return true;
	})()`); await sleep(180);
	assert(!(await ev(`document.querySelector('[data-editor-content]').textContent.includes('Undo Probe')`)), 'Ctrl+Z did not undo');
	// Restore the probe via redo for subsequent checks, then insert a fresh probe state and clean it later the same way.
	await ev(`document.querySelector('[data-editor-redo]').click()`); await sleep(150);
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const p = Array.from(c.querySelectorAll('p')).find(x => x.textContent.includes('Undo Probe'));
		if (!p) return false;
		p.parentNode.removeChild(p);
		c.dispatchEvent(new Event('input', { bubbles: true }));
		return true;
	})()`); await sleep(450);
	assert(!(await ev(`document.querySelector('[data-editor-content]').textContent.includes('Undo Probe')`)), 'probe cleanup failed');

	// Block drag handle + synthetic drag reorder (then undo restores order).
	const orderBeforeDnd = await ev(`Array.from(document.querySelector('[data-editor-content]').children).map(e => e.tagName).join(',')`);
	await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const first = c.children[0];
		const r = first.getBoundingClientRect();
		first.dispatchEvent(new MouseEvent('mousemove', { bubbles: true, clientX: r.left + 12, clientY: r.top + 8 }));
		return true;
	})()`); await sleep(40);
	assert.equal(await ev(`document.querySelector('[data-drag-handle]')?.style.display`), 'flex', 'drag handle should appear on hover');
	const handleGeom = await ev(`(() => {
		const h = document.querySelector('[data-drag-handle]');
		const hr = h.getBoundingClientRect();
		const host = document.querySelector('.admin-content').getBoundingClientRect();
		const block = document.querySelector('[data-editor-content]').children[0].getBoundingClientRect();
		return { leftFromHost: hr.left - host.left, gapToBlock: block.left - hr.right };
	})()`);
	assert(handleGeom.leftFromHost >= 7, 'drag handle should clear the workspace sidebar edge');
	assert(handleGeom.gapToBlock >= -0.5, 'drag handle should not overlap block content');
	const handleGutter = await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const outside = document.querySelector('.admin-content');
		const h = document.querySelector('[data-drag-handle]');
		const hr = h.getBoundingClientRect();
		outside.dispatchEvent(new MouseEvent('mousemove', { bubbles: true, clientX: hr.right + 10, clientY: hr.top + 10 }));
		return h.style.display;
	})()`);
	assert.equal(handleGutter, 'flex', 'drag handle should stay visible while moving across the gutter to the handle');
	const dragged = await ev(`(() => {
		const c = document.querySelector('[data-editor-content]');
		const handle = document.querySelector('[data-drag-handle]');
		const blocks = Array.from(c.children);
		if (!handle || blocks.length < 2) return false;
		const r = blocks[1].getBoundingClientRect();
		handle.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, clientX: 0, clientY: 0 }));
		document.dispatchEvent(new MouseEvent('mousemove', { bubbles: true, clientX: r.left + 20, clientY: r.bottom - 2 }));
		document.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, clientX: r.left + 20, clientY: r.bottom - 2 }));
		return true;
	})()`);
	assert.equal(dragged, true, 'drag setup failed');
	await sleep(180);
	const orderAfterDnd = await ev(`Array.from(document.querySelector('[data-editor-content]').children).map(e => e.tagName).join(',')`);
	assert.notEqual(orderAfterDnd, orderBeforeDnd, 'dragging the first block did not reorder blocks');
	await ev(`document.querySelector('[data-editor-undo]').click()`); await sleep(150);
	const orderUndone = await ev(`Array.from(document.querySelector('[data-editor-content]').children).map(e => e.tagName).join(',')`);
	assert.equal(orderUndone, orderBeforeDnd, 'undo should restore block order after drag');

	assert(await ev(`!!Array.from(document.querySelectorAll('[data-editor-content] h3')).find(h => h.textContent === 'Subheading via slash')`), 'slash menu keyboard selection failed');

	const doc = await send('DOM.getDocument');
	const imgNode = await send('DOM.querySelector', { nodeId: doc.root.nodeId, selector: '[data-image-input]' });
	await send('DOM.setFileInputFiles', { nodeId: imgNode.nodeId, files: [tiny] });
	await wait(`!!document.querySelector('[data-editor-content] figure img')`);
	// Keep upload mtimes on distinct seconds so media ordering is deterministic.
	await sleep(1100);
	// Image selection toolbar: alt text edit.
	await ev(`document.querySelector('[data-editor-content] figure img').click()`); await sleep(160);
	assert(await ev(`!document.querySelector('[data-image-toolbar]').classList.contains('is-hidden')`), 'image toolbar not visible');
	await ev(`window.prompt = () => 'Tiny alt'; document.querySelector('[data-img-action="alt"]').click();`); await sleep(160);
	assert.equal(await ev(`document.querySelector('[data-editor-content] figure img').getAttribute('alt')`), 'Tiny alt');

	// Drag/drop image upload via DataTransfer.
	const b64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
	await ev(`(async () => {
		const bytes = Uint8Array.from(atob(${JSON.stringify(b64)}), c => c.charCodeAt(0));
		const file = new File([bytes], 'drop.png', { type: 'image/png' });
		const dt = new DataTransfer(); dt.items.add(file);
		const c = document.querySelector('[data-editor-content]');
		const r = c.getBoundingClientRect();
		c.dispatchEvent(new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: dt, clientX: r.left + 40, clientY: r.top + 40 }));
	})()`);
	await wait(`!!document.querySelector('[data-editor-content] figure img[alt="drop"]')`, 9000);
	await sleep(1100);

	const coverNode = await send('DOM.querySelector', { nodeId: doc.root.nodeId, selector: '[data-cover-input]' });
	await send('DOM.setFileInputFiles', { nodeId: coverNode.nodeId, files: [tiny] });
	await wait(`!!document.querySelector('[data-cover-preview] img')`);
	await wait(`document.querySelector('[data-save-status]').textContent.startsWith('Saved')`);
	const editorModel = JSON.parse(await ev(`document.querySelector('[data-editor-content-json]')?.value || '{}'`));
	assert.equal(editorModel.version, 1, 'editor should expose content model JSON');
	assert(Array.isArray(editorModel.blocks) && editorModel.blocks.length > 0, 'editor should serialize content blocks: ' + JSON.stringify(editorModel.blocks));
	assert(editorModel.blocks.every(b => typeof b.id === 'string' && /^[A-Za-z0-9_.-]{1,64}$/.test(b.id)), 'editor blocks carry stable ids');
	assert(editorModel.blocks.some(b => b.type === 'paragraph' && /Hello/.test(b.html || '') && /sample/.test(b.html || '')), 'paragraph emitted by editor content model');
	assert(editorModel.blocks.some(b => b.type === 'heading' && (b.level === 2 || b.level === 3)), 'heading emitted by editor content model');
	assert(editorModel.blocks.some(b => b.type === 'image' && /^\/uploads\//.test(b.src || '')), 'uploaded image emitted as image block');
	await shot('editor');
	await click('button[value="publish"]');
	await wait(`location.pathname === '/story/1' && !!document.querySelector('.story-cover img') && !!document.querySelector('.story-body figure img')`);
	assert(await ev(`!document.querySelector('huginn-slot, huginn-slot-content, huginn-slot-fallback, huginn-raw, huginn-each, huginn-await, huginn-if')`), 'story page should render slots and raw HTML without wrapper elements');
	assert(await ev(`!!document.querySelector('.bookmark-btn')`), 'story page should render bookmark button');
	await waitForScript('/interactions.js');
	await assertLazyScripts(['/interactions.js', '/theme.js'], 'story');
	await sleep(400);
	const r = JSON.parse(await ev(`JSON.stringify({
		cover: !!document.querySelector('.story-cover img'),
		figure: !!document.querySelector('.story-body figure img'),
		code: !!document.querySelector('.story-body code'),
		link: document.querySelector('.story-body a')?.getAttribute('href'),
		strong: document.querySelector('.story-body strong')?.textContent,
		dek: document.querySelector('.story-dek')?.textContent,
		tagCount: document.querySelectorAll('.story-tag').length,
		firstTagHref: document.querySelector('.story-tag')?.getAttribute('href')
	})`));
	assert.equal(r.cover, true); assert.equal(r.figure, true); assert.equal(r.code, true);
	assert.equal(r.link, 'https://example.com'); assert.equal(r.strong, 'world');
	assert.equal(r.dek, 'Notes on building a complete story editor');
	assert.equal(r.tagCount, 2);
	assert.equal(r.firstTagHref, '/tag/writing');
	assert(await ev(`(() => {
		const a = document.querySelector('.story-article')?.getBoundingClientRect().width || 0;
		const layout = document.querySelector('.story-layout');
		const aside = document.querySelector('.story-aside');
		const body = document.querySelector('[data-story-body]');
		const toc = document.querySelector('.story-toc-desktop');
		return !!layout && !!body && !!toc && !!aside && a <= 780 && getComputedStyle(aside).position === 'sticky';
	})()`), 'story page should use the editorial layout with a fixed side TOC');
	const tocState = JSON.parse(await ev(`JSON.stringify({
		multiple: document.querySelectorAll('.story-toc-desktop .story-toc-link').length >= 2,
		ids: [...document.querySelectorAll('.story-body h2, .story-body h3')].every(h => h.id && document.getElementById(h.id)),
		active: !!document.querySelector('.story-toc-desktop .story-toc-link.is-on'),
		emptyError: !document.querySelector('.comment-error'),
		related: document.querySelectorAll('.story-related-card').length,
		relatedSection: !!document.querySelector('.story-related')
	})`));
	assert.equal(tocState.multiple, true, 'story TOC should list body headings');
	assert.equal(tocState.ids, true, 'story headings should receive anchor ids');
	assert.equal(tocState.active, true, 'story TOC should mark the active section');
	assert.equal(tocState.emptyError, true, 'empty comment error box should not render');
	assert.equal(!tocState.relatedSection || tocState.related > 0, true, 'story related section should only render with cards');
	assert(await ev(`/^\\/icons\\.svg\\?v=[0-9a-f]+#clap$/.test(document.querySelector('.clap-btn use')?.getAttribute('href') || '')`), 'clap icon should use a versioned sprite URL');
	assert(await ev(`Array.from(document.querySelectorAll('.story-tags use')).length === 0`), 'tags stay text-only');

	// Claps: click batching updates the counter via the HTML fragment endpoint.
	await ev(`(() => {
		const b = document.querySelector('[data-clap-button]');
		b.click(); b.click(); b.click();
	})()`);
	await wait(`document.querySelector('.clap-count')?.textContent === '3'`);
	await sleep(650);
	assert.equal(await ev(`document.querySelector('.clap-count').textContent`), '3');
	assert.equal(await ev(`document.querySelector('[data-clap-button]').getAttribute('data-clap-mine')`), '3');
	assert(await ev(`(() => { const b = document.querySelector('[data-clap-button]'); return b.classList.contains('is-clapped') && getComputedStyle(b).backgroundColor === 'rgb(247, 196, 26)' && getComputedStyle(b).color === 'rgb(13, 13, 11)'; })()`), 'clapped button should use ochre fill instead of turning all black');

	// Comments: submit the same-page form action and morph in the new response.
	await ev(`(() => {
		const t = document.querySelector('.comment-input');
		t.value = 'Loved this piece!'; t.dispatchEvent(new Event('input', { bubbles: true }));
		document.querySelector('.comment-submit').click();
	})()`);
	await wait(`document.querySelector('.comments-heading')?.textContent === 'Responses (1)' && Array.from(document.querySelectorAll('.comment-body')).some(e => e.textContent === 'Loved this piece!')`, 8000);
	assert.equal(await ev(`document.querySelector('.comment-author')?.textContent`), 'Ada Lovelace');
	assert.deepEqual(errors, []);
	// Nested reply via the details reply form.
	await ev(`(() => {
		const first = document.querySelector('.comment-item');
		if (!first) return false;
		const det = first.querySelector('.comment-reply');
		if (!det) return false;
		det.open = true;
		const ta = det.querySelector('textarea');
		ta.value = 'Replying inside the thread'; ta.dispatchEvent(new Event('input', { bubbles: true }));
		det.querySelector('.comment-submit').click();
		return true;
	})()`);
	await wait(`document.querySelector('.comments-heading')?.textContent === 'Responses (2)' && !!document.querySelector('.comment-item.is-reply')`, 8000);
	assert.equal(await ev(`document.querySelector('.comment-item.is-reply .comment-body')?.textContent`), 'Replying inside the thread');
	await shot('story');

	// Settings: edit display name + bio, then check the profile page.
	await goto(base + '/workspace/account');
	await wait(`!!document.querySelector('form[action="/workspace/account"] input[name="display_name"]') && !!document.querySelector('input[name="current_password"]')`);
	await waitForScript('/interactions.js');
	await assertLazyScripts(['/interactions.js'], 'account');
	assert(await ev(`document.querySelectorAll('.settings-card .settings-actions').length === 4 && !Array.from(document.querySelectorAll('.settings-actions')).some(a => a.closest('.settings-card') === null)`), 'account actions should live inside their cards');
	assert(await ev(`!!document.querySelector('input[name="email"]') && document.querySelectorAll('input[name^="notify_"]').length === 4`), 'account page should expose email and notification preference controls');
	assert(await ev(`(() => { const a = document.querySelector('.settings-actions a'); return a?.getAttribute('href') === '/u/ada'; })()`), 'View profile link should point at the resolved username route');
	await shot('account_settings');
	await ev(`(() => {
		const name = document.querySelector('input[name="display_name"]');
		name.value = 'Ada L.'; name.dispatchEvent(new Event('input', { bubbles: true }));
		const bio = document.querySelector('textarea[name="bio"]');
		bio.value = 'Writing about compilers and stories.'; bio.dispatchEvent(new Event('input', { bubbles: true }));
		document.querySelector('form[action="/workspace/account"] button[type=submit]').click();
	})()`);
	await wait(`location.pathname === '/workspace/account' && !!document.querySelector('.settings-saved')`, 10000);
	await wait(`Array.from(document.querySelectorAll('.andvari-toast')).some(t => t.textContent === 'Profile saved.')`, 4000);
	// Headless Chromium occasionally restarts a fresh navigation; wait for a stable
	// document and retry if the first attempt is superseded.
	await sleep(400);
	for (let attempt = 0; attempt < 4; attempt++) {
		await goto(base + '/u/ada');
		try {
			await wait(`document.readyState === 'complete' && location.pathname === '/u/ada' && document.querySelector('.profile-name')?.textContent === 'Ada L.'`, 7000);
			const origin = await ev('performance.timeOrigin');
			await sleep(350);
			if (origin === await ev('performance.timeOrigin')) break;
		} catch (err) {
			if (attempt === 3) {
				console.log('PROFILE FAIL', await ev(`JSON.stringify({loc:location.href, rs:document.readyState, name:document.querySelector('.profile-name')?.textContent, body:document.body.innerText.slice(0,120)})`));
				throw err;
			}
		}
		await sleep(400);
	}
	assert.equal(await ev(`document.querySelector('.profile-bio')?.textContent`), 'Writing about compilers and stories.');
	await shot('profile');

	// Draft library filters and trash/restore: make a draft, trash it, restore it.
	await goto(base + '/workspace/write');
	await stableEditor();
	await ev(`(() => {
		const t = document.querySelector('input[name="title"]');
		t.value = 'Draft For Trash'; t.dispatchEvent(new Event('input', { bubbles: true }));
		const c = document.querySelector('[data-editor-content]'); c.focus();
		document.execCommand('insertText', false, 'Draft body');
	})()`);
	await wait(`document.querySelector('[data-save-status]').textContent.startsWith('Saved')`, 12000);
	assert(await ev(`!!document.querySelector('button[value="submit_review"]')`), 'submit-for-review button should render in editor');
	const savedId = await ev(`document.querySelector('[data-editor-form] input[name="id"]').value`);
	assert(savedId, 'autosave should assign a story id');
	assert.equal(await ev(`document.querySelector('.editor-actions a[href*="/revisions"]')?.getAttribute('href')`), `/workspace/story/${savedId}/revisions`, 'history link should point at nested revision route');
	assert.equal(await ev(`document.querySelector('[data-editor-notes]')?.getAttribute('href')`), `/workspace/story/${savedId}/notes`, 'notes link should point at nested workspace note route');
	assert.equal(await ev(`document.querySelector('[data-editor-team]')?.getAttribute('href')`), `/workspace/story/${savedId}/team`, 'team link should point at nested workspace team route');
	assert(await ev(`!document.querySelector('[data-editor-history]')?.classList.contains('is-hidden') && !document.querySelector('[data-editor-notes]')?.classList.contains('is-hidden') && !document.querySelector('[data-editor-team]')?.classList.contains('is-hidden')`), 'saved draft should reveal History/Notes/Team links');
	assert(await ev(`!!document.querySelector('[data-editor-presence]')`), 'editor should expose presence slot');
	const addPeerCollab = await fetch(base + `/workspace/story/${savedId}/team`, {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded', Cookie: 'muninn_session=' + session[1] },
		body: new URLSearchParams({ story_id: savedId, intent: 'add_collab', username: 'presence_peer' }).toString(),
		redirect: 'manual',
	});
	assert.equal(addPeerCollab.status, 303, 'admin should add the presence peer as co-author');
	const peerPresence = await fetch(base + '/fragments/presence', {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'X-Huginn-Fragment': '1', Cookie: peerCookie },
		body: new URLSearchParams({ story_id: savedId, tab_id: 'peer-tab', editing: '1', wants_lease: '1' }).toString(),
	});
	assert.equal(peerPresence.status, 200, 'peer presence should be accepted');
	await goto(base + '/workspace/write?id=' + savedId);
	await stableEditor();
	await wait(`!!document.querySelector('[data-editor-presence] .presence-lease')`, 6000);
	assert(await ev(`document.querySelector('[data-editor-presence] .presence-lease').textContent.includes('Pat Presence')`), 'presence lease banner should name the other editor');
	assert(await ev(`!!document.querySelector('[data-editor-presence] .presence-avatar[data-presence-user="presence_peer"]')`), 'presence should show the other editor avatar');
	// Autosave must be rejected while Pat holds the lease.
	await ev(`(() => {
		const title = document.querySelector('input[name="title"]');
		title.value = 'Draft For Trash v2';
		title.dispatchEvent(new Event('input', { bubbles: true }));
	})()`);
	await wait(`document.querySelector('[data-editor-form]')?.getAttribute('data-save-conflict') === '1' && document.querySelector('[data-save-status]')?.textContent.includes('Pat Presence')`, 8000);
	assert(await ev(`document.querySelector('[data-save-status]').textContent.includes('Take over')`), 'conflict status should explain taking over');
	await shot('editor_presence_conflict');
	await ev(`document.querySelector('[data-presence-takeover]').click()`);
	await wait(`!document.querySelector('[data-editor-presence] .presence-lease')`, 6000);
	await wait(`!document.querySelector('[data-editor-form]')?.hasAttribute('data-save-conflict') && document.querySelector('[data-save-status]')?.textContent.startsWith('Saved')`, 8000);
	assert.equal(await ev(`document.querySelector('input[name="title"]').value`), 'Draft For Trash v2');
	await shot('editor_presence');
	// Multi-tab hints: a second tab of the same user and moving the lease between tabs.
	const leaveOtherTab = () => fetch(base + '/fragments/presence', {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'X-Huginn-Fragment': '1', Cookie: 'muninn_session=' + session[1] },
		body: new URLSearchParams({ story_id: savedId, tab_id: 'ui-other-tab', leave: '1' }).toString(),
	});
	const otherTabPost = fields => fetch(base + '/fragments/presence', {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'X-Huginn-Fragment': '1', Cookie: 'muninn_session=' + session[1] },
		body: new URLSearchParams(Object.assign({ story_id: savedId, tab_id: 'ui-other-tab', editing: '1' }, fields)).toString(),
	});
	await otherTabPost({ wants_lease: '1' });
	await ev(`document.dispatchEvent(new CustomEvent('huginn:presence-conflict'))`);
	await wait(`document.querySelector('[data-editor-presence] .presence-multi-tab')?.textContent.includes('Also open in 1 other tab')`, 6000);
	await otherTabPost({ wants_lease: '1', takeover: '1' });
	await ev(`document.dispatchEvent(new CustomEvent('huginn:presence-conflict'))`);
	await wait(`document.querySelector('[data-editor-presence] .presence-multi-tab')?.textContent.includes('edited in another tab') && !!document.querySelector('[data-presence-use-tab]')`, 6000);
	await ev(`document.querySelector('[data-presence-use-tab]').click()`);
	await wait(`!document.querySelector('[data-editor-presence] .presence-lease') && document.querySelector('[data-editor-presence] .presence-multi-tab')?.textContent.includes('Also open in 1 other tab')`, 6000);
	await leaveOtherTab();
	await ev(`document.dispatchEvent(new CustomEvent('huginn:presence-conflict'))`);
	await wait(`!document.querySelector('[data-editor-presence] .presence-multi-tab')`, 6000);
	// Revision history compare page target selector.
	const savedRevisions = await ev(`(async () => {
		const save = async body => {
			const fd = new URLSearchParams({ id: ${JSON.stringify(savedId)}, title: 'Draft For Trash v2', subtitle: '', tags: '', body, cover_image: '' });
			const r = await fetch('/api/autosave', { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: fd.toString() });
			return r.status;
		};
		return [await save('<p>Revision compare body A</p>'), await save('<p>Revision compare body B</p>')];
	})()`);
	assert.deepEqual(savedRevisions, [200, 200], 'should create revisions via autosave');
	await goto(base + '/workspace/story/' + savedId + '/revisions');
	await wait(`!!document.querySelector('.revision-row .revision-actions a[href*="/revisions/compare?from="]')`, 5000);
	const compareHref = await ev(`document.querySelector('.revision-row .revision-actions a[href*="/revisions/compare?from="]').getAttribute('href')`);
	await goto(base + compareHref);
	await wait(`!!document.querySelector('.diff-controls [data-andvari-select] #diff-to') && !!document.querySelector('.diff-section')`, 5000);
	const toOptions = await ev(`(() => {
		const root = document.querySelector('#diff-to').closest('[data-andvari-select]');
		return {
			value: root.querySelector('input[name="to"]')?.value,
			label: root.querySelector('[data-select-label]')?.textContent,
			items: Array.from(root.querySelectorAll('[data-select-item]')).map(el => ({ value: el.getAttribute('data-value'), label: el.textContent.trim(), selected: el.getAttribute('aria-selected') === 'true' }))
		};
	})()`);
	assert.equal(toOptions.value, '', 'compare page should default to current draft');
	assert.equal(toOptions.label, 'Current draft');
	assert(toOptions.items.some(o => o.value === '' && o.selected), 'current draft should be marked selected');
	const otherOption = toOptions.items.find(o => o.value !== '');
	assert(otherOption, 'compare page should list other revisions as target options');
	await chooseSelect('#diff-to', otherOption.value);
	await ev(`document.querySelector('.diff-apply').click()`);
	await wait(`location.search.includes('to=${otherOption.value}') && document.querySelector('.diff-controls input[name="to"]')?.value === ${JSON.stringify(otherOption.value)} && !!document.querySelector('.diff-section')`, 5000);
	assert(await ev(`document.querySelector('.diff-side-new .diff-side-value')?.textContent.includes('Revision #')`), 'target label should show the selected revision');
	await shot('revisions_compare');
	await goto(base + '/workspace/stories?scope=mine');
	await wait(`!!document.querySelector('.me-status-filter') && !!document.querySelector('.my-story')`);
	await waitForScript('/admin-stories.js');
	await waitForScript('/presence-list.js');
	await assertLazyScripts(['/admin-stories.js', '/presence-list.js'], 'stories');
	assert(await ev(`document.querySelector('.my-story')?.classList.contains('stories-row') && document.querySelector('.me-filter-form')?.classList.contains('stories-filter-form') && document.querySelector('.me-saved-views')?.classList.contains('stories-saved-views')`), 'personal stories should use unified stories layout classes');
	await wait(`!!document.querySelector('.my-story .story-presence .presence-avatar[data-presence-user="presence_peer"]')`, 6000);
	assert(await ev(`document.querySelector('.my-story .story-presence').textContent.includes('Pat Presence')`), 'story list should show the active editor presence');
	assert(await ev(`document.querySelector('.me-status-filter')?.closest('.stories-filter-form') && document.querySelector('.me-status-filter [data-combobox-label]')?.textContent === 'All statuses'`), 'personal status filter should live inside the toolbar as a multi-select combobox');
	assert(await ev(`!!document.querySelector('.my-story .my-actions-trigger')`), 'library rows should expose an Actions dropdown');
	const draftMenu = await ev(`(() => {
		const row = Array.from(document.querySelectorAll('.my-story')).find(r => r.textContent.includes('Draft For Trash'));
		if (!row) return false;
		const menu = row.querySelector('.my-actions-menu');
		if (!menu.open) row.querySelector('.my-actions-trigger').click();
		const items = Array.from(menu.querySelectorAll('.admin-menu-item')).map(b => b.textContent.trim());
		return items.includes('Preview link') && items.includes('Trash') && items.includes('Submit for review');
	})()`);
	assert.equal(draftMenu, true, 'draft row menu should expose preview link, trash and submit review actions');
	const trashClicked = await ev(`(() => {
		const row = Array.from(document.querySelectorAll('.my-story')).find(r => r.textContent.includes('Draft For Trash'));
		if (!row) return false;
		const menu = row.querySelector('.my-actions-menu');
		if (!menu.open) row.querySelector('.my-actions-trigger').click();
		const btn = Array.from(menu.querySelectorAll('.admin-menu-item')).find(b => b.textContent.trim() === 'Trash');
		if (!btn) return false;
		btn.click();
		return true;
	})()`);
	assert.equal(trashClicked, true, 'trash action not found for the draft');
	await wait(`location.search.includes('filter=trash') && document.querySelector('.me-status-filter [data-combobox-label]')?.textContent.includes('Trash')`, 10000);
	const trashMenu = await ev(`(() => {
		const row = Array.from(document.querySelectorAll('.my-story')).find(r => r.textContent.includes('Draft For Trash'));
		if (!row) return false;
		row.querySelector('.my-actions-trigger').click();
		const menu = row.querySelector('.my-actions-menu');
		return menu.open && Array.from(menu.querySelectorAll('.admin-menu-item')).some(b => b.textContent.trim() === 'Restore') && Array.from(menu.querySelectorAll('.admin-menu-item')).some(b => b.textContent.trim() === 'Delete forever');
	})()`);
	assert.equal(trashMenu, true, 'trash row menu should expose restore and delete forever');
	await ev(`(() => {
		const row = Array.from(document.querySelectorAll('.my-story')).find(r => r.textContent.includes('Draft For Trash'));
		row.querySelector('.my-actions-menu [data-dialog-open="delete-dialog"]').click();
	})()`);
	await wait(`document.querySelector('#delete-dialog')?.open === true`, 3000);
	assert.equal(await ev(`document.querySelector('.my-actions-menu')?.open`), false, 'opening delete dialog should close row menu');
	const confirmID = await ev(`document.querySelector('#delete-dialog [data-confirm-id]').value`);
	assert(confirmID && confirmID.length > 0, 'delete dialog should receive the story id');
	await ev(`document.querySelector('#delete-dialog [data-dialog-close]').click()`);
	await wait(`document.querySelector('#delete-dialog')?.open === false`, 3000);
	await shot('library');
	await ev(`(() => {
		const row = Array.from(document.querySelectorAll('.my-story')).find(r => r.textContent.includes('Draft For Trash'));
		row.querySelector('.my-actions-trigger').click();
		Array.from(row.querySelectorAll('.admin-menu-item')).find(b => b.textContent.trim() === 'Restore').click();
	})()`);
	await wait(`location.search.includes('filter=drafts')`, 10000);
	assert(await ev(`Array.from(document.querySelectorAll('.my-story')).some(r => r.textContent.includes('Draft For Trash'))`), 'restored draft should appear in drafts filter');
	// Author library search, saved view, and bulk selection.
	assert(await ev(`!!document.querySelector('.me-filter-form input[name="q"]') && !!document.querySelector('.me-tag-filter') && !!document.querySelector('.me-sort-filter')`), 'library filters should render');
	await ev(`(() => {
		const q = document.querySelector('.me-filter-form input[name="q"]');
		q.value = 'Draft For Trash'; q.dispatchEvent(new Event('input', { bubbles: true }));
		document.querySelector('.me-filter-submit').click();
	})()`);
	await wait(`document.readyState === 'complete' && location.search.includes('q=Draft') && location.search.includes('filter=drafts') && Array.from(document.querySelectorAll('.me-filter-chip')).filter(a => a.getClientRects().length > 0).length === 1 && Array.from(document.querySelectorAll('.my-story')).some(r => r.textContent.includes('Draft For Trash'))`, 5000);
	await wait(`document.readyState === 'complete'`, 5000);
	await ev(`Array.from(document.querySelectorAll('.me-filter-clear')).find(a => a.getClientRects().length > 0).click()`);
	await wait(`location.search.includes('filter=drafts') && !location.search.includes('q=') && !!document.querySelector('.my-story')`, 5000);
	await ev(`(() => {
		const name = document.querySelector('.me-saved-view-form input[name="view_name"]');
		name.value = 'My Drafts'; name.dispatchEvent(new Event('input', { bubbles: true }));
		document.querySelector('.me-saved-view-save').click();
	})()`);
	await wait(`location.search.includes('view_saved=1') && !!document.querySelector('.me-saved-view-link') && document.querySelector('.me-saved-view-link').textContent === 'My Drafts' && document.querySelector('.admin-flash')?.textContent.includes('Filter view saved')`, 6000);
	await goto(base + '/workspace/stories?scope=mine');
	await wait(`!!document.querySelector('.me-saved-view-link') && document.querySelector('.me-saved-view-link').textContent === 'My Drafts'`, 4000);
	await ev(`document.querySelector('.me-saved-view-link').click()`);
	await wait(`location.search.includes('filter=drafts') && Array.from(document.querySelectorAll('.my-story')).some(r => r.textContent.includes('Draft For Trash'))`, 5000);
	await ev(`document.querySelector('.me-saved-view-delete-btn').click()`);
	await wait(`location.search.includes('view_deleted=1') && !Array.from(document.querySelectorAll('.me-saved-view-link')).some(a => a.getClientRects().length > 0) && document.querySelector('.admin-flash')?.textContent.includes('Saved view removed')`, 6000);
	const meBulkTotal = await ev(`document.querySelectorAll('.my-story [data-bulk-select]').length`);
	assert(meBulkTotal > 0, 'library rows should expose bulk selection');
	await ev(`document.querySelector('[data-select-all]').click()`);
	const meBulkAllText = meBulkTotal === 1 ? '1 story selected' : `${meBulkTotal} stories selected`;
	await wait(`document.querySelector('[data-bulk-count]').textContent === ${JSON.stringify(meBulkAllText)}`, 3000);
	await ev(`document.querySelector('[data-select-all]').click()`);
	await wait(`document.querySelector('[data-bulk-count]').textContent === '0 selected'`, 3000);
	await ev(`document.querySelector('.my-story [data-bulk-select]').click()`);
	await wait(`document.querySelector('[data-bulk-count]').textContent === '1 story selected'`, 3000);
	await shot('library_filters');

	// Saved stories page.
	await goto(base + '/workspace/bookmarks');
	await wait(`!!document.querySelector('.bookmarks-wrap') && document.querySelector('.bookmarks-title')?.textContent === 'Saved stories' && !!document.querySelector('.admin-shell')`);
	assert(await ev(`!!document.querySelector('.bookmarks-wrap') && !!document.querySelector('.admin-sidebar .admin-side-link.is-active[href="/workspace/bookmarks"]')`), 'bookmarks page should render inside the workspace shell');

	// Notifications inbox.
	await goto(base + '/workspace/notifications');
	await wait(`!!document.querySelector('.notif-wrap') && document.querySelector('.admin-title')?.textContent === 'Notifications' && !!document.querySelector('.admin-shell')`);
	await waitForScript('/admin-stories.js');
	await assertLazyScripts(['/admin-stories.js'], 'notifications');
	assert(await ev(`!!document.querySelector('.admin-sidebar .admin-side-link.is-active[href="/workspace/notifications"]')`), 'notifications page should render inside the workspace shell');
	assert(await ev(`!!document.querySelector('.admin-sub')`), 'notification summary should render');
	assert(await ev(`!!document.querySelector('.notif-filter-form input[name="q"]') && !!document.querySelector('[data-bulk-form][data-bulk-noun="notification"]')`), 'notification filters and bulk toolbar should render');
	await wait(`document.querySelectorAll('[data-andvari-tabs] [role="tab"]').length === 6`, 3000);
	assert.equal(await ev(`document.querySelectorAll('[data-andvari-tabs] [role="tab"]').length`), 6, 'notification filters should expose six tabs');
	await ev(`(() => { const q=document.querySelector('.notif-filter-form input[name="q"]'); q.value='zzznomatch'; q.dispatchEvent(new Event('input',{bubbles:true})); document.querySelector('.notif-search-btn').click(); })()`);
	await wait(`location.search.includes('q=zzznomatch') && !!document.querySelector('.admin-empty') && document.querySelector('.admin-empty').textContent.includes('No matching notifications.')`, 5000);
	assert(await ev(`document.querySelector('.admin-empty')?.getAttribute('data-slot') === 'empty-state' && document.querySelector('.admin-empty')?.classList.contains('andvari-empty')`), 'empty states should use the Andvari EmptyState component');
	await ev(`Array.from(document.querySelectorAll('.notif-search-clear')).find(a => a.getClientRects().length > 0).click()`);
	await wait(`location.pathname === '/workspace/notifications' && !location.search && !!document.querySelector('.notif-filter-form')`, 5000);
	assert(await ev(`!!document.querySelector('.notif-filter-form .andvari-search-input')`), 'notifications search should use the embedded input group');

	// Media library.
	await goto(base + '/workspace/media');
	await wait(`!!document.querySelector('.admin-title') && document.querySelector('.admin-title').textContent === 'Media library'`);
	await waitForScript('/media.js');
	await assertLazyScripts(['/media.js'], 'media');
	assert(await ev(`document.querySelectorAll('.media-card').length > 0 && !!document.querySelector('.media-card .media-status')`), 'media library should list uploaded images');
	assert(await ev(`!!document.querySelector('.media-search-input') && !!document.querySelector('.media-edit') && !!document.querySelector('.media-replace-input')`), 'media library should expose search, metadata edit, and replace controls');
	assert(await ev(`!!document.querySelector('.media-search .andvari-search-input')`), 'media search should use the embedded input group');
	assert(await ev(`!!document.querySelector('.media-replace-tooltip [role="tooltip"]')?.textContent.includes('same image format')`), 'media replace control should carry a Tooltip');
	await shot('media');

	// Editorial notes page for the author.
	await goto(base + '/workspace/story/1/notes');
	await wait(`!!document.querySelector('.notes-wrap') && document.querySelector('.admin-title')?.textContent === 'Editorial notes'`);
	assert(await ev(`!!document.querySelector('.notes-add-input')`), 'notes page should show the add-note form');

	// Story team page.
	await goto(base + '/workspace/story/1/team');
	await wait(`!!document.querySelector('.team-wrap') && document.querySelector('.admin-title')?.textContent === 'Story team'`);
	assert(await ev(`!!document.querySelector('.team-add-form') && document.querySelectorAll('.team-add-form .andvari-input-group').length === 2`), 'team page should show collaboration controls using input groups');

	// Admin pages (first registered user is admin).
	await goto(base + '/workspace/overview');
	await wait(`!!document.querySelector('.admin-wrap') && document.querySelector('.admin-title')?.textContent === 'Workspace'`);
	assert(await ev(`!!document.querySelector('[data-andvari-command] input') && !document.querySelector('.admin-links') && !document.querySelector('.admin-link')`), 'admin command menu should render without duplicate quick-link buttons');
	const commandFiltered = await ev(`(() => {
		const wrap = document.querySelector('.admin-command-wrap');
		const input = wrap.querySelector('[data-andvari-command-input]');
		input.value = 'staff';
		input.dispatchEvent(new Event('input', { bubbles: true }));
		const visible = Array.from(wrap.querySelectorAll('[data-command-item]')).filter(el => el.style.display !== 'none');
		const result = visible.length === 1 && visible[0].textContent.includes('Staff & roles');
		input.value = '';
		input.dispatchEvent(new Event('input', { bubbles: true }));
		return result;
	})()`);
	assert.equal(commandFiltered, true, 'command menu should filter items and keep one active result');
	const quickJumpAligned = await ev(`(() => {
		const rows = Array.from(document.querySelectorAll('.admin-command-wrap [data-command-item]'));
		const rights = rows.map(row => { const s = row.querySelector('span'); return s ? s.getBoundingClientRect().right : 0; }).filter(v => v > 0);
		const min = Math.min(...rights), max = Math.max(...rights);
		return rights.length > 3 && max - min < 1.5 && document.querySelector('.admin-command-wrap').textContent.includes('Runtime & storage') && !document.querySelector('.admin-command-wrap').textContent.includes('&amp;');
	})()`);
	assert.equal(quickJumpAligned, true, 'quick jump route labels should right-align and decode ampersand');
	assert(await ev(`!document.querySelector('link[href="/app.css"]') && !!document.querySelector('link[rel="stylesheet"][href^="/runes.css"]')`), 'global app CSS should ship in head via runes.css');
	assert.equal(await ev(`getComputedStyle(document.body).backgroundColor`), 'rgb(253, 252, 248)', 'base app theme variables should be available on first style pass');
	assert(await ev(`!!document.querySelector('.admin-shell .admin-sidebar')`), 'admin shell sidebar should render');
	assert.equal(await ev(`document.querySelector('.site-header')?.getClientRects().length > 0`), false, 'admin shell should hide the public header');
	assert(await ev(`!!document.querySelector('.admin-sidebar a[href="/workspace/settings"]')`), 'admin sidebar should link Settings');
	await shot('admin');

	// Ghost-inspired settings workspace: hub, editable General, read-only Advanced.
	await goto(base + '/workspace/settings');
	await wait(`!!document.querySelector('.admin-settings-page') && !!document.querySelector('.admin-settings-shell')`);
	assert(await ev(`document.querySelectorAll('.admin-settings-card').length === 4`), 'settings hub should show four group cards');
	assert(await ev(`!!document.querySelector('.admin-settings-tabs a[href="/workspace/settings/general"]')`), 'settings sidebar should link General');
	await shot('admin_settings');
	await goto(base + '/workspace/settings/general');
	await wait(`!!document.querySelector('.admin-settings-form #admin-site-name') && document.querySelector('#admin-site-name').value === 'Muninn'`);
	assert(await ev(`!!document.querySelector('.admin-settings-form #admin-site-tagline') && !!document.querySelector('.admin-settings-form #admin-site-description')`), 'general settings should expose tagline and description');
	assert(await ev(`!!document.querySelector('#admin-registration-mode') && document.querySelector('#admin-registration-mode').closest('[data-andvari-select]')?.querySelector('input[name="registration_mode"]')?.value === 'open'`), 'general settings should expose custom registration mode Select');
	const expectedTheme = process.env.MUNINN_PUBLIC_THEME === 'swiss' ? 'swiss' : (process.env.MUNINN_PUBLIC_THEME === 'marathon' ? 'marathon' : 'neobrutalism');
	assert(await ev(`!!document.querySelector('#admin-public-theme') && document.querySelector('#admin-public-theme').closest('[data-andvari-select]')?.querySelector('input[name="public_theme"]')?.value === '${expectedTheme}'`), 'general settings should expose the public theme Select');
	assert(await ev(`(() => { const cb = document.querySelector('.admin-settings-form input[type="checkbox"][name="comments_enabled"]'); return !!cb && cb.checked; })()`), 'comments should be enabled by default');
	assert(await ev(`(() => { const cb = document.querySelector('.admin-settings-form input[type="checkbox"][name="prefetch_enabled"]'); return !!cb && cb.checked; })()`), 'link prefetch should be enabled by default');
	assert(await ev(`document.querySelector('[data-huginn-prefetch]')?.getAttribute('data-huginn-prefetch') === 'on'`), 'SSR root should expose prefetch on');
	assert(await ev(`document.querySelector('.admin-settings-link.is-active')?.textContent === 'General'`), 'General settings should be active in settings nav');
	assert(await ev(`!!document.querySelector('.admin-sidebar .admin-nav-link.is-active[href="/workspace/settings"]')`), 'Workspace sidebar should mark Settings active');
	await ev(`(() => {
		const name = document.querySelector('#admin-site-name');
		const base = document.querySelector('#admin-base-url');
		name.value = 'Muninn Settings';
		base.value = 'https://settings.example/';
		document.querySelector('.admin-settings-form button[type="submit"]').click();
	})()`);
	await wait(`location.search.includes('saved=1') && document.querySelector('#admin-site-name')?.value === 'Muninn Settings' && !!document.querySelector('.admin-settings-saved')`, 5000);
	assert(await ev(`document.querySelector('#admin-base-url')?.value === 'https://settings.example'`), 'base URL should normalize without trailing slash');
	assert(await ev(`document.querySelector('.admin-settings-saved')?.textContent.includes('Site settings saved')`), 'saved alert should show');
	await shot('admin_settings_general');
	// Disabling comments hides the story discussion UI; re-enabling restores it.
	await ev(`(() => {
		const cb = document.querySelector('.admin-settings-form input[type="checkbox"][name="comments_enabled"]');
		cb.checked = false;
		document.querySelector('.admin-settings-form button[type="submit"]').click();
	})()`);
	await wait(`location.search.includes('saved=1') && document.querySelector('.admin-settings-form input[type="checkbox"][name="comments_enabled"]')?.checked === false`, 5000);
	await goto(base + '/story/1');
	await wait(`!!document.querySelector('.story-page .clap-btn')`, 5000);
	assert(await ev(`!document.querySelector('.comments')`), 'comments should be omitted when disabled');
	assert(await ev(`!!document.querySelector('.story-page .bookmark-btn')`), 'disabling comments should keep bookmark controls');
	await goto(base + '/workspace/comments');
	await wait(`!!document.querySelector('.admin-comments-note')`, 5000);
	assert(await ev(`document.querySelector('.admin-comments-note')?.getClientRects().length > 0 && document.querySelector('.admin-comments-note').textContent.includes('Comments are disabled')`), 'moderation page should visibly note comments are disabled');
	await goto(base + '/workspace/settings/general');
	await wait(`!!document.querySelector('#admin-registration-mode')`);
	await ev(`(() => {
		const name = document.querySelector('#admin-site-name');
		const base = document.querySelector('#admin-base-url');
		name.value = 'Muninn';
		base.value = '';
		const cb = document.querySelector('.admin-settings-form input[type="checkbox"][name="comments_enabled"]');
		cb.checked = true;
		document.querySelector('.admin-settings-form button[type="submit"]').click();
	})()`);
	await wait(`document.querySelector('#admin-site-name')?.value === 'Muninn' && location.search.includes('saved=1')`, 5000);
	await goto(base + '/story/1');
	await wait(`!!document.querySelector('.story-page .comments')`, 5000);
	assert(await ev(`document.querySelector('.comments')?.getClientRects().length > 0`), 'comments should be visible again after re-enabling');
	// Registration entry points follow open / invite / closed modes.
	await goto(base + '/workspace/settings/general');
	await wait(`!!document.querySelector('#admin-registration-mode')`);
	await chooseSelect('#admin-registration-mode', 'invite');
	await ev(`document.querySelector('.admin-settings-form button[type="submit"]').click()`);
	await wait(`document.readyState === 'complete' && location.search.includes('saved=1') && document.querySelector('.admin-settings-form input[name="registration_mode"]')?.value === 'invite'`, 5000);
	await send('Network.deleteCookies', { name: 'muninn_session', domain: '127.0.0.1', path: '/' });
	await goto(base + '/login');
	await wait(`!!document.querySelector('.auth-card')`);
	assert(await ev(`document.querySelector('.auth-card a[href="/forgot-password"]')?.getClientRects().length > 0`), 'login should link to forgot password');
	assert(await ev(`document.querySelector('.auth-card a[href="/register"]')?.getClientRects().length > 0`), 'invite mode should keep a visible signup link');
	assert(await ev(`document.querySelector('.auth-card .auth-foot')?.textContent.includes('invite')`), 'invite mode signup link should mention the invite');
	await goto(base + '/forgot-password');
	await wait(`!!document.querySelector('#forgot-email')`);
	await ev(`(() => {
		const e = document.querySelector('#forgot-email'); e.value = 'nobody@example.com'; e.dispatchEvent(new Event('input', { bubbles: true }));
		document.querySelector('.auth-form button[type="submit"]').click();
	})()`);
	await wait(`document.querySelector('.auth-card')?.textContent.includes('If an account with that email exists')`, 8000);
	assert(await ev(`!document.querySelector('huginn-if')`), 'forgot password result should render without huginn-if wrappers');
	await goto(base + '/reset-password?token=bad');
	await wait(`document.querySelector('.auth-card')?.textContent.includes('Reset link problem')`, 5000);
	assert(await ev(`document.querySelector('.auth-card a[href="/forgot-password"]')?.getClientRects().length > 0`), 'invalid reset page should link to request a new link');
	await goto(base + '/');
	await wait(`!!document.querySelector('.site-header')`);
	assert.equal(await ev(`document.querySelector('.site-header a[href="/register"]')?.textContent.trim()`), 'Join with invite', 'invite mode header CTA should mention the invite');
	await send('Network.setCookie', { name: 'muninn_session', value: session[1], domain: '127.0.0.1', path: '/' });
	await goto(base + '/workspace/settings/general');
	await wait(`!!document.querySelector('#admin-registration-mode')`);
	await chooseSelect('#admin-registration-mode', 'closed');
	await ev(`document.querySelector('.admin-settings-form button[type="submit"]').click()`);
	await wait(`document.readyState === 'complete' && location.search.includes('saved=1') && document.querySelector('.admin-settings-form input[name="registration_mode"]')?.value === 'closed'`, 5000);
	await send('Network.deleteCookies', { name: 'muninn_session', domain: '127.0.0.1', path: '/' });
	await goto(base + '/login');
	await wait(`!!document.querySelector('.auth-card')`);
	assert(await ev(`(() => { const el = document.querySelector('.auth-card a[href="/register"]'); return !el || el.getClientRects().length === 0; })()`), 'closed mode should hide the login signup link');
	assert(await ev(`document.querySelector('.auth-foot-note')?.getClientRects().length > 0 && document.querySelector('.auth-foot-note').textContent.includes('Registration is currently closed')`), 'closed mode login should explain registration is closed');
	// Login error branch is hydrated via comment anchors + lazy branch rendering, with no huginn-if elements.
	assert(await ev(`!document.querySelector('huginn-if')`), 'interactive login page should not render huginn-if wrappers');
	await ev(`(() => {
		const u = document.querySelector('#login-username'); u.value = 'ada'; u.dispatchEvent(new Event('input', { bubbles: true }));
		const p = document.querySelector('#login-password'); p.value = 'wrongpass'; p.dispatchEvent(new Event('input', { bubbles: true }));
		document.querySelector('.auth-form button[type="submit"]').click();
	})()`);
	await wait(`document.querySelector('.auth-card')?.textContent.includes('Incorrect username or password.')`, 6000);
	assert(await ev(`!document.querySelector('huginn-if')`), 'login error branch should render without huginn-if wrappers');
	await goto(base + '/');
	await wait(`!!document.querySelector('.site-header')`);
	assert(await ev(`(() => { const el = document.querySelector('.site-header a[href="/register"]'); return !el || el.getClientRects().length === 0; })()`), 'closed mode should hide the header signup link');
	await goto(base + '/story/1');
	await wait(`!!document.querySelector('.story-page')`, 5000);
	assert(await ev(`!document.querySelector('.story-react') && !document.querySelector('.clap-btn') && !document.querySelector('.bookmark-btn')`), 'signed-out story page should hide clap and bookmark controls');
	await send('Network.setCookie', { name: 'muninn_session', value: session[1], domain: '127.0.0.1', path: '/' });
	await goto(base + '/workspace/settings/collaboration');
	await wait(`!!document.querySelector('.email-card')`, 5000);
	assert(await ev(`!document.querySelector('.invite-create-form') && !document.querySelector('.invite-list') && !document.body.innerText.includes('Invites & registration')`), 'closed registration should hide invite management controls');
	await goto(base + '/workspace/settings/general');
	await wait(`!!document.querySelector('#admin-registration-mode')`);
	await chooseSelect('#admin-registration-mode', 'open');
	await ev(`document.querySelector('.admin-settings-form button[type="submit"]').click()`);
	await wait(`document.readyState === 'complete' && location.search.includes('saved=1') && document.querySelector('.admin-settings-form input[name="registration_mode"]')?.value === 'open'`, 5000);
	// Link prefetch toggle actually controls router hover fetches.
	await goto(base + '/workspace/settings/general');
	await wait(`document.readyState === 'complete' && !!document.querySelector('.admin-settings-form input[type="checkbox"][name="prefetch_enabled"]')`);
	await ev(`(() => {
		const cb = document.querySelector('.admin-settings-form input[type="checkbox"][name="prefetch_enabled"]');
		cb.checked = false;
		document.querySelector('.admin-settings-form button[type="submit"]').click();
	})()`);
	await wait(`document.readyState === 'complete' && location.search.includes('saved=1') && document.querySelector('.admin-settings-form input[type="checkbox"][name="prefetch_enabled"]')?.checked === false && document.querySelector('[data-huginn-prefetch]')?.getAttribute('data-huginn-prefetch') === 'off'`, 5000);
	assert(await ev(`document.querySelector('[data-huginn-prefetch]')?.getAttribute('data-huginn-prefetch') === 'off'`), 'SSR root should expose prefetch off');
	await goto(base + '/');
	await wait(`!!document.querySelector('.site-header a[href="/workspace/write"]')`, 5000);
	const prefetchOffEntries = await ev(`(async () => {
		const a = document.querySelector('.site-header a[href="/workspace/write"]');
		a.dispatchEvent(new MouseEvent('mouseover', { bubbles: true }));
		await new Promise(r => setTimeout(r, 350));
		return performance.getEntriesByType('resource').filter(e => { try { return new URL(e.name).pathname === '/workspace/write'; } catch { return false; } }).length;
	})()`);
	assert.equal(prefetchOffEntries, 0, 'disabled prefetch must not fetch links on hover');
	await goto(base + '/workspace/settings/general');
	await wait(`!!document.querySelector('#admin-registration-mode')`);
	await ev(`(() => {
		const cb = document.querySelector('.admin-settings-form input[type="checkbox"][name="prefetch_enabled"]');
		cb.checked = true;
		document.querySelector('.admin-settings-form button[type="submit"]').click();
	})()`);
	await wait(`document.readyState === 'complete' && location.search.includes('saved=1') && document.querySelector('.admin-settings-form input[type="checkbox"][name="prefetch_enabled"]')?.checked === true && document.querySelector('[data-huginn-prefetch]')?.getAttribute('data-huginn-prefetch') === 'on'`, 5000);
	await goto(base + '/');
	await wait(`!!document.querySelector('.site-header a[href="/workspace/write"]')`, 5000);
	await ev(`document.querySelector('.site-header a[href="/workspace/write"]').dispatchEvent(new MouseEvent('mouseover', { bubbles: true }))`);
	await wait(`performance.getEntriesByType('resource').some(e => { try { return new URL(e.name).pathname === '/workspace/write'; } catch { return false; } })`, 5000);
	await goto(base + '/workspace/settings/advanced');
	await wait(`!!document.querySelector('.admin-runtime-list') && document.querySelector('.admin-settings-title')?.textContent.includes('Runtime')`);
	assert(await ev(`document.querySelector('.admin-runtime-list').textContent.includes('filesystem')`), 'advanced settings should show storage backend');
	assert(await ev(`!!document.querySelector('.admin-ops-link[href="/healthz"]')`), 'advanced settings should link health check');
	assert(await ev(`document.querySelector('.admin-settings-link.is-active')?.textContent === 'Advanced'`), 'Advanced settings should be active in settings nav');
	await goto(base + '/workspace/media');
	await wait(`!!document.querySelector('.admin-shell .media-grid') && document.querySelector('.admin-title')?.textContent === 'Media library'`);
	assert(await ev(`!!document.querySelector('.admin-sidebar .admin-nav-link.is-active[href="/workspace/media"]')`), 'admin media library should stay inside admin workspace');
	assert(await ev(`document.querySelector('.admin-content')?.getBoundingClientRect().left > 200`), 'admin media content should sit in workspace padding');
	await shot('admin_media');
	await goto(base + '/workspace/settings/collaboration');
	await wait(`!!document.querySelector('.user-row') && !!document.querySelector('.permission-card')`);
	assert.equal(await ev(`document.querySelector('.admin-settings-link.is-active')?.textContent`), 'Collaboration', 'settings nav should mark Collaboration active');
	assert(await ev(`!!document.querySelector('.admin-sidebar .admin-nav-link.is-active[href="/workspace/settings/collaboration"]')`), 'workspace nav should mark Collaboration active');
	assert.equal(await ev(`document.querySelector('.role-admin')?.textContent`), 'admin', 'first user should be admin');
	assert.equal(await ev(`document.querySelectorAll('.permission-col').length`), 3, 'role matrix should list admin/editor/author');
	assert(await ev(`document.querySelector('.permission-card').textContent.includes('Run the publication') && document.querySelector('.permission-card').textContent.includes('Shape the editorial desk')`), 'role matrix should explain capabilities');
	await ev(`document.querySelector('.user-row .user-manage-btn').click()`);
	await wait(`!!document.querySelector('dialog[data-andvari-sheet][open] .user-sheet-profile')`, 3000);
	assert(await ev(`document.querySelector('dialog[data-andvari-sheet][open] .role-form button[value="editor"]')?.textContent === 'Editor'`), 'staff Sheet should expose role controls');
	assert(await ev(`document.querySelector('dialog[data-andvari-sheet][open] .reset-form input[name="new_password"]')`), 'staff Sheet should expose password reset');
	assert(await ev(`document.querySelector('dialog[data-andvari-sheet][open] .user-sheet-handle').textContent.includes('@')`), 'staff Sheet should show handle');
	await shot('admin_users_sheet');
	await ev(`document.querySelector('dialog[data-andvari-sheet][open] [data-dialog-close]').click()`);
	await wait(`!document.querySelector('dialog[data-andvari-sheet][open]')`, 3000);
	assert(await ev(`!!document.querySelector('.invite-card .invite-create-form .andvari-input-group')`), 'collaboration page should expose invite creation in an input group');
	await ev(`(() => {
		document.querySelector('.invite-email-input').value = 'ui-invite@example.com';
		document.querySelector('.invite-note-input').value = 'UI invite';
		document.querySelector('.invite-create-form button[type="submit"]').click();
	})()`);
	await wait(`location.search.includes('invite_created=1') && !!document.querySelector('.invite-row .invite-email')`, 5000);
	assert(await ev(`document.querySelector('.invite-flash')?.textContent.includes('Invitation sent')`), 'created invite should show email flash');
	assert(await ev(`document.querySelector('.invite-email')?.textContent.trim() === 'ui-invite@example.com'`), 'invite row should show invited email');
	assert(await ev(`document.querySelector('.invite-row .invite-status')?.textContent.trim() === 'Sent'`), 'local outbox invite should show Sent status');
	assert(await ev(`document.querySelector('.invite-link')?.value.includes('/register?invite=')`), 'invite row should show copyable fallback link');
	assert(await ev(`!!document.querySelector('.invite-link-row .invite-copy-btn')`), 'invite row should expose copy link action');
	assert(await ev(`!!document.querySelector('.email-settings-form input[name="smtp_host"]') && !!document.querySelector('#smtp-tls')?.closest('[data-andvari-select]') && document.querySelector('.email-card')?.textContent.includes('Local outbox')`), 'collaboration page should expose email delivery settings and custom TLS Select');
	await goto(base + '/workspace/stories');
	await wait(`!!document.querySelector('.story-row') && Array.from(document.querySelectorAll('.admin-story-title')).some(e => e.textContent === 'Rich Story With Images')`);
	assert.equal(await ev(`document.querySelector('.stories-scope-link.is-active')?.textContent.trim()`), 'All stories', 'staff stories page should default to All stories scope');
	await ev(`document.querySelector('.stories-scope a[href="/workspace/stories?scope=mine"]').click()`);
	await wait(`location.search.includes('scope=mine') && !!document.querySelector('.me-status-filter') && !!document.querySelector('.my-story')`, 5000);
	assert.equal(await ev(`document.querySelector('.stories-scope-link.is-active')?.textContent.trim()`), 'My stories', 'scope switch should mark My stories active');
	await ev(`document.querySelector('.stories-scope a[href="/workspace/stories"]').click()`);
	await wait(`location.pathname === '/workspace/stories' && !location.search && !!document.querySelector('.story-row') && !!document.querySelector('.admin-filter-form')`, 5000);
	assert(await ev(`document.querySelector('.story-row')?.classList.contains('stories-row') && document.querySelector('.admin-filter-form')?.classList.contains('stories-filter-form') && document.querySelector('.saved-views')?.classList.contains('stories-saved-views')`), 'all stories should use unified stories layout classes');
	assert.equal(await ev(`document.querySelector('.stories-scope-link.is-active')?.textContent.trim()`), 'All stories', 'scope switch should return to All stories');
	assert(await ev(`!!document.querySelector('.admin-filter-form .admin-sort-filter')`), 'admin story filters should use Andvari Comboboxes');
	assert(await ev(`!!document.querySelector('.admin-filter-input[name="q"]') && !!document.querySelector('.admin-filter-input[name="author"]') && !!document.querySelector('.admin-tag-filter')`), 'admin story filter inputs should render');
	assert(await ev(`!!document.querySelector('.admin-filter-form .admin-status-filter')`), 'all stories status filter should live in the toolbar');
	assert(await ev(`document.querySelector('.admin-status-filter [data-combobox-label]')?.textContent === 'All statuses'`), 'all stories should default to All statuses');
	await ev(`document.querySelector('.admin-status-filter summary').click()`);
	await wait(`document.querySelector('.admin-status-filter')?.open === true`, 2000);
	await ev(`document.querySelector('.admin-status-filter [data-combobox-item][data-value="published"]').click()`);
	await wait(`document.querySelector('.admin-status-filter [data-combobox-value]')?.value === 'published' && document.querySelector('.admin-status-filter [data-combobox-label]')?.textContent === 'Published'`, 2000);
	assert(await ev(`document.querySelector('.admin-status-filter')?.open === true`), 'multi-select status should stay open after selection');
	await ev(`document.querySelector('.admin-status-filter [data-combobox-item][data-value="draft"]').click()`);
	await wait(`document.querySelector('.admin-status-filter [data-combobox-value]')?.value === 'published,draft' && document.querySelector('.admin-status-filter [data-combobox-label]')?.textContent === 'Published, Drafts'`, 2000);
	assert(await ev(`Array.from(document.querySelectorAll('.admin-status-filter [data-combobox-item].is-selected')).length === 2`), 'multi-select status should mark selected options');
	await ev(`document.querySelector('.admin-status-filter [data-combobox-item][data-value="draft"]').click()`);
	await wait(`document.querySelector('.admin-status-filter [data-combobox-value]')?.value === 'published'`, 2000);
	await ev(`document.querySelector('.admin-status-filter summary').click()`);
	await wait(`document.querySelector('.admin-status-filter')?.open === false`, 2000);
	await ev(`document.querySelector('.admin-filter-submit').click()`);
	await wait(`location.search.includes('status=published') && !!document.querySelector('.story-row') && document.querySelector('.stories-title')?.textContent === 'Stories'`, 5000);
	assert(await ev(`document.querySelector('.admin-status-filter [data-combobox-value]')?.value === 'published'`), 'status filter should preserve the selected value');
	assert(await ev(`document.querySelector('.admin-status-filter [data-combobox-label]')?.textContent === 'Published'`), 'status filter should show the selected label');
	assert(await ev(`Array.from(document.querySelectorAll('.admin-story-title')).some(e => e.textContent === 'Rich Story With Images')`), 'published filter should retain published story');
	await ev(`document.querySelector('.admin-status-filter summary').click()`);
	await wait(`document.querySelector('.admin-status-filter')?.open === true`, 2000);
	await ev(`document.querySelector('.admin-status-filter [data-combobox-item][data-value="published"]').click()`);
	await wait(`document.querySelector('.admin-status-filter [data-combobox-value]')?.value === '' && document.querySelector('.admin-status-filter [data-combobox-label]')?.textContent === 'All statuses'`, 2000);
	await ev(`document.querySelector('.admin-status-filter summary').click()`);
	await wait(`document.querySelector('.admin-status-filter')?.open === false`, 2000);
	await ev(`document.querySelector('.admin-filter-submit').click()`);
	await wait(`location.pathname === '/workspace/stories' && !location.search.includes('status=published') && !!document.querySelector('.story-row') && document.querySelector('.admin-status-filter [data-combobox-label]')?.textContent === 'All statuses'`, 5000);
	await goto(base + '/workspace/stories');
	await wait(`location.pathname === '/workspace/stories' && !location.search && !!document.querySelector('.story-row')`, 5000);
	// Combined search + tag filters with active chips and chip removal.
	await ev(`(() => {
		const q = document.querySelector('.admin-filter-input[name="q"]');
		q.value = 'Rich'; q.dispatchEvent(new Event('input', { bubbles: true }));
	})()`);
	await chooseCombobox('.admin-tag-filter', 'writing');
	await ev(`document.querySelector('.admin-filter-submit').click()`);
	await wait(`location.search.includes('q=Rich') && location.search.includes('tag=writing') && Array.from(document.querySelectorAll('.admin-filter-chip')).filter(a => a.getClientRects().length > 0).length === 2`, 5000);
	assert.equal(await ev(`Array.from(document.querySelectorAll('.admin-filter-chip')).filter(a => a.getClientRects().length > 0).length`), 2, 'combined filters should render two visible chips');
	assert(await ev(`(() => { const v = Array.from(document.querySelectorAll('.admin-filter-chip')).filter(a => a.getClientRects().length > 0); return v.some(a => a.textContent.includes('Search:')) && v.some(a => a.textContent.includes('Tag:')); })()`), 'filter chips should name search and tag');
	assert(await ev(`Array.from(document.querySelectorAll('.admin-story-title')).some(e => e.textContent === 'Rich Story With Images')`), 'combined search and tag filter should keep match');
	await shot('admin_stories_filters');
	await ev(`Array.from(document.querySelectorAll('.admin-filter-chip')).filter(a => a.getClientRects().length > 0).find(a => a.textContent.includes('Search:')).click()`);
	await wait(`!location.search.includes('q=') && location.search.includes('tag=writing') && Array.from(document.querySelectorAll('.admin-filter-chip')).filter(a => a.getClientRects().length > 0).length === 1`, 5000);
	await ev(`document.querySelector('.admin-filter-clear').click()`);
	await wait(`location.pathname === '/workspace/stories' && !location.search && !!document.querySelector('.story-row') && Array.from(document.querySelectorAll('.admin-filter-chip')).filter(a => a.getClientRects().length > 0).length === 0 && document.querySelector('.admin-status-filter [data-combobox-label]')?.textContent === 'All statuses'`, 5000);
	// Sort combobox URL sync.
	await ev(`document.querySelector('.admin-sort-filter summary').click()`);
	await wait(`document.querySelector('.admin-sort-filter')?.open === true`, 2000);
	await ev(`document.querySelector('.admin-sort-filter [data-combobox-item][data-value="title"]').click()`);
	assert.equal(await ev(`document.querySelector('.admin-sort-filter [data-combobox-label]')?.textContent`), 'Title A–Z');
	await ev(`document.querySelector('.admin-filter-submit').click()`);
	await wait(`location.search.includes('sort=title') && document.querySelector('.admin-sort-filter [data-combobox-label]')?.textContent === 'Title A–Z'`, 5000);
	await goto(base + '/workspace/stories');
	await wait(`location.pathname === '/workspace/stories' && !location.search && !!document.querySelector('.story-row') && document.querySelector('.admin-sort-filter [data-combobox-label]')?.textContent === 'Recently updated'`, 5000);
	// Bulk selection toolbar and bulk assign redirect/flash.
	const bulkTotal = await ev(`document.querySelectorAll('[data-story-select]').length`);
	assert(bulkTotal > 0, 'story rows should have bulk selection boxes');
	await ev(`document.querySelector('[data-select-all]').click()`);
	await wait(`document.querySelector('[data-bulk-count]').textContent === ${JSON.stringify(String(bulkTotal) + ' stories selected')}`, 3000);
	await ev(`document.querySelector('[data-select-all]').click()`);
	await wait(`document.querySelector('[data-bulk-count]').textContent === '0 selected'`, 3000);
	await ev(`document.querySelector('[data-story-select]').click()`);
	await wait(`document.querySelector('[data-bulk-count]').textContent === '1 story selected'`, 3000);
	await ev(`document.querySelector('[data-bulk-form] button[value="bulk_assign_me"]').click()`);
	await wait(`location.search.includes('bulk=done') && location.search.includes('count=1') && !!document.querySelector('.admin-flash')`, 6000);
	assert(await ev(`document.querySelector('.admin-flash').textContent.includes('Updated 1 selected story')`), 'bulk action should show flash confirmation');
	// Saved views: save current filters, reopen from clean list, delete.
	await goto(base + '/workspace/stories?q=Rich&tag=writing');
	await wait(`location.search.includes('q=Rich') && Array.from(document.querySelectorAll('.admin-filter-chip')).filter(a => a.getClientRects().length > 0).length === 2 && !!document.querySelector('.saved-view-form input[name="view_name"]')`, 5000);
	await ev(`(() => {
		const name = document.querySelector('.saved-view-form input[name="view_name"]');
		name.value = 'Rich Writing'; name.dispatchEvent(new Event('input', { bubbles: true }));
		document.querySelector('.saved-view-save').click();
	})()`);
	await wait(`location.search.includes('view_saved=1') && !!document.querySelector('.saved-view-link') && document.querySelector('.saved-view-link').textContent === 'Rich Writing' && document.querySelector('.admin-flash')?.textContent.includes('Filter view saved')`, 6000);
	assert(await ev(`!!document.querySelector('.saved-view-form .andvari-input-group')`), 'saved view form should use an input group');
	await shot('admin_saved_views');
	await goto(base + '/workspace/stories');
	await wait(`!location.search && !!document.querySelector('.saved-view-link') && document.querySelector('.saved-view-link').textContent === 'Rich Writing'`, 5000);
	await ev(`document.querySelector('.saved-view-link').click()`);
	await wait(`location.search.includes('q=Rich') && location.search.includes('tag=writing') && Array.from(document.querySelectorAll('.admin-filter-chip')).filter(a => a.getClientRects().length > 0).length === 2`, 5000);
	await ev(`document.querySelector('.saved-view-item .saved-view-delete-btn').click()`);
	await wait(`location.search.includes('q=Rich') && location.search.includes('tag=writing') && location.search.includes('view_deleted=1') && !Array.from(document.querySelectorAll('.saved-view-link')).some(a => a.getClientRects().length > 0) && document.querySelector('.admin-flash')?.textContent.includes('Saved view removed')`, 6000);
	// Ghost-style per-row actions dropdown (keyboard Escape closes).
	await wait(`!!document.querySelector('.story-actions-trigger')`, 3000);
	await ev(`document.querySelector('.story-actions-trigger').click()`);
	await wait(`document.querySelector('.story-actions-menu')?.open === true`, 3000);
	assert(await ev(`getComputedStyle(document.querySelector('.story-actions-dropdown')).display !== 'none'`), 'row actions menu should be visible');
	assert(await ev(`Array.from(document.querySelectorAll('.story-actions-dropdown .story-menu-item')).some(a => a.textContent === 'Edit') && Array.from(document.querySelectorAll('.story-actions-dropdown .story-menu-item')).some(a => a.textContent === 'View')`), 'row actions menu should include Edit and View');
	await shot('admin_story_actions');
	await ev(`document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))`);
	await wait(`document.querySelector('.story-actions-menu')?.open === false`, 3000);
	await goto(base + '/workspace/tags');
	await wait(`!!document.querySelector('.tag-row') && !!document.querySelector('.tag-search-form')`);
	assert(await ev(`!!document.querySelector('.tag-search-form .andvari-search-input') && !!document.querySelector('.tag-search-form .tag-search-btn')`), 'tags search should use the embedded input group');
	assert(await ev(`document.querySelector('.admin-sidebar .admin-nav-link.is-active[href="/workspace/tags"]')`), 'workspace nav should mark Tags active');
	assert(await ev(`!!document.querySelector('.tag-row input[name="new_name"]') && !!document.querySelector('.tag-row input[name="target_slug"]') && !!document.querySelector('.tag-row input[name="description"]')`), 'tag rows should expose rename, merge, and description controls');
	assert(await ev(`document.querySelectorAll('.tag-row .andvari-input-group').length >= 3 && document.querySelectorAll('.tag-row .tag-inline .andvari-input-group').length >= 2 && document.querySelector('.tag-desc-form .andvari-input-group')`), 'tag action inputs should use unified input groups');
	assert.equal(await ev(`getComputedStyle(document.querySelector('.tag-search-form .andvari-search-input')).borderRadius`), '0px', 'workspace search input group should use the square corners of the admin theme');
	await ev(`document.querySelector('.tag-search-input').focus()`);
	assert(await ev(`getComputedStyle(document.querySelector('.tag-search-form .andvari-search-input')).outlineStyle === 'none' && getComputedStyle(document.querySelector('.tag-search-input')).outlineStyle === 'none'`), 'workspace search focus should not draw a blue outline');
	assert(await ev(`(() => { const g = document.querySelector('.tag-search-form .andvari-search-input'); const f = g.querySelector('input'); return parseFloat(getComputedStyle(g).borderTopWidth) >= 1 && parseFloat(getComputedStyle(f).borderTopWidth) === 0; })()`), 'search input+button group should share one outer border without inner input border');
	assert(await ev(`(() => { const g = document.querySelector('.tag-row .andvari-input-group'); const f = g.querySelector('input'); return parseFloat(getComputedStyle(g).borderTopWidth) >= 1 && parseFloat(getComputedStyle(f).borderTopWidth) === 0; })()`), 'tag input groups should not double-border their fields');
	await ev(`(() => { const q=document.querySelector('.tag-search-input'); q.value='Writing'; q.dispatchEvent(new Event('input',{bubbles:true})); document.querySelector('.tag-search-btn').click(); })()`);
	await wait(`location.search.includes('q=Writing') && !!document.querySelector('.tag-row') && document.body.textContent.toLowerCase().includes('writing')`, 5000);
	await ev(`document.querySelector('.tag-search-clear').click()`);
	await wait(`location.pathname === '/workspace/tags' && !location.search && !!document.querySelector('.tag-row')`, 5000);
	await shot('admin_tags');
	await goto(base + '/workspace/tags?q=Writing');
	await wait(`!!document.querySelector('.tag-row') && location.search.includes('q=Writing')`, 5000);
	await ev(`(() => {
		const form = document.querySelector('.tag-row .tag-desc-form');
		form.querySelector('input[name="description"]').value = 'Field notes on writing craft.';
		form.querySelector('button[type="submit"]').click();
	})()`);
	await wait(`location.pathname === '/workspace/tags' && location.search.includes('q=Writing') && location.search.includes('updated=1') && !!document.querySelector('.tag-row') && document.body.textContent.includes('Tags updated.')`, 5000);
	await goto(base + '/tag/writing');
	await wait(`!!document.querySelector('.tag-page .tag-title') && !!document.querySelector('.tag-page .tag-desc')`, 5000);
	assert(await ev(`document.querySelector('.tag-page .tag-title')?.textContent.toLowerCase().includes('writing')`), 'tag page should render the tag name');
	assert(await ev(`document.querySelector('.tag-page .tag-desc')?.textContent.includes('Field notes on writing craft.')`), 'tag page should render the saved description');
	assert(await ev(`Array.from(document.querySelectorAll('.tag-story')).length > 0`), 'tag page should list tagged stories');
	await shot('tag_page');
	await goto(base + '/workspace/audit');
	await wait(`!!document.querySelector('.audit-row') && !!document.querySelector('.audit-filter-form')`);
	assert(await ev(`!!document.querySelector('.audit-filter-form input[name="q"]') && !!document.querySelector('.audit-filter-form input[name="actor"]') && !!document.querySelector('.audit-action-filter') && !!document.querySelector('.audit-target-filter') && !!document.querySelector('.audit-period-filter') && !!document.querySelector('.audit-range-filter') && !!document.querySelector('.audit-range-filter input[name="from"]') && !!document.querySelector('.audit-range-filter input[name="to"]')`), 'audit filters should render including a single date/time range picker');
	assert(await ev(`(() => { const w = s => document.querySelector(s)?.getBoundingClientRect().width || 0; return ['.audit-filter-form input[name="q"]', '.audit-filter-form input[name="actor"]', '.audit-action-filter', '.audit-target-filter', '.audit-period-filter', '.audit-range-filter'].every(sel => w(sel) > 80 && w(sel) < 300); })()`), 'audit filter controls should keep compact widths');
	assert(await ev(`(() => { const form = document.querySelector('.audit-filter-form'); const items = ['.audit-filter-q', '.audit-action-filter', '.audit-target-filter', '.audit-period-filter', '.audit-range-filter', '.audit-filter-submit'].map(s => document.querySelector(s)?.getBoundingClientRect()); const firstTop = Math.round(document.querySelector('.audit-filter-q').getBoundingClientRect().top); return items.every(r => r && Math.abs(r.top - firstTop) < 4); })()`), 'audit filter toolbar should fit on one row');
	// Single date/time range picker selects a range and submits from/to.
	await ev(`document.querySelector('.audit-range-filter [data-dtr-trigger]').click()`);
	await wait(`document.querySelector('[data-dtr-panel]')?.hidden === false && document.querySelectorAll('[data-dtr-day]:not(.is-empty)').length >= 28`, 3000);
	await ev(`(() => { const ds = [...document.querySelectorAll('[data-dtr-day]:not(.is-empty)')]; ds[0].click(); })()`);
	await wait(`!!document.querySelector('.audit-range-filter input[name="from"]')?.value && !document.querySelector('.audit-range-filter input[name="to"]')?.value`, 2000);
	await ev(`(() => { const ds = [...document.querySelectorAll('[data-dtr-day]:not(.is-empty)')]; ds[ds.length - 1].click(); })()`);
	await wait(`!!document.querySelector('.audit-range-filter input[name="from"]')?.value && !!document.querySelector('.audit-range-filter input[name="to"]')?.value && document.querySelectorAll('[data-dtr-day].is-selected').length === 2 && document.querySelectorAll('[data-dtr-day].is-in-range').length >= 1`, 2000);
	assert(await ev(`document.querySelector('.audit-range-filter [data-dtr-label]')?.textContent.includes('–')`), 'range picker label should summarize the chosen range');
	await shot('audit_range_picker');
	await ev(`document.querySelector('.audit-filter-submit').click()`);
	await wait(`location.search.includes('from=') && location.search.includes('to=') && Array.from(document.querySelectorAll('.audit-filter-chip')).filter(a => a.getClientRects().length > 0).some(a => a.textContent.includes('From:')) && Array.from(document.querySelectorAll('.audit-filter-chip')).filter(a => a.getClientRects().length > 0).some(a => a.textContent.includes('To:'))`, 5000);
	assert(await ev(`!!document.querySelector('.audit-range-filter input[name="from"]')?.value && !!document.querySelector('.audit-range-filter input[name="to"]')?.value && !!document.querySelector('.audit-row')`), 'range filter should persist after submit');
	assert(await ev(`(() => { const first = document.querySelector('.audit-filter-q').getBoundingClientRect(); const firstCenter = first.top + first.height / 2; return ['.audit-filter-q', '.audit-action-filter', '.audit-target-filter', '.audit-period-filter', '.audit-range-filter', '.audit-filter-submit', '.audit-filter-clear'].every(sel => { const el = document.querySelector(sel); if (!el || el.getClientRects().length === 0) return false; const r = el.getBoundingClientRect(); return Math.abs((r.top + r.height / 2) - firstCenter) < 6; }); })()`), 'audit filter toolbar with Clear should still fit on one row');
	await shot('audit');
	await ev(`document.querySelector('.audit-filter-clear').click()`);
	await wait(`location.pathname === '/workspace/audit' && !location.search && !!document.querySelector('.audit-row') && document.querySelector('.audit-range-filter input[name="from"]')?.value === ''`, 5000);
	await ev(`(() => {
		const q = document.querySelector('.audit-filter-form input[name="q"]');
		q.value = 'zzznomatch'; q.dispatchEvent(new Event('input', { bubbles: true }));
		document.querySelector('.audit-filter-submit').click();
	})()`);
	await wait(`location.search.includes('q=zzznomatch') && Array.from(document.querySelectorAll('.audit-filter-chip')).filter(a => a.getClientRects().length > 0).length === 1 && !!document.querySelector('.admin-empty') && document.querySelector('.admin-empty').textContent.includes('No audit entries match these filters')`, 5000);
	await ev(`Array.from(document.querySelectorAll('.audit-filter-clear')).find(a => a.getClientRects().length > 0).click()`);
	await wait(`location.pathname === '/workspace/audit' && !location.search && !!document.querySelector('.audit-row') && document.querySelector('.audit-filter-form input[name="q"]')?.value === ''`, 5000);
	await shot('audit');
	await goto(base + '/workspace/comments');
	await wait(`!!document.querySelector('.comment-row') && !!document.querySelector('.comment-row .status-badge')`);
	await waitForScript('/admin-stories.js');
	await assertLazyScripts(['/admin-stories.js'], 'comments');
	assert(await ev(`!!document.querySelector('.comment-status-filter') && !!document.querySelector('.comment-filter-input[name="q"]') && !!document.querySelector('.comment-filter-input[name="author"]')`), 'comment filters should render');
	assert(await ev(`(() => { const w = s => document.querySelector(s)?.getBoundingClientRect().width || 0; return ['.comment-status-filter', '.comment-filter-input[name="q"]', '.comment-filter-input[name="author"]'].every(sel => w(sel) > 100 && w(sel) < 300); })()`), 'comment filter controls should keep compact widths');
	await ev(`document.querySelector('.comment-status-filter summary').click()`);
	await wait(`document.querySelector('.comment-status-filter')?.open === true`, 2000);
	await ev(`document.querySelector('.comment-status-filter [data-combobox-item][data-value="hidden"]').click()`);
	await ev(`document.querySelector('.comment-filter-submit').click()`);
	await wait(`location.search.includes('status=hidden') && document.querySelector('.comment-status-filter [data-combobox-label]')?.textContent === 'Hidden' && Array.from(document.querySelectorAll('.comment-filter-chip')).filter(a => a.getClientRects().length > 0).length === 1`, 5000);
	await ev(`document.querySelector('.comment-filter-clear').click()`);
	await wait(`location.pathname === '/workspace/comments' && !location.search && !!document.querySelector('.comment-row') && document.querySelector('.comment-status-filter [data-combobox-label]')?.textContent === 'All statuses'`, 5000);
	const commentBulkTotal = await ev(`document.querySelectorAll('.comment-select input[data-bulk-select]').length`);
	assert(commentBulkTotal > 0, 'comment rows should have bulk checkboxes');
	await ev(`document.querySelector('[data-select-all]').click()`);
	await wait(`document.querySelector('[data-bulk-count]').textContent === ${JSON.stringify(String(commentBulkTotal) + ' comments selected')}`, 3000);
	await ev(`document.querySelector('[data-select-all]').click()`);
	await wait(`document.querySelector('[data-bulk-count]').textContent === '0 selected'`, 3000);
	await ev(`document.querySelector('.comment-select input[data-bulk-select]').click()`);
	await wait(`document.querySelector('[data-bulk-count]').textContent === '1 comment selected'`, 3000);
	await shot('moderation');
	await goto(base + '/workspace/reports');
	await wait(`!!document.querySelector('.admin-title') && document.querySelector('.admin-title').textContent === 'Reports'`);
	await waitForScript('/admin-stories.js');
	await assertLazyScripts(['/admin-stories.js'], 'reports');
	assert(await ev(`!!document.querySelector('.admin-sub')`), 'reports page should render');
	assert(await ev(`!!document.querySelector('.report-filter-form input[name="q"]') && !!document.querySelector('.report-filter-form input[name="reporter"]') && !!document.querySelector('.report-filter-form input[name="author"]')`), 'report filters should render');
	assert(await ev(`(() => { const w = s => document.querySelector(s)?.getBoundingClientRect().width || 0; return ['.report-filter-form input[name="q"]', '.report-filter-form input[name="reporter"]', '.report-filter-form input[name="author"]'].every(sel => w(sel) > 100 && w(sel) < 300); })()`), 'report filter controls should keep compact widths');
	assert(await ev(`!!document.querySelector('[data-bulk-form][data-bulk-noun="report"]')`), 'report bulk toolbar should render');
	await ev(`(() => {
		const q = document.querySelector('.report-filter-form input[name="q"]');
		q.value = 'zzznomatch'; q.dispatchEvent(new Event('input', { bubbles: true }));
		document.querySelector('.report-filter-submit').click();
	})()`);
	await wait(`location.search.includes('q=zzznomatch') && Array.from(document.querySelectorAll('.report-filter-chip')).filter(a => a.getClientRects().length > 0).length === 1 && !!document.querySelector('.admin-empty') && document.querySelector('.admin-empty').textContent.includes('No reports match these filters')`, 5000);
	await ev(`Array.from(document.querySelectorAll('.report-filter-clear')).find(a => a.getClientRects().length > 0).click()`);
	await wait(`location.pathname === '/workspace/reports' && !location.search && !!document.querySelector('.report-filter-form') && document.querySelector('.report-filter-form input[name="q"]')?.value === ''`, 5000);
	await shot('reports');

	// Tag filter on the feed and search form.
	await goto(base + '/?tag=writing');
	await wait(`!!document.querySelector('.feed .story-card .story-title') && document.querySelector('.feed .story-title').textContent === 'Rich Story With Images'`);
	assert(await ev(`!document.querySelector('huginn-slot, huginn-slot-content, huginn-slot-fallback, huginn-raw, huginn-each, huginn-await, huginn-if')`), 'home should render slots, raw HTML and blocks without wrapper elements');
	await assertLazyScripts(['/theme.js'], 'home feed');
	assert(await ev(`!!document.querySelector('.row-arrow') && !!document.querySelector('[data-tag-filter] .tag-btn')`), 'filtered home should render editorial rows and the tag filter');
	assert(await ev(`!!document.querySelector('.ticker-group')`), 'home should render the ticker');
	await goto(base + '/');
	await wait(`!!document.querySelector('[data-theme-home] .panel') && document.querySelectorAll('.row.story-card').length > 0`);
	assert(await ev(`!!document.querySelector('[data-theme-home] .panel') && document.querySelectorAll('.panel').length >= 1`), 'home should render the editorial panel stage');
	assert(await ev(`!!document.querySelector('.row-arrow') && !!document.querySelector('[data-tag-filter] .tag-btn')`), 'home should render editorial rows and the tag filter');
	assert(await ev(`!!document.querySelector('.row-arrow')`), 'row should carry an arrow marker');
	// Theme paper/ink toggle.
	await ev(`document.querySelector('[data-theme-toggle]').click()`); await sleep(80);
	assert.equal(await ev(`document.documentElement.dataset.theme`), 'ink', 'theme toggle should switch to ink mode');
	await ev(`document.querySelector('[data-theme-toggle]').click()`); await sleep(80);
	assert.equal(await ev(`document.documentElement.dataset.theme`), 'paper', 'theme toggle should switch back to paper mode');
	// Multi-select tag filter opens its panel with all tags and closes on Escape.
	await ev(`document.querySelector('[data-tag-filter] [data-tag-more]')?.click()`); await sleep(80);
	assert(await ev(`!document.querySelector('[data-tag-panel]')?.hidden && document.querySelectorAll('[data-tag-panel] .tag-choice').length > 0`), 'tag filter should open the all-tags panel');
	await ev(`document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))`); await sleep(60);
	assert(await ev(`document.querySelector('[data-tag-panel]')?.hidden === true`), 'Escape should close the tag panel');
	const tagFilterWorks = await ev(`(async () => {
		window.__tagNavMarker = 'alive';
		const waitFor = async (fn, ms = 4000) => {
			const start = Date.now();
			while (Date.now() - start < ms) {
				try { if (fn()) return true; } catch (e) {}
				await new Promise(r => setTimeout(r, 40));
			}
			return false;
		};
		const splitTags = r => (r.getAttribute('data-tags') || '').split(/[,，]/).map(s => s.trim()).filter(Boolean);
		const rowsInfo = () => Array.from(document.querySelectorAll('.row[data-tags]')).map(r => ({ tags: splitTags(r), hidden: r.hidden }));
		const first = document.querySelector('[data-tag-filter] [data-tag-name="Writing"]');
		if (!first) return 'missing-first-tag';
		first.scrollIntoView({ block: 'center' });
		await new Promise(r => setTimeout(r, 80));
		first.click();
		if (!await waitFor(() => new URLSearchParams(location.search).get('tags') === 'writing' && !!document.querySelector('[data-tag-filter] .tag-btn.is-active[data-tag="writing"]'))) return 'first-filter-not-applied';
		if (location.hash !== '#latest') return 'missing-latest-hash:' + location.hash;
		if (await waitFor(() => document.querySelector('#latest').getBoundingClientRect().top <= 160, 1500) === false) return 'latest-not-scrolled:' + Math.round(document.querySelector('#latest').getBoundingClientRect().top);
		const afterOne = rowsInfo();
		if (!afterOne.length || !afterOne.every(r => !r.hidden && r.tags.includes('Writing'))) return 'one:' + JSON.stringify(afterOne);
		document.querySelector('[data-tag-filter] [data-tag-more]').click();
		const second = document.querySelector('[data-tag-panel] [data-tag="huginn"]');
		if (!second || second.hidden) return 'missing-second-tag';
		second.click();
		if (!await waitFor(() => new URLSearchParams(location.search).get('tags') === 'writing,huginn' && document.querySelectorAll('[data-tag-filter] .tag-btn.is-active[data-tag]').length === 2 && !!document.querySelector('[data-tag-filter] [data-tag-mode-toggle]'))) return 'second-filter-not-applied';
		document.querySelector('[data-tag-filter] [data-tag-mode-toggle]').click();
		if (!await waitFor(() => new URLSearchParams(location.search).get('tag_mode') === 'and' && document.querySelector('[data-tag-filter] [data-tag-mode-toggle]')?.textContent.trim() === 'AND')) return 'mode-not-applied';
		const afterAnd = rowsInfo();
		if (!afterAnd.length || !afterAnd.every(r => !r.hidden && r.tags.includes('Writing') && r.tags.includes('Huginn'))) return 'and:' + JSON.stringify(afterAnd);
		document.querySelector('[data-tag-filter] [data-tag-all]').click();
		if (!await waitFor(() => !new URLSearchParams(location.search).has('tags') && !!document.querySelector('[data-tag-filter] .tag-btn.tag-all.is-active'))) return 'clear-not-applied';
		return window.__tagNavMarker === 'alive' ? true : 'full-reload';
	})()`);
	assert.equal(tagFilterWorks, true, 'home tag filter should update URL query and swap the home fragment');
	await shot('home');
	// Public header: account dropdown, tooltip, and command trigger work on public pages.
	assert(await ev(`/^\\/icons\\.svg\\?v=[0-9a-f]+#settings$/.test(document.querySelector('.nav-link[href="/workspace/account"] use')?.getAttribute('href') || '')`), 'account dropdown icon should use a versioned sprite URL');
	assert(await ev(`document.querySelectorAll('details[data-andvari-dropdown]').length === 1`), 'account dropdown should render');
	await ev(`document.querySelector('details[data-andvari-dropdown] summary').click()`); await sleep(60);
	assert.equal(await ev(`document.querySelector('details[data-andvari-dropdown]').open`), true, 'account dropdown should open');
	assert.equal(await ev(`document.querySelector('details[data-andvari-dropdown]')?.getAttribute('data-state')`), 'open', 'account dropdown should expose data-state=open');
	assert.equal(await ev(`getComputedStyle(document.querySelector('.andvari-dropdown-menu')).display`), 'block', 'open dropdown menu should be visible via Runes group-open');
	await ev(`document.querySelector('details[data-andvari-dropdown] summary').click()`); await sleep(40);
	assert.equal(await ev(`document.querySelector('details[data-andvari-dropdown]').open`), false, 'account dropdown should close');
	assert.equal(await ev(`document.querySelector('details[data-andvari-dropdown]')?.getAttribute('data-state')`), 'closed', 'account dropdown should expose data-state=closed');
	assert.equal(await ev(`getComputedStyle(document.querySelector('.andvari-dropdown-menu')).display`), 'none', 'closed dropdown menu should be hidden');
	assert(await ev(`!!document.querySelector('.nav-command-trigger[data-dialog-open="search-dialog"]')`), 'header search trigger should open the story search dialog');
	await ev(`document.querySelector('.nav-command-trigger').click()`);
	await wait(`document.getElementById('search-dialog')?.open === true`, 3000);
	await wait(`document.activeElement?.matches?.('#search-dialog [data-site-search-input]') === true`, 2000);
	assert(await ev(`getComputedStyle(document.querySelector('#search-dialog .andvari-dialog-panel')).borderRadius === '0px' && !!document.querySelector('#search-dialog .andvari-dialog-close use')`), 'public search dialog should use square Neobrutalism styling and sprite close icon');
	await ev(`(() => { const i=document.querySelector('#site-search-q'); i.value='Images'; i.dispatchEvent(new Event('input', { bubbles: true })); document.querySelector('#search-dialog .site-search-dialog-form').submit(); })()`);
	await wait(`location.search.includes('q=Images') && document.querySelector('.feed .story-title')?.textContent === 'Rich Story With Images'`, 6000);
	assert(await ev(`!!document.querySelector('.header-left .andvari-tooltip .nav-command-trigger')`), 'header command trigger should be wrapped in Andvari Tooltip');
	assert(await ev(`document.querySelector('.nav-command-trigger').closest('.andvari-tooltip').querySelector('[role="tooltip"]')?.classList.contains('is-bottom')`), 'header tooltip should use bottom placement');
	assert.equal(await ev(`getComputedStyle(document.querySelector('.nav-command-trigger').closest('.andvari-tooltip').querySelector('[role="tooltip"]')).visibility`), 'hidden', 'tooltip should start hidden');
	await ev(`document.querySelector('.nav-command-trigger').focus()`);
	assert.equal(await ev(`getComputedStyle(document.querySelector('.nav-command-trigger').closest('.andvari-tooltip').querySelector('[role="tooltip"]')).visibility`), 'visible', 'tooltip should become visible on focus');
	await ev(`document.querySelector('.nav-command-trigger').blur()`);
	assert.equal(await ev(`getComputedStyle(document.querySelector('.nav-command-trigger').closest('.andvari-tooltip').querySelector('[role="tooltip"]')).visibility`), 'hidden', 'tooltip should hide on blur');
	assert.equal(await ev(`getComputedStyle(document.querySelector('.mobile-nav-tooltip')).display`), 'none', 'mobile tooltip wrapper hidden on desktop');

	// Mobile navigation Sheet + focus restore + desktop nav hidden at mobile width.
	await send('Emulation.setDeviceMetricsOverride', { width: 390, height: 800, deviceScaleFactor: 1, mobile: false });
	await goto(base + '/');
	await wait(`!!document.querySelector('.mobile-nav-trigger') && getComputedStyle(document.querySelector('.mobile-nav-trigger')).display !== 'none' && getComputedStyle(document.querySelector('.nav')).display === 'none'`);
	assert.notEqual(await ev(`getComputedStyle(document.querySelector('.mobile-nav-tooltip')).display`), 'none', 'mobile tooltip wrapper should show at mobile width');
	assert(await ev(`document.querySelector('.mobile-nav-tooltip [role="tooltip"]')?.textContent === 'Menu'`), 'mobile menu button should carry a Tooltip');
	assert(await ev(`document.querySelector('.mobile-nav-trigger').getAttribute('data-dialog-open') === 'mobile-nav'`), 'mobile menu trigger should target Sheet');
	await ev(`document.querySelector('.mobile-nav-trigger').click()`); await wait(`document.getElementById('mobile-nav')?.open === true`, 3000);
	assert.equal(await ev(`document.body.style.overflow`), 'hidden', 'mobile sheet should lock body scroll');
	assert(await ev(`!!document.querySelector('#mobile-nav .mobile-nav-link[href="/workspace/account"]')`), 'mobile sheet should contain nav links');
	await ev(`document.querySelector('#mobile-nav [data-dialog-close]').click()`); await wait(`document.getElementById('mobile-nav')?.open === false`, 3000);
	assert.equal(await ev(`document.body.style.overflow`), '', 'closing mobile sheet should restore body scroll');
	await wait(`document.activeElement === document.querySelector('.mobile-nav-trigger')`, 2000);
	await goto(base + '/workspace/overview');
	await wait(`!!document.querySelector('.admin-mobile-trigger') && getComputedStyle(document.querySelector('.admin-mobile-trigger')).display !== 'none' && getComputedStyle(document.querySelector('.admin-sidebar')).display === 'none'`);
	await ev(`document.querySelector('.admin-mobile-trigger').click()`);
	await wait(`document.getElementById('admin-sidebar')?.open === true`, 3000);
	assert(await ev(`!!document.querySelector('#admin-sidebar a[href="/workspace/settings"]')`), 'mobile admin sheet should expose Settings');
	await ev(`document.querySelector('#admin-sidebar [data-dialog-close]').click()`);
	await wait(`document.getElementById('admin-sidebar')?.open === false`, 3000);
	await wait(`document.activeElement === document.querySelector('.admin-mobile-trigger')`, 2000);
	await send('Emulation.clearDeviceMetricsOverride');
	// Role-based workspace navigation: author sees Create entries only; admin sees all groups.
	await send('Network.setCookie', { name: 'muninn_session', value: peerMatch[1], domain: '127.0.0.1', path: '/' });
	await goto(base + '/workspace/stories');
	await wait(`!!document.querySelector('.admin-sidebar a[href="/workspace/stories"]')`);
	assert(await ev(`Array.from(document.querySelectorAll('.admin-sidebar a')).some(a => a.getAttribute('href') === '/workspace/stories' && a.getClientRects().length > 0)`), 'author workspace should show Stories');
	assert(await ev(`Array.from(document.querySelectorAll('.admin-sidebar a')).some(a => a.getAttribute('href') === '/workspace/media' && a.getClientRects().length > 0)`), 'author workspace should show Media');
	assert(await ev(`!Array.from(document.querySelectorAll('.admin-sidebar a[href="/workspace/overview"], .admin-sidebar a[href="/workspace/comments"], .admin-sidebar a[href="/workspace/tags"], .admin-sidebar a[href="/workspace/settings"], .admin-sidebar a[href="/workspace/audit"]')).some(a => a.getClientRects().length > 0)`), 'author workspace should hide staff entries');
	assert(await ev(`!!document.querySelector('.me-status-filter') && !!document.querySelector('.my-story')`), 'author should land on personal stories list');
	assert.equal(await ev(`document.querySelector('.admin-brand')?.getAttribute('href')`), '/workspace/stories', 'author brand should link to personal workspace');
	assert.equal(await ev(`document.querySelector('.admin-brand-text small')?.textContent`), 'Workspace');
	await send('Network.setCookie', { name: 'muninn_session', value: session[1], domain: '127.0.0.1', path: '/' });
	await goto(base + '/workspace/overview');
	await wait(`document.querySelector('.admin-title')?.textContent === 'Workspace'`);
	assert(await ev(`Array.from(document.querySelectorAll('.admin-sidebar a')).filter(a => ['/workspace/stories','/workspace/media','/workspace/overview','/workspace/comments','/workspace/reports','/workspace/tags','/workspace/settings','/workspace/settings/collaboration','/workspace/audit'].includes(a.getAttribute('href'))).every(a => a.getClientRects().length > 0)`), 'admin workspace should show all role groups');
	assert.equal(await ev(`document.querySelector('.admin-brand')?.getAttribute('href')`), '/workspace/overview', 'staff brand should link to workspace overview');
	// Soft navigation loads page-specific scripts on demand.
	await assertLazyScripts([], 'overview');
	const overviewTitle = await ev('document.title');
	await ev(`(() => {
		window.__huginnNavRequests = [];
		if (!window.__huginnOrigFetch) {
			window.__huginnOrigFetch = window.fetch;
			window.fetch = function(input, init) {
				const h = init && init.headers;
				let fragment = '';
				if (h) {
					if (typeof h.get === 'function') fragment = h.get('X-Huginn-Fragment') || '';
					else fragment = h['X-Huginn-Fragment'] || h['x-huginn-fragment'] || '';
				}
				const url = typeof input === 'string' ? input : (input && input.url) || '';
				const reqIndex = url.includes('/workspace/stories') ? window.__huginnNavRequests.length : -1;
				const p = window.__huginnOrigFetch.apply(this, arguments);
				if (reqIndex >= 0) {
					const entry = { url, fragment, respFragment: '' };
					window.__huginnNavRequests.push(entry);
					p.then(r => { entry.respFragment = r.headers.get('x-huginn-fragment') || ''; entry.status = r.status; }).catch(() => {});
				}
				return p;
			};
		}
		window.__keepSidebar = document.querySelector('.admin-sidebar');
		return true;
	})()`);
	await ev(`document.querySelector('.admin-sidebar a[href="/workspace/stories"]').click()`);
	await wait(`location.pathname === '/workspace/stories' && !!document.querySelector('.story-row')`, 5000);
	await wait(`window.__huginnNavRequests?.some(r => r.fragment === '1' && r.respFragment === '1')`, 3000);
	assert(await ev(`!!document.querySelector('.admin-sidebar a[href="/workspace/stories"]')?.classList.contains('is-active')`), 'soft nav should refresh opt-in layout nav state');
	assert(await ev(`!document.querySelector('.admin-sidebar a[href="/workspace/overview"]')?.classList.contains('is-active')`), 'soft nav should clear old layout nav state');
	assert(await ev(`document.title !== ${JSON.stringify(overviewTitle)} && document.title.length > 0`), 'soft nav should update the document title from fragment metadata');
	assert(await waitForScript('/admin-stories.js'), 'soft nav should load admin-stories.js');
	assert(await waitForScript('/presence-list.js'), 'soft nav should load presence-list.js');
	await assertLazyScripts(['/admin-stories.js', '/presence-list.js'], 'soft nav stories');
	await ev(`document.querySelector('.admin-sidebar a[href="/workspace/write"]').click()`);
	await wait(`location.pathname === '/workspace/write' && !!document.querySelector('[data-editor-content]')`, 5000);
	assert(await waitForScript('/editor.js'), 'soft nav should load editor.js');
	assert(await waitForScript('/presence.js'), 'soft nav should load presence.js');
	await wait(`document.querySelector('[data-editor-content]')?.getAttribute('data-editor-ready') === '1'`, 5000);
	await assertLazyScripts(['/admin-stories.js', '/presence-list.js', '/editor.js', '/presence.js'], 'soft nav editor');
	// View site crosses from the workspace layout island to the public site layout island.
	await ev(`document.querySelector('.admin-sidebar .admin-sidebar-links a[href="/"]').click()`);
	await wait(`location.pathname === '/' && !!document.querySelector('.site-header') && !document.querySelector('.admin-shell')`, 6000);
	assert(await ev(`getComputedStyle(document.querySelector('.site-header')).display !== 'none' && document.querySelector('.site header.site-header .logo')?.textContent.trim().length > 0`), 'View site should switch from the workspace layout to the public site layout');
	assert(await ev(`document.body.innerText.includes('Latest stories') || document.body.innerText.includes('Nothing published yet.') || !!document.querySelector('.feed')`), 'View site should render the public home feed');
	// Editorial home -> story soft nav: curtain transition + stale home closures must not mutate story DOM.
	await wait(`!!document.querySelector('[data-theme-home]') && !!document.querySelector('.row.story-card')`, 5000);
	const rowHref = await ev(`document.querySelector('.row.story-card').getAttribute('href')`);
	await ev(`document.querySelector('.row.story-card').click()`);
	await wait(`location.pathname === ${JSON.stringify(rowHref)} && !!document.querySelector('.story-h1')`, 6000);
	await sleep(1100);
	assert(await ev(`document.querySelector('[data-curtain]')?.getAttribute('aria-hidden') === 'true' && !!document.querySelector('[data-story-body]')`), 'story page should reveal after the curtain transition');
	await ev(`window.dispatchEvent(new Event('resize')); window.dispatchEvent(new Event('resize'))`);
	await sleep(500);
	assert(await ev(`!!document.querySelector('.story-h1') && !!document.querySelector('[data-story-body]') && document.querySelectorAll('.story-page .ticker-group').length === 0 && !!document.querySelector('.story-article .story-body')`), 'stale home ticker callbacks must not mutate story content after soft navigation');
	await ev(`history.back()`);
	await wait(`location.pathname === '/' && !!document.querySelector('[data-theme-home]') && !!document.querySelector('.row.story-card')`, 6000);
	await sleep(1100);
	assert(await ev(`!!document.querySelector('.ticker-group') && !document.querySelector('.story-layout') && document.querySelector('[data-curtain]')?.getAttribute('aria-hidden') === 'true'`), 'back to home should restore the index after the curtain transition');
	console.log('ui smoke: OK');
} finally {
	try { ws && ws.close(); } catch {}
	browser.kill('SIGKILL'); server.kill('SIGKILL');
	await sleep(120);
	fs.rmSync(tmp, { recursive: true, force: true });
}
