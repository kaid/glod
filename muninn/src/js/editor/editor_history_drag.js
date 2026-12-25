  /* ---- Undo/redo history (content snapshots) ---- */
  var histories = new WeakMap();

  function updateHistoryButtons(form) {
    var h = histories.get(form);
    if (!h) return;
    var undoBtn = form.querySelector('[data-editor-undo]');
    var redoBtn = form.querySelector('[data-editor-redo]');
    if (undoBtn) undoBtn.disabled = h.index <= 0;
    if (redoBtn) redoBtn.disabled = h.index >= h.stack.length - 1;
  }

  function pushHistory(form) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    var h = histories.get(form);
    if (!h) {
      h = { stack: [content.innerHTML], index: 0, timer: null };
      histories.set(form, h);
      updateHistoryButtons(form);
      return;
    }
    var html = content.innerHTML;
    if (h.stack[h.index] === html) { updateHistoryButtons(form); return; }
    h.stack = h.stack.slice(0, h.index + 1);
    h.stack.push(html);
    if (h.stack.length > 100) h.stack.shift();
    h.index = h.stack.length - 1;
    updateHistoryButtons(form);
  }

  function scheduleHistory(form) {
    var h = histories.get(form);
    if (!h) { pushHistory(form); return; }
    if (h.timer) clearTimeout(h.timer);
    h.timer = setTimeout(function () {
      h.timer = null;
      pushHistory(form);
    }, 350);
  }

  function applyHistory(form, delta) {
    var h = histories.get(form);
    var content = form && form.querySelector ? form.querySelector('[data-editor-content]') : null;
    if (!h || !content) return;
    if (h.timer) { clearTimeout(h.timer); h.timer = null; }
    var next = h.index + delta;
    if (next < 0 || next >= h.stack.length) return;
    h.index = next;
    content.innerHTML = h.stack[next];
    hideSlashMenu(form);
    hideImageToolbar();
    closeLinkPopover(form);
    syncSource(form);
    updateToolbarState(form);
    updateHistoryButtons(form);
    setStatus(form, 'Unsaved changes');
    scheduleAutosave(form);
    try { content.focus(); placeCaretAtEnd(content); } catch (e) {}
  }

  function initHistory(form, content) {
    if (histories.has(form)) return;
    histories.set(form, { stack: [content.innerHTML], index: 0, timer: null });
    updateHistoryButtons(form);
  }

  /* ---- Block drag/reorder ---- */
  var dragBlock = null;
  var dragForm = null;
  var dragTarget = null;
  var dragAfter = false;
  var dragHandleEl = null;
  var dropLineEl = null;
  var dragHandles = new WeakMap();

  function getTopBlock(content) {
    var block = getCurrentBlock(content);
    if (!block) return null;
    while (block.parentNode && block.parentNode !== content) block = block.parentNode;
    return block.parentNode === content ? block : null;
  }

  function ensureDragHandle(form) {
    if (dragHandles.has(form)) return;
    var handle = document.createElement('button');
    handle.type = 'button';
    handle.className = 'editor-drag-handle';
    handle.setAttribute('data-drag-handle', '1');
    handle.setAttribute('aria-label', 'Drag to reorder block');
    handle.title = 'Drag to reorder block (Alt+↑/↓)';
    handle.textContent = '⋮⋮';
    handle.style.cssText = 'position:fixed;display:none;z-index:70;align-items:center;justify-content:center;width:24px;height:28px;border:0;border-radius:6px;background:transparent;color:#9ca3af;cursor:grab;font-size:13px;line-height:1;padding:0;user-select:none;';
    handle.addEventListener('mousedown', function (ev) {
      var f = handle.closest('form[data-editor-form]');
      var c = f && f.querySelector('[data-editor-content]');
      if (!f || !c) return;
      var idx = parseInt(handle.getAttribute('data-block-index') || '-1', 10);
      var block = idx >= 0 ? c.children[idx] : null;
      if (!block) return;
      ev.preventDefault();
      ev.stopPropagation();
      pushHistory(f);
      dragBlock = block;
      dragForm = f;
      dragTarget = null;
      dragAfter = false;
      block.style.opacity = '0.45';
      handle.style.cursor = 'grabbing';
      dropLineEl = document.createElement('div');
      dropLineEl.className = 'editor-drop-line';
      dropLineEl.style.cssText = 'position:fixed;display:none;z-index:80;height:3px;border-radius:2px;background:var(--accent,#e11d48);pointer-events:none;';
      document.body.appendChild(dropLineEl);
    });
    form.appendChild(handle);
    dragHandles.set(form, handle);
  }

  function cleanupDrag() {
    if (dragBlock) dragBlock.style.opacity = '';
    if (dragHandleEl) dragHandleEl.style.cursor = 'grab';
    if (dropLineEl && dropLineEl.parentNode) dropLineEl.parentNode.removeChild(dropLineEl);
    dropLineEl = null;
    dragBlock = null;
    dragForm = null;
    dragTarget = null;
    dragAfter = false;
  }

  function onDragMove(ev) {
    if (!dragBlock || !dragForm) return;
    var content = dragForm.querySelector('[data-editor-content]');
    if (!content) return;
    ev.preventDefault();
    var kids = Array.from(content.children);
    var target = null;
    var after = false;
    for (var i = 0; i < kids.length; i++) {
      var kid = kids[i];
      if (kid === dragBlock) continue;
      var rect = kid.getBoundingClientRect();
      if (ev.clientY < rect.top) { target = kid; after = false; break; }
      if (ev.clientY <= rect.bottom) {
        target = kid;
        after = ev.clientY > rect.top + rect.height / 2;
        break;
      }
      target = kid;
      after = true;
    }
    dragTarget = target;
    dragAfter = after;
    if (!target || !dropLineEl) {
      if (dropLineEl) dropLineEl.style.display = 'none';
      return;
    }
    var trect = target.getBoundingClientRect();
    var y = after ? trect.bottom : trect.top;
    dropLineEl.style.display = 'block';
    dropLineEl.style.left = trect.left + 'px';
    dropLineEl.style.top = (y - 1) + 'px';
    dropLineEl.style.width = trect.width + 'px';
  }

  function afterBlockMove(form, block) {
    hideSlashMenu(form);
    hideImageToolbar();
    syncSource(form);
    setStatus(form, 'Unsaved changes');
    pushHistory(form);
    scheduleAutosave(form);
    if (block) {
      try { contentFocus(form, block); } catch (e) {}
    }
  }

  function contentFocus(form, block) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    content.focus();
    if (block) placeCaretAtEnd(block);
  }

  function onDragEnd(ev) {
    if (!dragBlock || !dragForm) return;
    var form = dragForm;
    var block = dragBlock;
    var target = dragTarget;
    var after = dragAfter;
    cleanupDrag();
    if (!target || target === block || target.parentNode !== form.querySelector('[data-editor-content]')) return;
    var content = form.querySelector('[data-editor-content]');
    content.insertBefore(block, after ? target.nextSibling : target);
    afterBlockMove(form, block);
  }

  function moveBlockByKeyboard(form, direction) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return false;
    var block = getTopBlock(content);
    if (!block) return false;
    var sibling = direction < 0 ? block.previousElementSibling : block.nextElementSibling;
    if (!sibling) return false;
    pushHistory(form);
    content.insertBefore(block, direction < 0 ? sibling : sibling.nextSibling);
    afterBlockMove(form, block);
    return true;
  }

  function afterFormat(form) {
    hideSlashMenu(form);
    updateToolbarState(form);
    syncSource(form);
    setStatus(form, 'Unsaved changes');
    pushHistory(form);
    scheduleAutosave(form);
  }

  // Turn the list item into a paragraph, keeping sibling items in their own lists.
  function convertListItemToParagraph(li) {
    var list = li.parentElement;
    if (!list) return null;
    var parent = list.parentNode;
    var p = document.createElement('p');
    while (li.firstChild) p.appendChild(li.firstChild);
    if (!p.firstChild) p.appendChild(document.createElement('br'));
    var parts = [];
    if (li.previousElementSibling) {
      var before = document.createElement(list.tagName.toLowerCase());
      if (list.getAttribute('class')) before.setAttribute('class', list.getAttribute('class'));
      while (li.previousSibling) before.insertBefore(li.previousSibling, before.firstChild);
      parts.push(before);
    }
    parts.push(p);
    if (li.nextElementSibling) {
      var after = document.createElement(list.tagName.toLowerCase());
      if (list.getAttribute('class')) after.setAttribute('class', list.getAttribute('class'));
      while (li.nextSibling) after.appendChild(li.nextSibling);
      parts.push(after);
    }
    var frag = document.createDocumentFragment();
    for (var i = 0; i < parts.length; i++) frag.appendChild(parts[i]);
    parent.replaceChild(frag, list);
    placeCaretAtEnd(p);
    return p;
  }

  function toggleList(form, content, ordered) {
    var block = getCurrentBlock(content);
    if (!block) return;
    var want = ordered ? 'OL' : 'UL';
    var li = block.tagName === 'LI' ? block : null;
    var list = li ? li.parentElement : null;
    if (list && (list.tagName === 'UL' || list.tagName === 'OL')) {
      if (list.tagName === want) {
        convertListItemToParagraph(li);
      } else {
        var swapped = document.createElement(want.toLowerCase());
        while (list.firstChild) swapped.appendChild(list.firstChild);
        list.parentNode.replaceChild(swapped, list);
        var current = swapped.querySelector('li');
        if (current) placeCaretAtEnd(current);
      }
      return;
    }
    if (block.tagName === 'UL' || block.tagName === 'OL') {
      var item = block.querySelector('li');
      if (!item) return;
      li = item;
      list = block;
    }
    var target = li || block;
    if (target.tagName === 'UL' || target.tagName === 'OL') target = target.querySelector('li') || target;
    var listEl = document.createElement(want.toLowerCase());
    var newItem = document.createElement('li');
    while (target.firstChild) newItem.appendChild(target.firstChild);
    if (!newItem.firstChild) newItem.appendChild(document.createElement('br'));
    listEl.appendChild(newItem);
    target.parentNode.replaceChild(listEl, target);
    placeCaretAtEnd(newItem);
  }

  var BLOCK_TAGS = { h2: 'H2', h3: 'H3', quote: 'BLOCKQUOTE', code: 'PRE', p: 'P' };

  function setBlockTag(block, tagName) {
    if (!block || !block.parentNode) return null;
    var el = document.createElement(tagName.toLowerCase());
    while (block.firstChild) el.appendChild(block.firstChild);
    if (!el.firstChild) el.appendChild(document.createElement('br'));
    if (tagName === 'PRE') {
      var text = el.textContent || '';
      el.textContent = text;
    }
    block.parentNode.replaceChild(el, block);
    placeCaretAtEnd(el);
    return el;
  }

  function toggleBlock(form, kind) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    content.focus();
    var block = getCurrentBlock(content);
    if (!block) return;
    var want = BLOCK_TAGS[kind];
    if (!want) return;
    if (block.tagName === 'LI') block = convertListItemToParagraph(block);
    if (!block) return;
    if (block.tagName === 'UL' || block.tagName === 'OL') {
      var first = block.querySelector('li');
      if (!first) return;
      block = convertListItemToParagraph(first);
      if (!block) return;
    }
    var inner = block;
    if (block.tagName === 'BLOCKQUOTE' && block.children.length === 1) inner = block.children[0];
    var target = inner.tagName === want ? 'P' : want;
    var made = setBlockTag(inner, target);
    if (made && block.tagName === 'BLOCKQUOTE' && inner !== block && !block.textContent.trim() && !block.querySelector('img, hr, pre')) {
      block.parentNode.replaceChild(made, block);
    }
    afterFormat(form);
  }

  function insertDivider(form) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    content.focus();
    var block = getCurrentBlock(content);
    var hr = document.createElement('hr');
    var p = document.createElement('p');
    p.appendChild(document.createElement('br'));
    if (block && block.parentNode) {
      if (block.tagName === 'P' && !block.textContent.trim() && !block.querySelector('img, br, hr')) {
        block.parentNode.replaceChild(hr, block);
      } else {
        block.parentNode.insertBefore(hr, block.nextSibling);
      }
      hr.parentNode.insertBefore(p, hr.nextSibling);
    } else {
      content.appendChild(hr);
      content.appendChild(p);
    }
    placeCaret(p, 0);
    afterFormat(form);
  }

  function isCaretAtEnd(block) {
    var sel = window.getSelection && window.getSelection();
    if (!sel || sel.rangeCount === 0) return false;
    var range = sel.getRangeAt(0).cloneRange();
    var after = document.createRange();
    after.selectNodeContents(block);
    after.setStart(range.endContainer, range.endOffset);
    return after.toString().length === 0;
  }

