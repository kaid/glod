(function () {
  'use strict';

  var ALLOWED_TAGS = new Set(['p', 'br', 'h2', 'h3', 'blockquote', 'pre', 'code', 'ul', 'ol', 'li', 'strong', 'b', 'em', 'i', 'a', 'hr', 'figure', 'figcaption', 'img']);

  function escapeHtml(s) {
    return String(s).replace(/[&<>"']/g, function (c) {
      return ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c];
    });
  }

  function safeUrl(url) {
    var u = String(url || '').trim();
    return /^(https?:\/\/|mailto:|\/|#)/i.test(u);
  }

  function sanitizeHtml(html) {
    var tpl = document.createElement('template');
    tpl.innerHTML = String(html || '');
    var out = document.createElement('div');

    function cleanChildren(node, target) {
      var child = node.firstChild;
      while (child) {
        var next = child.nextSibling;
        cleanNode(child, target);
        child = next;
      }
    }

    function isBlockTag(tag) {
      return tag === 'p' || tag === 'h2' || tag === 'h3' || tag === 'blockquote' || tag === 'pre' || tag === 'ul' || tag === 'ol' || tag === 'hr' || tag === 'figure';
    }

    function safeImageUrl(url) {
      return /^(\/uploads\/|https?:\/\/)/i.test(String(url || '').trim());
    }

    function appendClean(target, node, tag) {
      if (isBlockTag(tag) && target.nodeType === 1 && target.tagName === 'P' && target.parentNode) {
        target.parentNode.appendChild(node);
        return;
      }
      target.appendChild(node);
    }

    function cleanNode(node, target) {
      if (node.nodeType === 3) {
        target.appendChild(document.createTextNode(node.nodeValue || ''));
        return;
      }
      if (node.nodeType !== 1) return;
      var tag = node.tagName.toLowerCase();
      if (tag === 'b') tag = 'strong';
      if (tag === 'i') tag = 'em';
      if (tag === 'div' || tag === 'section' || tag === 'article') {
        var p = document.createElement('p');
        cleanChildren(node, p);
        appendClean(target, p, 'p');
        return;
      }
      if (!ALLOWED_TAGS.has(tag)) {
        cleanChildren(node, target);
        return;
      }
      if (tag === 'img') {
        var src = node.getAttribute('src') || '';
        if (!safeImageUrl(src)) return;
        var img = document.createElement('img');
        img.setAttribute('src', src.trim());
        img.setAttribute('alt', node.getAttribute('alt') || '');
        appendClean(target, img, 'img');
        return;
      }
      if (tag === 'br' || tag === 'hr') {
        appendClean(target, document.createElement(tag), tag);
        return;
      }
      var el = document.createElement(tag);
      if (tag === 'a') {
        var href = node.getAttribute('href') || '';
        if (safeUrl(href)) {
          el.setAttribute('href', href.trim());
          el.setAttribute('target', '_blank');
          el.setAttribute('rel', 'noopener noreferrer');
        }
      }
      cleanChildren(node, el);
      appendClean(target, el, tag);
    }

    cleanChildren(tpl.content, out);
    return out.innerHTML;
  }

  function makeBlockId() {
    var hex = '';
    try {
      if (window.crypto && window.crypto.getRandomValues) {
        var arr = new Uint8Array(6);
        window.crypto.getRandomValues(arr);
        for (var i = 0; i < arr.length; i++) hex += ('0' + arr[i].toString(16)).slice(-2);
      }
    } catch (e) {}
    if (!hex) hex = Math.floor(Math.random() * 0xffffffff).toString(16) + Date.now().toString(16);
    return 'b' + hex;
  }

  function ensureBlockId(el) {
    var id = el.getAttribute ? (el.getAttribute('data-content-block-id') || '') : '';
    if (!/^[A-Za-z0-9_.-]{1,64}$/.test(id)) {
      id = makeBlockId();
      if (el.setAttribute) el.setAttribute('data-content-block-id', id);
    }
    return id;
  }

  function safeBlockImageUrl(url) {
    return /^(\/uploads\/|https?:\/\/)/i.test(String(url || '').trim());
  }

  function serializeContentBlock(el) {
    var tag = el.tagName ? el.tagName.toLowerCase() : '';
    // Extension content block: keep the original canonical block untouched.
    if (el.hasAttribute && el.hasAttribute('data-content-extension-type')) {
      if (el.__extensionBlock) return JSON.parse(JSON.stringify(el.__extensionBlock));
      return { id: ensureBlockId(el), type: 'extension', block_type: el.getAttribute('data-content-extension-type') || '', data: {} };
    }
    // Extension content module placeholder: preserve the module reference.
    if (el.hasAttribute && (el.hasAttribute('data-content-module-id') || el.hasAttribute('data-content-module-type'))) {
      var moduleId = el.getAttribute('data-content-module-id') || '';
      var moduleType = el.getAttribute('data-content-module-type') || '';
      if (!moduleId && !moduleType) return null;
      return { id: ensureBlockId(el), type: 'module', module_id: moduleId, module_type: moduleType };
    }
    if (tag === 'hr') return { id: ensureBlockId(el), type: 'divider' };
    if (tag === 'figure' || tag === 'img') {
      var img = tag === 'img' ? el : el.querySelector('img');
      if (!img) return null;
      var src = String(img.getAttribute('src') || '').trim();
      if (!safeBlockImageUrl(src)) return null;
      var alt = img.getAttribute('alt') || '';
      var caption = '';
      var cap = tag === 'figure' ? el.querySelector('figcaption') : null;
      if (cap) caption = sanitizeHtml(cap.innerHTML || '');
      return { id: ensureBlockId(el), type: 'image', src: src, alt: alt, caption: caption };
    }
    if (tag === 'ul' || tag === 'ol') {
      var items = [];
      Array.prototype.forEach.call(el.children || [], function (li) {
        if (li.tagName && li.tagName.toLowerCase() === 'li') {
          var item = sanitizeHtml(li.innerHTML || '').trim();
          if (item && item !== '<br>') items.push(item);
        }
      });
      if (!items.length) return null;
      return { id: ensureBlockId(el), type: 'list', ordered: tag === 'ol', items: items };
    }
    if (tag === 'blockquote' || tag === 'pre') {
      var inner = sanitizeHtml(el.innerHTML || '');
      if (!inner.trim()) return null;
      return { id: ensureBlockId(el), type: tag === 'blockquote' ? 'quote' : 'code', html: inner };
    }
    if (tag === 'h2' || tag === 'h3') {
      var hhtml = sanitizeHtml(el.innerHTML || '');
      if (!hhtml.trim()) return null;
      return { id: ensureBlockId(el), type: 'heading', level: tag === 'h2' ? 2 : 3, html: hhtml };
    }
    // p / div / unknown block fallback
    var phtml = sanitizeHtml(el.innerHTML || '');
    var textOnly = String(el.textContent || '').replace(/\u200b/g, '').trim();
    if (!phtml.trim() || (!textOnly && !/<(hr|img|br)/i.test(phtml))) return null;
    if (phtml === '<br>') return null;
    return { id: ensureBlockId(el), type: 'paragraph', html: phtml };
  }

  // Serialize the contenteditable DOM directly into the canonical content model.
  // This is the editor's source of truth on autosave/submit; body HTML is only
  // a derived compatibility cache generated by the server.
  function serializeContent(content) {
    if (content && content.getAttribute && content.getAttribute('data-content-locked') === '1' && content.__lockedDoc) {
      return JSON.parse(JSON.stringify(content.__lockedDoc));
    }
    var blocks = [];
    var inline = '';
    function flushInline() {
      if (!inline) return;
      var html = sanitizeHtml(inline).trim();
      inline = '';
      if (!html || html === '<br>') return;
      blocks.push({ id: makeBlockId(), type: 'paragraph', html: html });
    }
    var child = content.firstChild;
    while (child) {
      var next = child.nextSibling;
      if (child.nodeType === 3) {
        if (String(child.nodeValue || '').trim()) inline += escapeHtml(child.nodeValue);
        child = next;
        continue;
      }
      if (child.nodeType !== 1) { child = next; continue; }
      var tag = child.tagName ? child.tagName.toLowerCase() : '';
      var isBlock = isBlockElement(child, tag);
      if (!isBlock) {
        inline += child.outerHTML || '';
        child = next;
        continue;
      }
      flushInline();
      var block = serializeContentBlock(child);
      if (block) blocks.push(block);
      child = next;
    }
    flushInline();
    return { version: 1, blocks: blocks };
  }

  function isBlockElement(el, tag) {
    if (el.hasAttribute && (el.hasAttribute('data-content-module-id') || el.hasAttribute('data-content-module-type'))) return true;
    return tag === 'p' || tag === 'h2' || tag === 'h3' || tag === 'blockquote' || tag === 'pre' || tag === 'ul' || tag === 'ol' || tag === 'hr' || tag === 'figure' || tag === 'img' || tag === 'div';
  }

  function renderContentDocument(content, doc, previewHtml) {
    var blocks = doc && Array.isArray(doc.blocks) ? doc.blocks : [];
    var locked = !!(doc && doc.locked === true);
    try { delete content.__extensionBlocks; } catch (e) { content.__extensionBlocks = null; }
    if (locked) {
      content.setAttribute('data-content-locked', '1');
      content.setAttribute('contenteditable', 'false');
      content.classList.add('is-readonly');
      content.__lockedDoc = doc;
    } else {
      content.removeAttribute('data-content-locked');
      content.setAttribute('contenteditable', 'true');
      content.classList.remove('is-readonly');
      try { delete content.__lockedDoc; } catch (e) { content.__lockedDoc = null; }
    }
    var frag = document.createDocumentFragment();
    if (locked) {
      var banner = document.createElement('div');
      banner.className = 'editor-readonly-banner';
      banner.setAttribute('contenteditable', 'false');
      banner.setAttribute('data-editor-readonly-banner', '1');
      banner.textContent = 'This content is locked and read-only and cannot be edited here.';
      frag.appendChild(banner);
      if (previewHtml && String(previewHtml).trim()) {
        var preview = document.createElement('div');
        preview.className = 'editor-locked-preview';
        preview.setAttribute('contenteditable', 'false');
        preview.setAttribute('data-editor-locked-preview-view', '1');
        preview.innerHTML = previewHtml;
        frag.appendChild(preview);
        content.innerHTML = '';
        content.appendChild(frag);
        return;
      }
    }
    blocks.forEach(function (b) {
      if (!b || typeof b !== 'object') return;
      var el = null;
      if (b.type === 'paragraph') {
        el = document.createElement('p');
        el.innerHTML = sanitizeHtml(b.html || '') || '<br>';
      } else if (b.type === 'heading') {
        el = document.createElement(b.level === 3 ? 'h3' : 'h2');
        el.innerHTML = sanitizeHtml(b.html || '');
      } else if (b.type === 'quote') {
        el = document.createElement('blockquote');
        el.innerHTML = sanitizeHtml(b.html || '');
      } else if (b.type === 'code') {
        el = document.createElement('pre');
        el.innerHTML = sanitizeHtml(b.html || '');
      } else if (b.type === 'list') {
        el = document.createElement(b.ordered ? 'ol' : 'ul');
        (Array.isArray(b.items) ? b.items : []).forEach(function (item) {
          var li = document.createElement('li');
          li.innerHTML = sanitizeHtml(item || '') || '<br>';
          el.appendChild(li);
        });
      } else if (b.type === 'image') {
        var src = String(b.src || '').trim();
        if (!safeBlockImageUrl(src)) return;
        el = document.createElement('figure');
        var img = document.createElement('img');
        img.setAttribute('src', src);
        img.setAttribute('alt', b.alt || '');
        el.appendChild(img);
        var cap = document.createElement('figcaption');
        cap.innerHTML = sanitizeHtml(b.caption || '');
        el.appendChild(cap);
      } else if (b.type === 'divider') {
        el = document.createElement('hr');
      } else if (b.type === 'module') {
        el = document.createElement('div');
        el.className = 'editor-module-block';
        el.setAttribute('contenteditable', 'false');
        el.setAttribute('data-content-module-id', b.module_id || '');
        el.setAttribute('data-content-module-type', b.module_type || '');
        el.textContent = 'Module: ' + (b.module_type || b.module_id || '');
        el.setAttribute('title', 'Extension module block');
      } else if (b.type === 'extension') {
        el = document.createElement('div');
        el.className = 'editor-extension-block' + (b.read_only ? ' is-readonly' : '');
        el.setAttribute('contenteditable', 'false');
        el.setAttribute('data-content-extension-type', b.block_type || '');
        el.textContent = 'Extension content: ' + (b.block_type || '');
        el.setAttribute('title', 'Extension content block');
        el.__extensionBlock = JSON.parse(JSON.stringify(b));
      }
      if (!el) return;
      if (b.id) el.setAttribute('data-content-block-id', String(b.id));
      frag.appendChild(el);
    });
    content.innerHTML = '';
    content.appendChild(frag);
    if (!content.firstElementChild) content.innerHTML = '<p><br></p>';
  }

  function countWords(text) {
    var words = 0, inWord = false;
    for (var i = 0; i < text.length; i++) {
      var sp = /\s/.test(text[i]);
      if (!sp && !inWord) { words++; inWord = true; }
      else if (sp) inWord = false;
    }
    return words;
  }

  function updateMeta(form) {
    var content = form.querySelector('[data-editor-content]');
    var meta = form.querySelector('[data-word-count]');
    if (!content || !meta) return;
    var text = content.innerText || content.textContent || '';
    var words = countWords(text);
    var mins = Math.max(1, Math.ceil(words / 200));
    meta.textContent = words + ' words · ' + mins + ' min read';
  }

  function isEditorEmpty(content) {
    var text = (content.innerText || content.textContent || '').replace(/\u200b/g, '').trim();
    return text.length === 0 && !content.querySelector('hr, ul li, ol li, [data-content-module-id], [data-content-module-type], img');
  }

  function syncSource(form) {
    var source = form.querySelector('[data-editor-source]');
    var content = form.querySelector('[data-editor-content]');
    var contentJsonField = form.querySelector('[data-editor-content-json]');
    if (!source || !content) return;
    if (content.getAttribute('data-content-locked') === '1') {
      source.value = sanitizeHtml(content.innerHTML);
      if (contentJsonField) contentJsonField.value = JSON.stringify(serializeContent(content));
      updateMeta(form);
      return;
    }
    if (isEditorEmpty(content)) {
      source.value = '';
      if (contentJsonField) contentJsonField.value = JSON.stringify({ version: 1, blocks: [] });
    } else {
      source.value = sanitizeHtml(content.innerHTML);
      if (contentJsonField) contentJsonField.value = JSON.stringify(serializeContent(content));
    }
    updateMeta(form);
  }

  function setStatus(form, text) {
    var status = form.querySelector('[data-save-status]');
    if (status) status.textContent = text;
  }

  function placeCaret(node, offset) {
    var sel = window.getSelection && window.getSelection();
    if (!sel) return;
    var range = document.createRange();
    if (node.nodeType === 3) {
      range.setStart(node, Math.min(offset, node.nodeValue.length));
    } else if (node.childNodes.length > 0) {
      var target = node.childNodes[0];
      if (target.nodeType === 3) range.setStart(target, Math.min(offset, target.nodeValue.length));
      else range.setStart(node, 0);
    } else {
      range.selectNodeContents(node);
      range.collapse(true);
    }
    range.collapse(true);
    sel.removeAllRanges();
    sel.addRange(range);
  }

  function getCurrentBlock(content) {
    var sel = window.getSelection && window.getSelection();
    if (!sel || sel.rangeCount === 0) return null;
    var node = sel.anchorNode;
    if (!node) return null;
    if (node === content) {
      var i = sel.anchorOffset;
      return content.children[i] || content.firstElementChild;
    }
    while (node && node !== content) {
      if (node.nodeType === 1 && node.tagName === 'LI') return node;
      if (node.parentNode === content) return node.nodeType === 1 ? node : content.firstElementChild;
      node = node.parentNode;
    }
    return content.firstElementChild;
  }

  function placeCaretAtEnd(node) {
    var sel = window.getSelection && window.getSelection();
    if (!sel) return;
    var range = document.createRange();
    range.selectNodeContents(node);
    range.collapse(false);
    sel.removeAllRanges();
    sel.addRange(range);
  }

  function findAncestorWithin(node, content, tags) {
    var n = node;
    while (n && n !== content) {
      if (n.nodeType === 1 && tags.indexOf(n.tagName) >= 0) return n;
      n = n.parentNode;
    }
    return null;
  }

  function unwrapNode(el) {
    var parent = el && el.parentNode;
    if (!parent) return null;
    while (el.firstChild) parent.insertBefore(el.firstChild, el);
    parent.removeChild(el);
    if (parent.normalize) parent.normalize();
    return parent;
  }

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
    if (!content || !content.contains(sel.anchorNode) || sel.isCollapsed) return null;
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

  function showImageToolbar(figure) {
    if (!figure) return;
    if (activeFigure && activeFigure !== figure) activeFigure.classList.remove('is-selected');
    activeFigure = figure;
    figure.classList.add('is-selected');
    var toolbar = figure.closest('form')?.querySelector('[data-image-toolbar]');
    if (!toolbar) return;
    toolbar.classList.remove('is-hidden');
    var rect = figure.getBoundingClientRect();
    var left = Math.max(12, Math.min(rect.right - 190, window.innerWidth - toolbar.offsetWidth - 12));
    var top = Math.max(12, Math.min(rect.top + 10, window.innerHeight - 60));
    toolbar.style.left = left + 'px';
    toolbar.style.top = top + 'px';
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
    if (block && block.tagName === 'P' && block.textContent.trim().startsWith('/')) {
      block.innerHTML = '<br>';
      placeCaret(block, 0);
    }
    hideSlashMenu(form);
    if (kind === 'image') {
      replaceFigure = null;
      triggerImagePicker(form);
      return;
    }
    formatEditor(form, kind);
  }

  var saveTimers = new WeakMap();
  var saving = new WeakMap();

  function autosaveEnabled(form) {
    return !(form && form.getAttribute('data-editor-autosave') === 'off');
  }

  function scheduleAutosave(form) {
    if (!autosaveEnabled(form)) return;
    var prev = saveTimers.get(form);
    if (prev) clearTimeout(prev);
    var timer = setTimeout(function () { autosave(form); }, 1400);
    saveTimers.set(form, timer);
  }

  async function autosave(form) {
    if (!autosaveEnabled(form)) return;
    if (saving.get(form)) return;
    var idField = form.querySelector('input[name="id"]');
    var titleField = form.querySelector('input[name="title"]');
    var source = form.querySelector('[data-editor-source]');
    if (!idField || !titleField || !source) return;
    syncSource(form);
    if (!titleField.value.trim() && !source.value && !idField.value) return;
    saving.set(form, true);
    setStatus(form, 'Saving…');
    try {
      var params = new URLSearchParams();
      params.set('id', idField.value || '');
      params.set('tab_id', window.__huginnPresenceTabId || '');
      params.set('title', titleField.value || '');
      var subtitleField = form.querySelector('input[name="subtitle"]');
      params.set('subtitle', subtitleField ? (subtitleField.value || '') : '');
      var tagsField = form.querySelector('input[name="tags"]');
      params.set('tags', tagsField ? (tagsField.value || '') : '');
      params.set('body', source.value || '');
      var contentJsonField = form.querySelector('[data-editor-content-json]');
      if (contentJsonField) params.set('content_json', contentJsonField.value || '');
      var coverField = form.querySelector('[data-cover-value]');
      params.set('cover_image', coverField ? (coverField.value || '') : '');
      var resp = await fetch('/api/autosave', {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: params.toString(),
      });
      var data = await resp.json();
      if (resp.status === 409 && data && data.conflict) {
        setStatus(form, (data && data.error) || 'Another editor is editing this story.');
        form.setAttribute('data-save-conflict', '1');
        document.dispatchEvent(new CustomEvent('huginn:presence-conflict'));
        return;
      }
      if (!resp.ok || !data || !data.ok) {
        setStatus(form, (data && data.error) || 'Could not save');
        return;
      }
      form.removeAttribute('data-save-conflict');
      if (data.id && !idField.value) {
        idField.value = String(data.id);
        form.setAttribute('action', '/workspace/write?id=' + encodeURIComponent(data.id));
        if (window.history && history.replaceState) {
          history.replaceState({}, '', '/workspace/write?id=' + encodeURIComponent(data.id));
        }
      }
      if (data.id) {
        form.querySelectorAll('[data-editor-story-link]').forEach(function (el) { el.classList.remove('is-hidden'); });
        var sid = encodeURIComponent(data.id);
        var histLink = form.querySelector('[data-editor-history]');
        if (histLink) histLink.setAttribute('href', '/workspace/story/' + sid + '/revisions');
        var notesLink = form.querySelector('[data-editor-notes]');
        if (notesLink) notesLink.setAttribute('href', '/workspace/story/' + sid + '/notes');
        var teamLink = form.querySelector('[data-editor-team]');
        if (teamLink) teamLink.setAttribute('href', '/workspace/story/' + sid + '/team');
      }
      var now = new Date();
      var hh = String(now.getHours()).padStart(2, '0');
      var mm = String(now.getMinutes()).padStart(2, '0');
      setStatus(form, 'Saved ' + hh + ':' + mm);
    } catch (err) {
      setStatus(form, 'Offline? save failed');
    } finally {
      saving.set(form, false);
    }
  }

  var execCommandConfigured = false;

  function ensureEditors() {
    document.querySelectorAll('form[data-editor-form]').forEach(function (form) {
      var source = form.querySelector('[data-editor-source]');
      var content = form.querySelector('[data-editor-content]');
      var contentJsonField = form.querySelector('[data-editor-content-json]');
      if (!source || !content) return;
      if (content.getAttribute('data-editor-ready') === '1') return;
      if (!execCommandConfigured) {
        try { document.execCommand('defaultParagraphSeparator', false, 'p'); } catch (e) {}
        execCommandConfigured = true;
      }
      var loadedDoc = false;
      if (contentJsonField && contentJsonField.value && contentJsonField.value.trim()) {
        try {
          var parsed = JSON.parse(contentJsonField.value);
          if (parsed && Array.isArray(parsed.blocks)) {
            var previewField = form.querySelector('[data-editor-locked-preview]');
            renderContentDocument(content, parsed, previewField ? previewField.value : '');
            loadedDoc = true;
          }
        } catch (e) {}
      }
      if (!loadedDoc) {
        var initial = source.value || '';
        var cleaned = sanitizeHtml(initial);
        content.innerHTML = cleaned && cleaned.replace(/<[^>]*>/g, '').trim() !== '' || /<(hr|ul|ol|blockquote|pre)/i.test(cleaned) ? cleaned : '<p><br></p>';
        if (!content.firstElementChild) content.innerHTML = '<p><br></p>';
      }
      content.setAttribute('data-editor-ready', '1');
      renderCoverPreview(form);
      updateMeta(form);
      updateToolbarState(form);
      initHistory(form, content);
      ensureDragHandle(form);
    });
  }

  document.addEventListener('mousedown', function (ev) {
    var tool = ev.target && ev.target.closest ? ev.target.closest('[data-md], [data-slash], [data-sel]') : null;
    if (tool) ev.preventDefault();
  });

  document.addEventListener('click', function (ev) {
    var undoBtn = ev.target && ev.target.closest ? ev.target.closest('[data-editor-undo]') : null;
    if (undoBtn) {
      ev.preventDefault();
      var uform = undoBtn.closest('form[data-editor-form]');
      if (uform) applyHistory(uform, -1);
      return;
    }
    var redoBtn = ev.target && ev.target.closest ? ev.target.closest('[data-editor-redo]') : null;
    if (redoBtn) {
      ev.preventDefault();
      var rdoForm = redoBtn.closest('form[data-editor-form]');
      if (rdoForm) applyHistory(rdoForm, 1);
      return;
    }
    var slashBtn = ev.target && ev.target.closest ? ev.target.closest('[data-slash]') : null;
    if (slashBtn) {
      ev.preventDefault();
      var sform = slashBtn.closest('form[data-editor-form]');
      if (sform) applySlash(sform, slashBtn.getAttribute('data-slash'));
      return;
    }
    var coverBtn = ev.target && ev.target.closest ? ev.target.closest('[data-cover-trigger]') : null;
    if (coverBtn) {
      ev.preventDefault();
      var cform = coverBtn.closest('form[data-editor-form]');
      var cin = cform && cform.querySelector('[data-cover-input]');
      if (cin) cin.click();
      return;
    }
    var coverRemove = ev.target && ev.target.closest ? ev.target.closest('[data-cover-remove]') : null;
    if (coverRemove) {
      ev.preventDefault();
      var rform = coverRemove.closest('form[data-editor-form]');
      if (rform) {
        var val = rform.querySelector('[data-cover-value]');
        if (val) val.value = '';
        renderCoverPreview(rform);
        setStatus(rform, 'Unsaved changes');
        scheduleAutosave(rform);
      }
      return;
    }
    var selBtn = ev.target && ev.target.closest ? ev.target.closest('[data-sel]') : null;
    if (selBtn) {
      ev.preventDefault();
      var sfm = selBtn.closest('form[data-editor-form]');
      if (!sfm) return;
      var skind = selBtn.getAttribute('data-sel');
      if (skind === 'code') toggleInline(sfm, 'code');
      else if (skind === 'link') openLinkPopover(sfm);
      else formatEditor(sfm, skind);
      return;
    }
    var linkApply = ev.target && ev.target.closest ? ev.target.closest('[data-link-apply]') : null;
    if (linkApply) {
      ev.preventDefault();
      var lform = linkApply.closest('form[data-editor-form]');
      if (!lform) return;
      var linkPop = lform.querySelector('[data-link-popover]');
      var urlInput = linkPop && linkPop.querySelector('[data-link-url]');
      var url = urlInput ? urlInput.value.trim() : '';
      if (!safeUrl(url)) return;
      var lcontent = lform.querySelector('[data-editor-content]');
      restoreSelection(lform, lcontent);
      var ls = window.getSelection();
      if (ls && ls.rangeCount && !ls.isCollapsed) {
        var firstRange = ls.getRangeAt(0);
        var sn = firstRange.startContainer.nodeType === 1 ? firstRange.startContainer : firstRange.startContainer.parentNode;
        var en = firstRange.endContainer.nodeType === 1 ? firstRange.endContainer : firstRange.endContainer.parentNode;
        var sa = findAncestorWithin(sn, lcontent, ['A']);
        var ea = findAncestorWithin(en, lcontent, ['A']);
        if (sa && ea && sa === ea) {
          sa.setAttribute('href', url);
          sa.setAttribute('target', '_blank');
          sa.setAttribute('rel', 'noopener noreferrer');
        } else {
          document.execCommand('createLink', false, url);
          var range = ls.getRangeAt(0);
          var anchor = range.startContainer;
          while (anchor && anchor !== lcontent && !(anchor.nodeType === 1 && anchor.tagName === 'A')) anchor = anchor.parentNode;
          if (anchor && anchor.tagName === 'A') {
            anchor.setAttribute('href', url);
            anchor.setAttribute('target', '_blank');
            anchor.setAttribute('rel', 'noopener noreferrer');
          }
        }
      } else {
        document.execCommand('insertHTML', false, '<a href="' + escapeHtml(url) + '" target="_blank" rel="noopener noreferrer">' + escapeHtml(url) + '</a>');
      }
      closeLinkPopover(lform);
      syncSource(lform);
      setStatus(lform, 'Unsaved changes');
      pushHistory(lform);
      scheduleAutosave(lform);
      return;
    }
    var linkRemove = ev.target && ev.target.closest ? ev.target.closest('[data-link-remove]') : null;
    if (linkRemove) {
      ev.preventDefault();
      var rmform = linkRemove.closest('form[data-editor-form]');
      if (!rmform) return;
      var rcontent = rmform.querySelector('[data-editor-content]');
      restoreSelection(rmform, rcontent);
      var rs = window.getSelection();
      if (rs && rs.rangeCount) {
        var rrange = rs.getRangeAt(0);
        var anchors = [];
        if (rrange.collapsed) {
          var rnode = rrange.startContainer.nodeType === 1 ? rrange.startContainer : rrange.startContainer.parentNode;
          var rn = findAncestorWithin(rnode, rcontent, ['A']);
          if (rn) anchors.push(rn);
        } else {
          var allAnchors = rcontent.querySelectorAll('a');
          for (var ai = 0; ai < allAnchors.length; ai++) {
            try { if (rrange.intersectsNode(allAnchors[ai])) anchors.push(allAnchors[ai]); } catch (e) {}
          }
        }
        if (anchors.length > 0) {
          for (var aj = anchors.length - 1; aj >= 0; aj--) {
            if (anchors[aj].parentNode) unwrapNode(anchors[aj]);
          }
        } else {
          document.execCommand('unlink', false, null);
        }
      }
      closeLinkPopover(rmform);
      syncSource(rmform);
      setStatus(rmform, 'Unsaved changes');
      pushHistory(rmform);
      scheduleAutosave(rmform);
      return;
    }
    var imgAction = ev.target && ev.target.closest ? ev.target.closest('[data-img-action]') : null;
    if (imgAction) {
      ev.preventDefault();
      if (!activeFigure) return;
      var action = imgAction.getAttribute('data-img-action');
      var iform = imgAction.closest('form[data-editor-form]');
      var img = activeFigure.querySelector('img');
      if (action === 'alt' && img) {
        var nextAlt = window.prompt('Image alt text', img.getAttribute('alt') || '');
        if (nextAlt !== null) {
          img.setAttribute('alt', nextAlt);
          if (iform) { syncSource(iform); setStatus(iform, 'Unsaved changes'); pushHistory(iform); scheduleAutosave(iform); }
        }
      } else if (action === 'replace' && iform) {
        replaceFigure = activeFigure;
        var rin = iform.querySelector('[data-image-input]');
        if (rin) rin.click();
      } else if (action === 'remove') {
        var rfig = activeFigure;
        rfig.parentNode.removeChild(rfig);
        hideImageToolbar();
        if (iform) { syncSource(iform); setStatus(iform, 'Unsaved changes'); pushHistory(iform); scheduleAutosave(iform); }
      }
      return;
    }
    var clickedImg = ev.target && ev.target.tagName === 'IMG' && ev.target.closest ? ev.target.closest('[data-editor-content]') : null;
    if (clickedImg) {
      ev.preventDefault();
      var fig = ev.target.closest('figure');
      if (fig) showImageToolbar(fig);
      return;
    }
    var tool = ev.target && ev.target.closest ? ev.target.closest('[data-md]') : null;
    if (!tool) return;
    var form = tool.closest('form[data-editor-form]');
    if (!form) return;
    ev.preventDefault();
    var kind = tool.getAttribute('data-md');
    if (kind === 'image') {
      triggerImagePicker(form);
    } else if (kind === 'link') {
      openLinkPopover(form);
    } else {
      formatEditor(form, kind);
    }
  });

  document.addEventListener('keydown', function (ev) {
    var content = ev.target && ev.target.closest ? ev.target.closest('[data-editor-content]') : null;
    if (!content) return;
    var form = content.closest('form[data-editor-form]');
    if (!form) return;
    // Slash menu keyboard navigation.
    var slashMenu = form.querySelector('[data-slash-menu]');
    if (slashMenu && !slashMenu.classList.contains('is-hidden')) {
      var items = visibleSlashItems(form);
      var activeIdx = items.findIndex(function (el) { return el.classList.contains('is-active'); });
      if (ev.key === 'ArrowDown') {
        ev.preventDefault(); if (items.length) setSlashActive(form, items, (activeIdx + 1) % items.length); return;
      }
      if (ev.key === 'ArrowUp') {
        ev.preventDefault(); if (items.length) setSlashActive(form, items, (activeIdx - 1 + items.length) % items.length); return;
      }
      if (ev.key === 'Enter' || ev.key === 'Tab') {
        ev.preventDefault();
        var chosen = items[activeIdx >= 0 ? activeIdx : 0];
        if (chosen) applySlash(form, chosen.getAttribute('data-slash'));
        return;
      }
    }
    if (ev.key === 'Escape') {
      hideSlashMenu(form);
      closeLinkPopover(form);
      hideImageToolbar();
      return;
    }
    if (ev.altKey && !ev.metaKey && !ev.ctrlKey && (ev.key === 'ArrowUp' || ev.key === 'ArrowDown')) {
      if (moveBlockByKeyboard(form, ev.key === 'ArrowUp' ? -1 : 1)) {
        ev.preventDefault();
        return;
      }
    }
    if ((ev.metaKey || ev.ctrlKey) && !ev.altKey && (ev.key === 'z' || ev.key === 'Z')) {
      ev.preventDefault();
      applyHistory(form, ev.shiftKey ? 1 : -1);
      return;
    }
    if ((ev.metaKey || ev.ctrlKey) && !ev.altKey && (ev.key === 'y' || ev.key === 'Y')) {
      ev.preventDefault();
      applyHistory(form, 1);
      return;
    }
    if ((ev.metaKey || ev.ctrlKey) && !ev.altKey && (ev.key === 'k' || ev.key === 'K')) {
      ev.preventDefault();
      openLinkPopover(form);
      return;
    }
    if ((ev.metaKey || ev.ctrlKey) && ev.altKey && !ev.shiftKey) {
      if (ev.key === '2') { ev.preventDefault(); formatEditor(form, 'h2'); return; }
      if (ev.key === '3') { ev.preventDefault(); formatEditor(form, 'h3'); return; }
      if (ev.key === '0') { ev.preventDefault(); formatEditor(form, 'p'); return; }
    }
    if ((ev.metaKey || ev.ctrlKey) && ev.shiftKey && !ev.altKey) {
      var digit = ev.code === 'Digit7' || ev.key === '7' || ev.key === '&' ? 7 : (ev.code === 'Digit8' || ev.key === '8' || ev.key === '*' ? 8 : 0);
      if (digit === 7) { ev.preventDefault(); formatEditor(form, 'ul'); return; }
      if (digit === 8) { ev.preventDefault(); formatEditor(form, 'ol'); return; }
    }
    if (ev.key === 'Enter' && !ev.shiftKey && ev.target && ev.target.closest && ev.target.closest('figcaption')) {
      var cap = ev.target.closest('figcaption');
      var capFig = cap.closest('figure');
      if (capFig && capFig.parentNode) {
        ev.preventDefault();
        var capP = document.createElement('p'); capP.innerHTML = '<br>';
        capFig.parentNode.insertBefore(capP, capFig.nextSibling);
        placeCaret(capP, 0);
        syncSource(form); setStatus(form, 'Unsaved changes'); pushHistory(form); scheduleAutosave(form);
        return;
      }
    }
    if ((ev.metaKey || ev.ctrlKey) && !ev.altKey && (ev.key === 'b' || ev.key === 'B')) {
      ev.preventDefault();
      formatEditor(form, 'bold');
      return;
    }
    if ((ev.metaKey || ev.ctrlKey) && !ev.altKey && (ev.key === 'i' || ev.key === 'I')) {
      ev.preventDefault();
      formatEditor(form, 'italic');
      return;
    }
    if (ev.key === 'Enter' && !ev.shiftKey) {
      var block = getCurrentBlock(content);
      if (block && /^(P|H2|H3|BLOCKQUOTE|PRE)$/.test(block.tagName)) {
        ev.preventDefault();
        var sel = window.getSelection();
        var nextP = document.createElement('p');
        if (sel && sel.rangeCount > 0) {
          var active = sel.getRangeAt(0);
          if (!active.collapsed) {
            active.deleteContents();
            active.collapse(true);
            sel.removeAllRanges();
            sel.addRange(active);
          }
        }
        if (sel && sel.rangeCount > 0 && block.tagName !== 'P') {
          // Exit structural blocks into a paragraph, keeping any text after caret.
          var range = sel.getRangeAt(0);
          var after = document.createRange();
          try {
            after.setStart(range.endContainer, range.endOffset);
            after.setEnd(block, block.childNodes.length);
            var trailing = after.extractContents();
            if (trailing.textContent.trim().length > 0 || trailing.querySelector && trailing.querySelector('*')) {
              nextP.appendChild(trailing);
            }
          } catch (e) {}
          if (!nextP.firstChild) nextP.innerHTML = '<br>';
          block.parentNode.insertBefore(nextP, block.nextSibling);
          placeCaret(nextP, 0);
        } else if (block.tagName === 'P') {
          var r2 = sel && sel.rangeCount > 0 ? sel.getRangeAt(0) : null;
          if (r2) {
            var aft = document.createRange();
            try {
              aft.setStart(r2.endContainer, r2.endOffset);
              aft.setEnd(block, block.childNodes.length);
              var trail = aft.extractContents();
              if (trail.textContent.trim().length > 0 || trail.querySelector && trail.querySelector('*')) {
                nextP.appendChild(trail);
              }
            } catch (e) {}
          }
          if (!nextP.firstChild) nextP.innerHTML = '<br>';
          block.parentNode.insertBefore(nextP, block.nextSibling);
          placeCaret(nextP, 0);
          if (block.textContent.trim() === '' && !block.querySelector('*')) {
            // keep an empty paragraph so caret has a line to return to
            block.innerHTML = '<br>';
          }
        } else {
          nextP.innerHTML = '<br>';
          block.parentNode.insertBefore(nextP, block.nextSibling);
          placeCaret(nextP, 0);
        }
        syncSource(form);
        setStatus(form, 'Unsaved changes');
        pushHistory(form);
        scheduleAutosave(form);
      }
    }
  });

  document.addEventListener('input', function (ev) {
    var target = ev.target;
    var form = target && target.closest ? target.closest('form[data-editor-form]') : null;
    if (!form) return;
    if (target.matches('[data-editor-content]')) {
      var content = target;
      if (handleMarkdownShortcut(form, content)) {
        hideSlashMenu(form);
        syncSource(form);
        updateToolbarState(form);
        setStatus(form, 'Unsaved changes');
        pushHistory(form);
        scheduleAutosave(form);
        return;
      }
      var block = getCurrentBlock(content);
      if (block && block.tagName === 'P' && isCaretAtEnd(block) && block.textContent.trim().startsWith('/')) {
        showSlashMenu(form, content);
      } else {
        hideSlashMenu(form);
      }
      updateToolbarState(form);
      syncSource(form);
      setStatus(form, 'Unsaved changes');
      scheduleHistory(form);
      scheduleAutosave(form);
    } else if (target.matches('input[name="slug"]')) {
      var slugPreview = form.querySelector('[data-slug-preview]');
      if (slugPreview) {
        var preview = String(target.value || '').toLowerCase().trim().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 80);
        slugPreview.textContent = preview || 'slug';
      }
      syncSource(form);
      setStatus(form, 'Unsaved changes');
    } else if (target.matches('input[name="title"], input[name="subtitle"], input[name="tags"], input[name="excerpt"]')) {
      syncSource(form);
      setStatus(form, 'Unsaved changes');
      scheduleAutosave(form);
    }
  });

  document.addEventListener('change', async function (ev) {
    var target = ev.target;
    if (!target || !target.closest) return;
    var form = target.closest('form[data-editor-form]');
    if (!form) return;
    if (target.matches('[data-image-input]')) {
      var file = target.files && target.files[0];
      target.value = '';
      if (!file) return;
      var replacing = replaceFigure;
      replaceFigure = null;
      try {
        setStatus(form, 'Uploading image…');
        var url = await uploadImageFile(file);
        if (replacing && replacing.parentNode) {
          var rimg = replacing.querySelector('img');
          if (rimg) { rimg.setAttribute('src', url); rimg.setAttribute('alt', file.name.replace(/\.[^.]+$/, '')); }
          hideImageToolbar();
          syncSource(form);
          setStatus(form, 'Unsaved changes');
          scheduleAutosave(form);
        } else {
          insertFigure(form, url, file.name.replace(/\.[^.]+$/, ''));
        }
      } catch (err) {
        setStatus(form, (err && err.message) || 'Image upload failed');
      }
      return;
    }
    if (target.matches('[data-cover-input]')) {
      var cfile = target.files && target.files[0];
      target.value = '';
      if (!cfile) return;
      try {
        setStatus(form, 'Uploading cover…');
        var curl = await uploadImageFile(cfile);
        var hidden = form.querySelector('[data-cover-value]');
        if (hidden) hidden.value = curl;
        renderCoverPreview(form);
        setStatus(form, 'Unsaved changes');
        scheduleAutosave(form);
      } catch (err) {
        setStatus(form, (err && err.message) || 'Cover upload failed');
      }
    }
  });

  document.addEventListener('selectionchange', function () {
    var sel = window.getSelection && window.getSelection();
    if (!sel || !sel.anchorNode) { hideSelectionToolbar(); return; }
    var el = sel.anchorNode.nodeType === 1 ? sel.anchorNode : sel.anchorNode.parentElement;
    var form = el && el.closest ? el.closest('form[data-editor-form]') : null;
    if (!form) { hideSelectionToolbar(); return; }
    updateToolbarState(form);
    if (sel.isCollapsed) { hideSelectionToolbar(); return; }
    positionSelectionToolbar(form);
  });

  document.addEventListener('mouseup', function () {
    setTimeout(function () {
      document.querySelectorAll('form[data-editor-form]').forEach(function (form) {
        updateToolbarState(form);
        if (form.querySelector('[data-link-popover]:not(.is-hidden)')) return;
        positionSelectionToolbar(form);
      });
    }, 0);
  });

  document.addEventListener('scroll', hideSelectionToolbar, true);

  document.addEventListener('paste', function (ev) {
    var content = ev.target && ev.target.closest ? ev.target.closest('[data-editor-content]') : null;
    if (!content || !ev.clipboardData) return;
    var form = content.closest('form[data-editor-form]');
    var files = ev.clipboardData.files ? Array.from(ev.clipboardData.files) : [];
    var imageFile = files.find(function (f) { return /^image\//i.test(f.type || ''); });
    if (imageFile && form) {
      ev.preventDefault();
      saveSelection(form);
      uploadImageFile(imageFile).then(function (url) {
        insertFigure(form, url, imageFile.name.replace(/\.[^.]+$/, ''));
      }).catch(function (err) { setStatus(form, (err && err.message) || 'Image upload failed'); });
      return;
    }
    ev.preventDefault();
    var html = ev.clipboardData.getData('text/html');
    var text = ev.clipboardData.getData('text/plain');
    var cleaned = html ? sanitizeHtml(html) : '';
    if (!cleaned || !cleaned.replace(/<[^>]*>/g, '').trim()) {
      cleaned = text.split(/\n{2,}/).map(function (para) {
        return '<p>' + escapeHtml(para).replace(/\n/g, '<br>') + '</p>';
      }).join('');
    }
    try { document.execCommand('insertHTML', false, cleaned); } catch (e) {}
    if (form) {
      syncSource(form);
      setStatus(form, 'Unsaved changes');
      pushHistory(form);
      scheduleAutosave(form);
    }
  }, true);

  document.addEventListener('dragover', function (ev) {
    var content = ev.target && ev.target.closest ? ev.target.closest('[data-editor-content]') : null;
    if (!content) return;
    if (ev.dataTransfer && Array.from(ev.dataTransfer.types || []).includes('Files')) ev.preventDefault();
  });

  document.addEventListener('drop', function (ev) {
    var content = ev.target && ev.target.closest ? ev.target.closest('[data-editor-content]') : null;
    if (!content || !ev.dataTransfer) return;
    var files = Array.from(ev.dataTransfer.files || []).filter(function (f) { return /^image\//i.test(f.type || ''); });
    if (files.length === 0) return;
    ev.preventDefault();
    var form = content.closest('form[data-editor-form]');
    if (!form) return;
    try {
      if (document.caretRangeFromPoint) {
        var r = document.caretRangeFromPoint(ev.clientX, ev.clientY);
        if (r) { var sel = window.getSelection(); sel.removeAllRanges(); sel.addRange(r); saveSelection(form); }
      }
    } catch (e) {}
    uploadImageFile(files[0]).then(function (url) {
      insertFigure(form, url, files[0].name.replace(/\.[^.]+$/, ''));
    }).catch(function (err) { setStatus(form, (err && err.message) || 'Image upload failed'); });
  });

  document.addEventListener('submit', function (ev) {
    var form = ev.target && ev.target.closest ? ev.target.closest('form[data-editor-form]') : null;
    if (form) syncSource(form);
  }, true);

  document.addEventListener('click', function (ev) {
    if (!(ev.target && ev.target.closest && ev.target.closest('[data-editor-content], [data-slash-menu]'))) {
      document.querySelectorAll('form[data-editor-form]').forEach(hideSlashMenu);
    }
    if (!(ev.target && ev.target.closest && ev.target.closest('[data-image-toolbar], figure, [data-editor-content]'))) {
      hideImageToolbar();
    }
  });

  function handleNearPointer(ev, form) {
    var h = form && dragHandles.get(form);
    if (!h || h.style.display === 'none') return false;
    var r = h.getBoundingClientRect();
    return ev.clientX >= r.left - 16 && ev.clientX <= r.right + 36 && ev.clientY >= r.top - 20 && ev.clientY <= r.bottom + 80;
  }

  document.addEventListener('mousemove', function (ev) {
    if (dragBlock) { onDragMove(ev); return; }
    var target = ev.target;
    if (!target || !target.closest) return;
    if (target.closest('[data-drag-handle]')) return;
    var content = target.closest('[data-editor-content]');
    if (!content) {
      var nearHandle = false;
      document.querySelectorAll('form[data-editor-form]').forEach(function (f) {
        if (!nearHandle && handleNearPointer(ev, f)) nearHandle = true;
      });
      if (nearHandle) return;
      document.querySelectorAll('[data-drag-handle]').forEach(function (h) { h.style.display = 'none'; });
      return;
    }
    var form = content.closest('form[data-editor-form]');
    if (!form) return;
    var handle = dragHandles.get(form);
    if (!handle) return;
    var block = target;
    while (block && block.parentNode !== content) block = block.parentNode;
    if (!block || block === content || block.nodeType !== 1) {
      if (!handleNearPointer(ev, form)) handle.style.display = 'none';
      return;
    }
    dragHandleEl = handle;
    var kids = Array.from(content.children);
    handle.setAttribute('data-block-index', String(kids.indexOf(block)));
    var rect = block.getBoundingClientRect();
    handle.style.display = 'flex';
    var minLeft = 8;
    var host = form.closest('.admin-content');
    if (host) minLeft = Math.max(minLeft, host.getBoundingClientRect().left + 8);
    handle.style.left = Math.max(minLeft, rect.left - 28) + 'px';
    var cs = window.getComputedStyle ? window.getComputedStyle(block) : null;
    var lineH = cs ? parseFloat(cs.lineHeight) : 0;
    if (!lineH || isNaN(lineH)) lineH = cs ? parseFloat(cs.fontSize) * 1.5 : 24;
    handle.style.top = (rect.top + Math.max(0, (lineH - 28) / 2)) + 'px';
  });

  document.addEventListener('mouseup', function (ev) {
    if (dragBlock) onDragEnd(ev);
  });

  document.addEventListener('mousedown', function (ev) {
    if (ev.target && ev.target.closest && ev.target.closest('[data-drag-handle]')) return;
    // Drag state is only started from the handle; other clicks leave it alone.
  });

  document.addEventListener('submit', function (ev) {
    var form = ev.target && ev.target.closest ? ev.target.closest('form[data-editor-form]') : null;
    if (form) syncSource(form);
  }, true);

  ensureEditors();
  setInterval(function () {
    ensureEditors();
    document.querySelectorAll('form[data-editor-form]').forEach(function (form) {
      var c = form.querySelector('[data-editor-content]');
      if (c && c.getAttribute('data-editor-ready') === '1') updateMeta(form);
    });
  }, 450);
  document.addEventListener('huginn:presence-takeover', function () {
    document.querySelectorAll('form[data-editor-form][data-save-conflict="1"]').forEach(function (form) {
      form.removeAttribute('data-save-conflict');
      setTimeout(function () { autosave(form); }, 0);
    });
  });
})();
