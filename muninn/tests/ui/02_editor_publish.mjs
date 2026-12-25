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

