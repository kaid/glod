(function () {
  'use strict';

  var ALLOWED_TAGS = new Set(['p', 'br', 'h2', 'h3', 'blockquote', 'pre', 'code', 'ul', 'ol', 'li', 'strong', 'b', 'em', 'i', 'a', 'hr']);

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
      return tag === 'p' || tag === 'h2' || tag === 'h3' || tag === 'blockquote' || tag === 'pre' || tag === 'ul' || tag === 'ol' || tag === 'hr';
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
      updateMeta(form);
    });
  }

  document.addEventListener('mousedown', function (ev) {
    var tool = ev.target && ev.target.closest ? ev.target.closest('[data-md], [data-slash]') : null;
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
    var tool = ev.target && ev.target.closest ? ev.target.closest('[data-md]') : null;
    if (!tool) return;
    var form = tool.closest('form[data-editor-form]');
    if (!form) return;
    ev.preventDefault();
    formatEditor(form, tool.getAttribute('data-md'));
  });

  document.addEventListener('keydown', function (ev) {
    var content = ev.target && ev.target.closest ? ev.target.closest('[data-editor-content]') : null;
    if (!content) return;
    var form = content.closest('form[data-editor-form]');
    if (!form) return;
    if (ev.key === 'Escape') {
      hideSlashMenu(form);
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

  document.addEventListener('paste', function (ev) {
    var content = ev.target && ev.target.closest ? ev.target.closest('[data-editor-content]') : null;
    if (!content || !ev.clipboardData) return;
    var form = content.closest('form[data-editor-form]');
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
