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
    return text.length === 0 && !content.querySelector('hr, ul li, ol li');
  }

  function syncSource(form) {
    var source = form.querySelector('[data-editor-source]');
    var content = form.querySelector('[data-editor-content]');
    if (!source || !content) return;
    if (isEditorEmpty(content)) {
      source.value = '';
    } else {
      source.value = sanitizeHtml(content.innerHTML);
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

  function toggleList(form, content, ordered) {
    var block = getCurrentBlock(content);
    if (!block) return;
    var li = block.tagName === 'LI' ? block : null;
    var list = li ? li.parentElement : null;
    if (list && (list.tagName === 'UL' || list.tagName === 'OL')) {
      var want = ordered ? 'OL' : 'UL';
      if (list.tagName === want) {
        var p = document.createElement('p');
        p.innerHTML = li.innerHTML || '<br>';
        list.parentNode.insertBefore(p, list);
        li.remove();
        if (!list.querySelector('li')) list.remove();
        placeCaretAtEnd(p);
      } else {
        var nextList = document.createElement(want);
        while (list.firstChild) nextList.appendChild(list.firstChild);
        list.parentNode.replaceChild(nextList, list);
        var current = nextList.querySelector('li');
        if (current) placeCaretAtEnd(current);
      }
      return;
    }
    var target = block;
    if (target.tagName === 'UL' || target.tagName === 'OL') target = target.querySelector('li') || target;
    var listEl = document.createElement(ordered ? 'ol' : 'ul');
    var item = document.createElement('li');
    item.innerHTML = target.innerHTML || '<br>';
    listEl.appendChild(item);
    target.parentNode.replaceChild(listEl, target);
    placeCaretAtEnd(item);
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
    menu.classList.remove('is-hidden');
    try {
      var sel = window.getSelection();
      var range = sel.getRangeAt(0).cloneRange();
      range.collapse(true);
      var rect = range.getBoundingClientRect();
      menu.style.left = Math.max(16, Math.min(rect.left, window.innerWidth - 240)) + 'px';
      menu.style.top = Math.min(rect.bottom + 8, window.innerHeight - 280) + 'px';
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
        var node = range.startContainer;
        while (node && node !== content) {
          if (node.nodeType === 1 && node.tagName === 'A') { existingHref = node.getAttribute('href') || ''; break; }
          node = node.parentNode;
        }
      }
      input.value = existingHref || 'https://';
      input.focus();
      input.select();
    }
  }

  function closeLinkPopover(form) {
    var popover = form && form.querySelector('[data-link-popover]');
    if (popover) popover.classList.add('is-hidden');
  }

  function wrapInlineCode(form) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    var sel = window.getSelection && window.getSelection();
    if (!sel || sel.rangeCount === 0 || sel.isCollapsed) return;
    var text = sel.toString();
    var range = sel.getRangeAt(0);
    try {
      var codeEl = document.createElement('code');
      codeEl.textContent = text;
      range.deleteContents();
      range.insertNode(codeEl);
      range.setStartAfter(codeEl);
      range.collapse(true);
      sel.removeAllRanges();
      sel.addRange(range);
    } catch (e) {
      document.execCommand('insertHTML', false, '<code>' + escapeHtml(text) + '</code>');
    }
    syncSource(form);
    setStatus(form, 'Unsaved changes');
    scheduleAutosave(form);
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
    saveSelection(form);
    hideSlashMenu(form);
    var input = form.querySelector('[data-image-input]');
    if (input) input.click();
  }

  function formatEditor(form, kind) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    content.focus();
    var block = getCurrentBlock(content);
    try {
      if (kind === 'bold') {
        document.execCommand('bold', false, null);
      } else if (kind === 'italic') {
        document.execCommand('italic', false, null);
      } else if (kind === 'h2') {
        if (block && block.tagName === 'H2') document.execCommand('formatBlock', false, 'p');
        else document.execCommand('formatBlock', false, 'h2');
      } else if (kind === 'quote') {
        if (block && block.tagName === 'BLOCKQUOTE') document.execCommand('formatBlock', false, 'p');
        else document.execCommand('formatBlock', false, 'blockquote');
      } else if (kind === 'code') {
        if (block && block.tagName === 'PRE') document.execCommand('formatBlock', false, 'p');
        else document.execCommand('formatBlock', false, 'pre');
      } else if (kind === 'ul') {
        toggleList(form, content, false);
      } else if (kind === 'ol') {
        toggleList(form, content, true);
      } else if (kind === 'hr') {
        var cur = getCurrentBlock(content);
        if (cur && cur.parentNode) {
          var hr = document.createElement('hr');
          var afterP = document.createElement('p');
          afterP.innerHTML = '<br>';
          cur.parentNode.insertBefore(hr, cur.nextSibling);
          cur.parentNode.insertBefore(afterP, hr.nextSibling);
          placeCaret(afterP, 0);
        }
      } else if (kind === 'link') {
        var sel = window.getSelection();
        var text = sel && sel.rangeCount ? sel.toString().trim() : '';
        var url = window.prompt('Link URL (https://…)', 'https://');
        if (url && safeUrl(url)) {
          if (text) {
            document.execCommand('createLink', false, url.trim());
          } else {
            var label = window.prompt('Link text', url.trim());
            if (label) {
              document.execCommand('insertHTML', false, '<a href="' + escapeHtml(url.trim()) + '" target="_blank" rel="noopener noreferrer">' + escapeHtml(label) + '</a>');
            }
          }
        }
      }
    } catch (err) {}
    hideSlashMenu(form);
    syncSource(form);
    setStatus(form, 'Unsaved changes');
    scheduleAutosave(form);
  }

  function applySlash(form, kind) {
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    var block = getCurrentBlock(content);
    if (block && block.textContent.trim() === '/') {
      block.textContent = '';
      placeCaret(block, 0);
    }
    hideSlashMenu(form);
    if (kind === 'image') {
      triggerImagePicker(form);
      return;
    }
    formatEditor(form, kind);
  }

  var saveTimers = new WeakMap();
  var saving = new WeakMap();

  function scheduleAutosave(form) {
    var prev = saveTimers.get(form);
    if (prev) clearTimeout(prev);
    var timer = setTimeout(function () { autosave(form); }, 1400);
    saveTimers.set(form, timer);
  }

  async function autosave(form) {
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
      params.set('title', titleField.value || '');
      params.set('body', source.value || '');
      var coverField = form.querySelector('[data-cover-value]');
      params.set('cover_image', coverField ? (coverField.value || '') : '');
      var resp = await fetch('/api/autosave', {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: params.toString(),
      });
      var data = await resp.json();
      if (!resp.ok || !data || !data.ok) {
        setStatus(form, (data && data.error) || 'Could not save');
        return;
      }
      if (data.id && !idField.value) {
        idField.value = String(data.id);
        form.setAttribute('action', '/write?id=' + encodeURIComponent(data.id));
        if (window.history && history.replaceState) {
          history.replaceState({}, '', '/write?id=' + encodeURIComponent(data.id));
        }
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
      if (!source || !content) return;
      if (content.getAttribute('data-editor-ready') === '1') return;
      if (!execCommandConfigured) {
        try { document.execCommand('defaultParagraphSeparator', false, 'p'); } catch (e) {}
        execCommandConfigured = true;
      }
      var initial = source.value || '';
      var cleaned = sanitizeHtml(initial);
      content.innerHTML = cleaned && cleaned.replace(/<[^>]*>/g, '').trim() !== '' || /<(hr|ul|ol|blockquote|pre)/i.test(cleaned) ? cleaned : '<p><br></p>';
      if (!content.firstElementChild) content.innerHTML = '<p><br></p>';
      content.setAttribute('data-editor-ready', '1');
      renderCoverPreview(form);
      updateMeta(form);
    });
  }

  document.addEventListener('mousedown', function (ev) {
    var tool = ev.target && ev.target.closest ? ev.target.closest('[data-md], [data-slash], [data-sel]') : null;
    if (tool) ev.preventDefault();
  });

  document.addEventListener('click', function (ev) {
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
      if (skind === 'code') wrapInlineCode(sfm);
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
        document.execCommand('createLink', false, url);
        var range = ls.getRangeAt(0);
        var anchor = range.startContainer;
        while (anchor && anchor !== lcontent && !(anchor.nodeType === 1 && anchor.tagName === 'A')) anchor = anchor.parentNode;
        if (anchor && anchor.tagName === 'A') {
          anchor.setAttribute('target', '_blank');
          anchor.setAttribute('rel', 'noopener noreferrer');
        }
      } else {
        document.execCommand('insertHTML', false, '<a href="' + escapeHtml(url) + '" target="_blank" rel="noopener noreferrer">' + escapeHtml(url) + '</a>');
      }
      closeLinkPopover(lform);
      syncSource(lform);
      setStatus(lform, 'Unsaved changes');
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
        var rn = rs.getRangeAt(0).startContainer;
        while (rn && rn !== rcontent && !(rn.nodeType === 1 && rn.tagName === 'A')) rn = rn.parentNode;
        if (rn && rn.tagName === 'A' && rn.parentNode) {
          while (rn.firstChild) rn.parentNode.insertBefore(rn.firstChild, rn);
          rn.parentNode.removeChild(rn);
        } else {
          document.execCommand('unlink', false, null);
        }
      }
      closeLinkPopover(rmform);
      syncSource(rmform);
      setStatus(rmform, 'Unsaved changes');
      scheduleAutosave(rmform);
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
    if (ev.key === 'Escape') {
      hideSlashMenu(form);
      closeLinkPopover(form);
      return;
    }
    if ((ev.metaKey || ev.ctrlKey) && !ev.altKey && (ev.key === 'k' || ev.key === 'K')) {
      ev.preventDefault();
      openLinkPopover(form);
      return;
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
      syncSource(form);
      var block = getCurrentBlock(content);
      if (block && block.textContent.trim() === '/') {
        showSlashMenu(form, content);
      } else {
        hideSlashMenu(form);
      }
      setStatus(form, 'Unsaved changes');
      scheduleAutosave(form);
    } else if (target.matches('input[name="title"]')) {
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
      try {
        setStatus(form, 'Uploading image…');
        var url = await uploadImageFile(file);
        insertFigure(form, url, file.name.replace(/\.[^.]+$/, ''));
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
    if (sel.isCollapsed) { hideSelectionToolbar(); return; }
    positionSelectionToolbar(form);
  });

  document.addEventListener('mouseup', function () {
    setTimeout(function () {
      document.querySelectorAll('form[data-editor-form]').forEach(function (form) {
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
  });

  ensureEditors();
  setInterval(function () {
    ensureEditors();
    document.querySelectorAll('form[data-editor-form]').forEach(function (form) {
      var c = form.querySelector('[data-editor-content]');
      if (c && c.getAttribute('data-editor-ready') === '1') updateMeta(form);
    });
  }, 450);
})();
