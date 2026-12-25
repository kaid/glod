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

