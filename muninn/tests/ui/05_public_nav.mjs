	// Tag filter on the feed and search form.
	await goto(base + '/?tag=writing');
	await wait(`!!document.querySelector('.feed .story-card .story-title') && document.querySelector('.feed .story-title').textContent === 'Rich Story With Images'`);
	assert(await ev(`!document.querySelector('huginn-slot, huginn-slot-content, huginn-slot-fallback, huginn-raw, huginn-each, huginn-await, huginn-if')`), 'home should render slots, raw HTML and blocks without wrapper elements');
	assert(await ev(`Array.from(document.scripts).some(s => /\\/theme-packages\\/neobrutalism\\.js\\?v=[0-9a-f]+$/.test(s.src))`), 'home feed should load the theme package script');
	await assertLazyScripts([], 'home feed');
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
		window.scrollTo(0, 0);
		await new Promise(r => setTimeout(r, 60));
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
