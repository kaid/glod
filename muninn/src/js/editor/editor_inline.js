  function showSlashMenu(form, content) {
    var menu = form.querySelector('[data-slash-menu]');
    if (!menu) return;
    var block = getCurrentBlock(content);
    if (!block || block.tagName !== 'P') { menu.classList.add('is-hidden'); return; }
    var text = (block.textContent || '').trim();
    if (!text.startsWith('/')) { menu.classList.add('is-hidden'); return; }
    var count = filterSlashMenu(form, text.slice(1));
    if (count === 0) { menu.classList.add('is-hidden'); return; }
    menu.classList.remove('is-hidden');
    try {
      var sel = window.getSelection();
      var range = sel.getRangeAt(0).cloneRange();
      range.collapse(true);
      var rect = range.getBoundingClientRect();
      menu.style.left = Math.max(16, Math.min(rect.left, window.innerWidth - 240)) + 'px';
      menu.style.top = Math.min(rect.bottom + 8, window.innerHeight - 320) + 'px';
    } catch (e) {
      menu.style.left = '24px';
      menu.style.top = '160px';
    }
  }

  function hideSlashMenu(form) {
    var menu = form && form.querySelector('[data-slash-menu]');
    if (menu) menu.classList.add('is-hidden');
  }

  var savedRanges = new WeakMap();

  function saveSelection(form) {
    var sel = window.getSelection && window.getSelection();
    if (!sel || sel.rangeCount === 0) return;
    var content = form.querySelector('[data-editor-content]');
    if (!content || !content.contains(sel.anchorNode)) return;
    savedRanges.set(form, sel.getRangeAt(0).cloneRange());
  }

  function restoreSelection(form, content) {
    var range = savedRanges.get(form);
    content.focus();
    if (!range) return false;
    var sel = window.getSelection && window.getSelection();
    if (!sel) return false;
    try {
      sel.removeAllRanges();
      sel.addRange(range);
      return true;
    } catch (e) {
      return false;
    }
  }

  function selectionToolbarRect(form) {
    var sel = window.getSelection && window.getSelection();
    if (!sel || sel.rangeCount === 0) return null;
    var content = form.querySelector('[data-editor-content]');
    if (!content || content.getAttribute('data-content-locked') === '1' || !content.contains(sel.anchorNode) || sel.isCollapsed) return null;
    var range = sel.getRangeAt(0);
    var rect = range.getBoundingClientRect();
    if (!rect || (rect.width === 0 && rect.height === 0)) return null;
    return rect;
  }

  function hideSelectionToolbar() {
    document.querySelectorAll('[data-selection-toolbar]').forEach(function (el) { el.classList.add('is-hidden'); });
  }

  function positionSelectionToolbar(form) {
    var rect = selectionToolbarRect(form);
    var toolbar = form.querySelector('[data-selection-toolbar]');
    if (!rect || !toolbar) {
      if (toolbar) toolbar.classList.add('is-hidden');
      return;
    }
    var popover = form.querySelector('[data-link-popover]');
    if (popover && !popover.classList.contains('is-hidden')) return;
    toolbar.classList.remove('is-hidden');
    var maxLeft = Math.max(12, window.innerWidth - toolbar.offsetWidth - 12);
    toolbar.style.left = Math.max(12, Math.min(rect.left + rect.width / 2 - toolbar.offsetWidth / 2, maxLeft)) + 'px';
    toolbar.style.top = Math.max(12, rect.top - toolbar.offsetHeight - 10) + 'px';
  }

  function closeLinkPopover(form) {
    var popover = form && form.querySelector('[data-link-popover]');
    if (popover) popover.classList.add('is-hidden');
  }

  function isEditorBlockNode(node) {
    return node && node.nodeType === 1 && /^(P|H2|H3|BLOCKQUOTE|LI|PRE|FIGCAPTION)$/.test(node.tagName);
  }

  function selectedBlocks(content, range) {
    var out = [];
    var all = content.querySelectorAll('p, h2, h3, blockquote, li, pre, figcaption');
    for (var i = 0; i < all.length; i++) {
      var el = all[i];
      if (el.querySelector && el.querySelector('p, h2, h3, blockquote, li, pre, figcaption')) continue;
      var hit = false;
      try { hit = range.intersectsNode ? range.intersectsNode(el) : true; } catch (e) { hit = false; }
      if (hit) out.push(el);
    }
    return out;
  }

  function moveBoundaryIntoChild(r, block, isEnd) {
    if (isEnd) {
      if (r.endContainer !== block || r.endOffset <= 0) return;
      var endChild = block.childNodes[r.endOffset - 1];
      if (!endChild) return;
      var endText = textEdge(endChild, true);
      if (endText) r.setEnd(endText, endText.nodeValue.length);
      else r.setEnd(endChild, endChild.childNodes.length);
    } else {
      if (r.startContainer !== block || r.startOffset >= block.childNodes.length) return;
      var startChild = block.childNodes[r.startOffset];
      if (!startChild) return;
      var startText = textEdge(startChild, false);
      if (startText) r.setStart(startText, 0);
      else r.setStart(startChild, 0);
    }
  }

  function clipRangeToBlock(range, block) {
    var r = range.cloneRange();
    if (!block.contains(r.startContainer)) {
      try { r.setStart(block, 0); } catch (e) { return null; }
    }
    if (!block.contains(r.endContainer)) {
      try { r.setEnd(block, block.childNodes.length); } catch (e) { return null; }
    }
    try {
      moveBoundaryIntoChild(r, block, false);
      moveBoundaryIntoChild(r, block, true);
    } catch (e) {}
    if (r.collapsed) return null;
    return r;
  }

  function rangeInnerCode(range, block) {
    var startNode = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentNode;
    var endNode = range.endContainer.nodeType === 1 ? range.endContainer : range.endContainer.parentNode;
    var startCode = findAncestorWithin(startNode, block, ['CODE']);
    var endCode = findAncestorWithin(endNode, block, ['CODE']);
    if (startCode && endCode && startCode === endCode) return { code: startCode, both: true };
    return { start: startCode, end: endCode, both: false };
  }

  function textEdge(node, fromEnd) {
    if (!node) return null;
    if (node.nodeType === 3) return node;
    var walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
    var first = null, last = null, fallback = null, n;
    while ((n = walker.nextNode())) {
      if (!fallback) fallback = n;
      if (n.nodeValue.length === 0) continue;
      if (!first) first = n;
      last = n;
    }
    if (fromEnd) return last || fallback;
    return first || fallback;
  }

  function selectCodeSpan(sel, codes) {
    if (!codes || codes.length === 0) return;
    var first = codes[0];
    var last = codes[codes.length - 1];
    var firstNode = textEdge(first, false);
    var lastNode = textEdge(last, true);
    var keep = document.createRange();
    try {
      if (firstNode) keep.setStart(firstNode, 0); else keep.setStart(first, 0);
      if (lastNode) keep.setEnd(lastNode, lastNode.nodeValue.length); else keep.setEnd(last, last.childNodes.length);
      sel.removeAllRanges();
      sel.addRange(keep);
    } catch (e) {}
  }

  function wrapRangeSegmentsWithCode(range) {
    var frag = range.extractContents();
    var nodes = Array.prototype.slice.call(frag.childNodes);
    var out = document.createDocumentFragment();
    var codes = [];
    var current = null;
    function ensureCode() {
      if (!current) {
        current = document.createElement('code');
        codes.push(current);
        out.appendChild(current);
      }
      return current;
    }
    for (var i = 0; i < nodes.length; i++) {
      var node = nodes[i];
      if (node.nodeType === 1 && node.tagName === 'BR') {
        out.appendChild(node);
        current = null;
        continue;
      }
      if (node.nodeType === 1 && isEditorBlockNode(node)) {
        // Defensive fallback: never put block elements inside inline code.
        out.appendChild(node);
        current = null;
        continue;
      }
      ensureCode().appendChild(node);
    }
    range.insertNode(out);
    return codes;
  }

  function toggleInline(form, kind) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    content.focus();
    var sel = window.getSelection && window.getSelection();
    if (!sel || sel.rangeCount === 0) return;
    var range = sel.getRangeAt(0);
    if (kind === 'bold' || kind === 'italic') {
      try { document.execCommand(kind, false, null); } catch (e) {}
      afterFormat(form);
      return;
    }
    if (sel.isCollapsed) {
      var empty = document.createElement('code');
      empty.appendChild(document.createTextNode('\u200b'));
      range.insertNode(empty);
      var caret = document.createRange();
      caret.setStart(empty.firstChild, 1);
      caret.collapse(true);
      sel.removeAllRanges();
      sel.addRange(caret);
      afterFormat(form);
      return;
    }
    var startNode = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentNode;
    var endNode = range.endContainer.nodeType === 1 ? range.endContainer : range.endContainer.parentNode;
    var startAnc = findAncestorWithin(startNode, content, ['CODE']);
    var endAnc = findAncestorWithin(endNode, content, ['CODE']);
    if (startAnc && endAnc && startAnc === endAnc) {
      unwrapNode(startAnc);
      afterFormat(form);
      return;
    }
    var blocks = selectedBlocks(content, range);
    var entries = [];
    for (var i = 0; i < blocks.length; i++) {
      var clipped = clipRangeToBlock(range, blocks[i]);
      if (clipped) entries.push({ block: blocks[i], range: clipped });
    }
    if (entries.length === 0) {
      var fallback = wrapRangeSegmentsWithCode(range);
      selectCodeSpan(sel, fallback);
      afterFormat(form);
      return;
    }
    var codes = [];
    for (var j = entries.length - 1; j >= 0; j--) {
      var entry = entries[j];
      var inner = rangeInnerCode(entry.range, entry.block);
      if (inner.both) {
        unwrapNode(inner.code);
        continue;
      }
      if (inner.start || inner.end) {
        if (inner.start) unwrapNode(inner.start);
        if (inner.end && inner.end !== inner.start && inner.end.parentNode) unwrapNode(inner.end);
        continue;
      }
      var produced = wrapRangeSegmentsWithCode(entry.range);
      if (produced.length > 0) codes = produced.concat(codes);
      if (entry.block.normalize) entry.block.normalize();
    }
    if (codes.length > 0) selectCodeSpan(sel, codes);
    afterFormat(form);
  }

  async function uploadImageFile(file) {
    if (!file || !/^image\//i.test(file.type || '')) throw new Error('Please choose an image file.');
    if (file.size > 5 * 1024 * 1024) throw new Error('Image must be under 5MB.');
    var resp = await fetch('/api/uploads', { method: 'POST', headers: { 'Content-Type': file.type }, body: file });
    var data = await resp.json();
    if (!resp.ok || !data || !data.ok) throw new Error((data && data.error) || 'Upload failed');
    return data.url;
  }

  function insertFigure(form, url, alt) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    restoreSelection(form, content);
    var safeAlt = escapeHtml(alt || '');
    var html = '<figure><img src="' + escapeHtml(url) + '" alt="' + safeAlt + '"><figcaption></figcaption></figure><p><br></p>';
    try {
      document.execCommand('insertHTML', false, html);
    } catch (e) {
      content.insertAdjacentHTML('beforeend', html);
    }
    syncSource(form);
    setStatus(form, 'Saving…');
    pushHistory(form);
    scheduleAutosave(form);
  }

  function renderCoverPreview(form) {
    var hidden = form.querySelector('[data-cover-value]');
    var preview = form.querySelector('[data-cover-preview]');
    if (!hidden || !preview) return;
    var url = (hidden.value || '').trim();
    preview.innerHTML = '';
    if (!url) {
      preview.classList.add('is-hidden');
      return;
    }
    var img = document.createElement('img');
    img.src = url;
    img.alt = 'Cover image';
    var remove = document.createElement('button');
    remove.type = 'button';
    remove.className = 'editor-cover-remove';
    remove.setAttribute('data-cover-remove', '1');
    remove.textContent = 'Remove cover';
    preview.appendChild(img);
    preview.appendChild(remove);
    preview.classList.remove('is-hidden');
  }

  function triggerImagePicker(form) {
    replaceFigure = null;
    saveSelection(form);
    hideSlashMenu(form);
    var input = form.querySelector('[data-image-input]');
    if (input) input.click();
  }

  var replaceFigure = null;
  var activeFigure = null;

  function selectionTextNodes(content, range) {
    var out = [];
    var walker = document.createTreeWalker(content, NodeFilter.SHOW_TEXT);
    var node;
    while ((node = walker.nextNode())) {
      if (!node.nodeValue || node.nodeValue.length === 0) continue;
      var hit = false;
      try { hit = range.intersectsNode(node); } catch (e) { hit = false; }
      if (!hit) continue;
      var start = range.startContainer === node ? range.startOffset : 0;
      var end = range.endContainer === node ? range.endOffset : node.nodeValue.length;
      if (end > start) out.push(node);
    }
    return out;
  }

  function nodeHasInlineStyle(node, content, tags) {
    var parent = node.nodeType === 1 ? node : node.parentNode;
    return !!findAncestorWithin(parent, content, tags);
  }

  var INLINE_STYLE_TAGS = {
    bold: ['STRONG', 'B'],
    italic: ['EM', 'I'],
    code: ['CODE'],
    link: ['A']
  };

  function updateToolbarState(form) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    var state = { bold: false, italic: false, code: false, link: false };
    var mixed = { bold: false, italic: false, code: false, link: false };
    var sel = window.getSelection && window.getSelection();
    if (sel && sel.rangeCount > 0 && sel.anchorNode && content.contains(sel.anchorNode)) {
      var range = sel.getRangeAt(0);
      if (sel.isCollapsed || range.collapsed) {
        var anchor = sel.anchorNode;
        for (var kind in INLINE_STYLE_TAGS) {
          state[kind] = nodeHasInlineStyle(anchor, content, INLINE_STYLE_TAGS[kind]);
        }
      } else {
        var nodes = selectionTextNodes(content, range);
        if (nodes.length > 0) {
          for (var styleKind in INLINE_STYLE_TAGS) {
            var all = true;
            var any = false;
            for (var i = 0; i < nodes.length; i++) {
              if (nodeHasInlineStyle(nodes[i], content, INLINE_STYLE_TAGS[styleKind])) any = true;
              else all = false;
            }
            state[styleKind] = any && all;
            mixed[styleKind] = any && !all;
          }
        }
      }
    }
    form.querySelectorAll('[data-sel]').forEach(function (btn) {
      var kind = btn.getAttribute('data-sel');
      if (kind === 'bold' || kind === 'italic' || kind === 'code' || kind === 'link') {
        btn.classList.toggle('is-active', !!state[kind]);
        btn.classList.toggle('is-mixed', !!mixed[kind]);
        btn.setAttribute('aria-pressed', state[kind] ? 'true' : (mixed[kind] ? 'mixed' : 'false'));
      }
    });
  }

  function handleMarkdownShortcut(form, content) {
    var sel = window.getSelection && window.getSelection();
    if (!sel || sel.rangeCount === 0 || !sel.isCollapsed) return false;
    var block = getCurrentBlock(content);
    if (!block || block.tagName !== 'P' || !isCaretAtEnd(block)) return false;
    var text = block.textContent || '';
    var kind = '';
    var rest = '';
    if (text.startsWith('## ')) { kind = 'h3'; rest = text.slice(3); }
    else if (text.startsWith('# ')) { kind = 'h2'; rest = text.slice(2); }
    else if (text.startsWith('> ')) { kind = 'quote'; rest = text.slice(2); }
    else if (text.startsWith('- ') || text.startsWith('* ')) { kind = 'ul'; rest = text.slice(2); }
    else if (/^\d+\.\s/.test(text)) { kind = 'ol'; rest = text.replace(/^\d+\.\s/, ''); }
    else if (text === '```') { kind = 'code'; rest = ''; }
    else if (text === '---') { kind = 'hr'; rest = ''; }
    if (!kind) return false;
    if (kind === 'hr') {
      var hr = document.createElement('hr');
      var p = document.createElement('p'); p.innerHTML = '<br>';
      block.parentNode.insertBefore(hr, block);
      block.parentNode.insertBefore(p, hr.nextSibling);
      block.parentNode.removeChild(block);
      placeCaret(p, 0);
    } else if (kind === 'ul' || kind === 'ol') {
      var listEl = document.createElement(kind === 'ul' ? 'ul' : 'ol');
      var li = document.createElement('li');
      if (rest.length > 0) li.textContent = rest; else li.innerHTML = '<br>';
      listEl.appendChild(li);
      block.parentNode.replaceChild(listEl, block);
      placeCaretAtEnd(li);
    } else if (kind === 'code') {
      var pre = document.createElement('pre');
      pre.textContent = rest;
      block.parentNode.replaceChild(pre, block);
      placeCaretAtEnd(pre);
    } else {
      var el = document.createElement(kind === 'h2' ? 'h2' : (kind === 'h3' ? 'h3' : 'blockquote'));
      if (rest.length > 0) el.textContent = rest; else el.innerHTML = '<br>';
      block.parentNode.replaceChild(el, block);
      placeCaretAtEnd(el);
    }
    return true;
  }

  function visibleSlashItems(form) {
    var menu = form && form.querySelector('[data-slash-menu]');
    if (!menu) return [];
    return Array.from(menu.querySelectorAll('.slash-item')).filter(function (el) { return el.style.display !== 'none'; });
  }

  function setSlashActive(form, items, index) {
    items.forEach(function (el, i) { el.classList.toggle('is-active', i === index); });
  }

  function filterSlashMenu(form, query) {
    var menu = form.querySelector('[data-slash-menu]');
    if (!menu) return 0;
    var q = String(query || '').trim().toLowerCase();
    var count = 0;
    menu.querySelectorAll('.slash-item').forEach(function (el) {
      var label = (el.textContent || '').toLowerCase();
      var show = !q || label.indexOf(q) >= 0;
      el.style.display = show ? '' : 'none';
      el.classList.remove('is-active');
      if (show) {
        if (count === 0) el.classList.add('is-active');
        count++;
      }
    });
    return count;
  }

  function openLinkPopover(form) {
    var content = form.querySelector('[data-editor-content]');
    var popover = form.querySelector('[data-link-popover]');
    if (!content || !popover) return;
    saveSelection(form);
    var range = savedRanges.get(form);
    if (range) {
      var rect = range.getBoundingClientRect();
      popover.style.left = Math.max(12, Math.min(rect.left, window.innerWidth - 340)) + 'px';
      popover.style.top = Math.max(12, rect.bottom + 10) + 'px';
    }
    popover.classList.remove('is-hidden');
    hideSelectionToolbar();
    var input = popover.querySelector('[data-link-url]');
    if (input) {
      var sel = window.getSelection();
      var existingHref = '';
      if (range) {
        var node = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentNode;
        var existingAnchor = findAncestorWithin(node, content, ['A']);
        if (existingAnchor) existingHref = existingAnchor.getAttribute('href') || '';
      }
      input.value = existingHref || 'https://';
      input.focus();
      input.select();
    }
  }

  function positionImageToolbar() {
    if (!activeFigure) return;
    var form = activeFigure.closest('form[data-editor-form]');
    var toolbar = form ? form.querySelector('[data-image-toolbar]') : null;
    if (!toolbar) return;
    var rect = activeFigure.getBoundingClientRect();
    var width = toolbar.offsetWidth || 180;
    var left = Math.max(12, Math.min(rect.right - width - 8, window.innerWidth - width - 12));
    var top = Math.max(12, Math.min(rect.top + 8, window.innerHeight - 52));
    toolbar.style.left = left + 'px';
    toolbar.style.top = top + 'px';
  }

  function showImageToolbar(figure) {
    if (!figure) return;
    if (activeFigure && activeFigure !== figure) activeFigure.classList.remove('is-selected');
    activeFigure = figure;
    figure.classList.add('is-selected');
    var toolbar = figure.closest('form')?.querySelector('[data-image-toolbar]');
    if (!toolbar) return;
    toolbar.classList.remove('is-hidden');
    positionImageToolbar();
  }

  function hideImageToolbar() {
    if (activeFigure) activeFigure.classList.remove('is-selected');
    activeFigure = null;
    document.querySelectorAll('[data-image-toolbar]').forEach(function (el) { el.classList.add('is-hidden'); });
  }

  function copyRangeToSelection(range) {
    if (!range) return false;
    var sel = window.getSelection && window.getSelection();
    if (!sel) return false;
    try { sel.removeAllRanges(); sel.addRange(range); return true; } catch (e) { return false; }
  }

  function formatEditor(form, kind) {
    if (!form.querySelector('[data-editor-content]')) return;
    if (kind === 'bold' || kind === 'italic') { toggleInline(form, kind); return; }
    if (kind === 'inline-code') { toggleInline(form, 'code'); return; }
    if (kind === 'ul' || kind === 'ol') {
      var content = form.querySelector('[data-editor-content]');
      content.focus();
      toggleList(form, content, kind === 'ol');
      afterFormat(form);
      return;
    }
    if (kind === 'link') { openLinkPopover(form); return; }
    if (kind === 'hr') { insertDivider(form); return; }
    if (kind in BLOCK_TAGS) { toggleBlock(form, kind); return; }
  }

  function applySlash(form, kind) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    var block = getCurrentBlock(content);
    hideSlashMenu(form);
    if (kind === 'image') {
      if (block && block.tagName === 'P' && block.textContent.trim().startsWith('/')) {
        block.innerHTML = '<br>';
        placeCaret(block, 0);
      }
      replaceFigure = null;
      triggerImagePicker(form);
      return;
    }
    if (kind && kind.indexOf('ext:') === 0) {
      if (typeof insertExtensionBlock === 'function') insertExtensionBlock(form, kind.slice(4), block);
      return;
    }
    if (block && block.tagName === 'P' && block.textContent.trim().startsWith('/')) {
      block.innerHTML = '<br>';
      placeCaret(block, 0);
    }
    formatEditor(form, kind);
  }

