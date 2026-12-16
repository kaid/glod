(function () {
  'use strict';

  function escapeHtml(s) {
    return String(s).replace(/[&<>"']/g, function (c) {
      return ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c];
    });
  }

  function inlineMd(text) {
    var out = '';
    var i = 0;
    while (i < text.length) {
      if (text[i] === '`') {
        var end = text.indexOf('`', i + 1);
        if (end > i) { out += '<code>' + escapeHtml(text.slice(i + 1, end)) + '</code>'; i = end + 1; continue; }
      }
      if (text[i] === '[') {
        var cb = text.indexOf(']', i + 1);
        if (cb > i && text[cb + 1] === '(') {
          var cp = text.indexOf(')', cb + 2);
          if (cp > cb + 1) {
            var label = text.slice(i + 1, cb);
            var url = text.slice(cb + 2, cp).trim();
            if (/^(https?:\/\/|mailto:|\/|#)/.test(url)) {
              out += '<a href="' + escapeHtml(url) + '" target="_blank" rel="noopener noreferrer">' + inlineMd(label) + '</a>';
              i = cp + 1; continue;
            }
          }
        }
      }
      if (text[i] === '*' && text[i + 1] === '*') {
        var be = text.indexOf('**', i + 2);
        if (be > i + 2) { out += '<strong>' + inlineMd(text.slice(i + 2, be)) + '</strong>'; i = be + 2; continue; }
      }
      if (text[i] === '*') {
        var ie = text.indexOf('*', i + 1);
        if (ie > i + 1) { out += '<em>' + inlineMd(text.slice(i + 1, ie)) + '</em>'; i = ie + 1; continue; }
      }
      out += escapeHtml(text[i]);
      i += 1;
    }
    return out;
  }

  function isOrdered(line) { return /^\d+\.\s+/.test(line); }

  function renderMarkdown(source) {
    var lines = String(source || '').replace(/\r\n/g, '\n').split('\n');
    var out = '';
    var i = 0;
    while (i < lines.length) {
      var line = lines[i].trim();
      if (!line) { i++; continue; }
      if (line.indexOf('```') === 0) {
        i++;
        out += '<pre><code>';
        while (i < lines.length && lines[i].trim().indexOf('```') !== 0) {
          out += escapeHtml(lines[i]) + '\n';
          i++;
        }
        if (i < lines.length) i++;
        out += '</code></pre>';
        continue;
      }
      var hm = /^(#{1,3})\s+(.*)$/.exec(line);
      if (hm) {
        var level = hm[1].length === 1 ? 2 : hm[1].length;
        out += '<h' + level + '>' + inlineMd(hm[2]) + '</h' + level + '>';
        i++; continue;
      }
      if (line === '---' || line === '***') { out += '<hr />'; i++; continue; }
      if (line.indexOf('> ') === 0) {
        out += '<blockquote><p>';
        var first = true;
        while (i < lines.length && lines[i].trim().indexOf('> ') === 0) {
          if (!first) out += ' ';
          out += inlineMd(lines[i].trim().slice(2));
          first = false; i++;
        }
        out += '</p></blockquote>';
        continue;
      }
      if (/^[-*]\s+/.test(line)) {
        out += '<ul>';
        while (i < lines.length && /^[-*]\s+/.test(lines[i].trim())) {
          out += '<li>' + inlineMd(lines[i].trim().slice(2)) + '</li>';
          i++;
        }
        out += '</ul>';
        continue;
      }
      if (isOrdered(line)) {
        out += '<ol>';
        while (i < lines.length && isOrdered(lines[i].trim())) {
          out += '<li>' + inlineMd(lines[i].trim().replace(/^\d+\.\s+/, '')) + '</li>';
          i++;
        }
        out += '</ol>';
        continue;
      }
      var para = '';
      while (i < lines.length) {
        var t = lines[i].trim();
        if (!t) break;
        if (para && (/^#{1,3}\s+/.test(t) || t.indexOf('> ') === 0 || /^[-*]\s+/.test(t) || t.indexOf('```') === 0 || isOrdered(t))) break;
        if (para) para += ' ';
        para += t;
        i++;
      }
      out += '<p>' + inlineMd(para) + '</p>';
    }
    return out;
  }

  function countWords(text) {
    var words = 0;
    var inWord = false;
    for (var i = 0; i < text.length; i++) {
      var sp = /\s/.test(text[i]);
      if (!sp && !inWord) { words++; inWord = true; }
      else if (sp) inWord = false;
    }
    return words;
  }

  function updateMeta(form) {
    var body = form.querySelector('textarea[name="body"]');
    var meta = form.querySelector('[data-word-count]');
    if (!body || !meta) return;
    var words = countWords(body.value || '');
    var mins = Math.max(1, Math.ceil(words / 200));
    meta.textContent = words + ' words · ' + mins + ' min read';
  }

  function updatePreview(form) {
    var body = form.querySelector('textarea[name="body"]');
    var preview = form.querySelector('[data-preview]');
    if (!body || !preview) return;
    preview.innerHTML = renderMarkdown(body.value || '');
  }

  function setStatus(form, text) {
    var status = form.querySelector('[data-save-status]');
    if (status) status.textContent = text;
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
    var bodyField = form.querySelector('textarea[name="body"]');
    if (!idField || !titleField || !bodyField) return;
    if (!titleField.value.trim() && !bodyField.value.trim() && !idField.value) return;
    saving.set(form, true);
    setStatus(form, 'Saving…');
    try {
      var params = new URLSearchParams();
      params.set('id', idField.value || '');
      params.set('title', titleField.value || '');
      params.set('body', bodyField.value || '');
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

  function applyMarkdown(textarea, kind) {
    var start = textarea.selectionStart || 0;
    var end = textarea.selectionEnd || 0;
    var value = textarea.value || '';
    var selected = value.slice(start, end);
    var before = value.slice(0, start);
    var after = value.slice(end);
    var replacement = selected;
    var cursorStart = start;
    var cursorEnd = end;

    function wrap(left, right, placeholder) {
      var inner = selected || placeholder;
      replacement = left + inner + right;
      cursorStart = start + left.length;
      cursorEnd = cursorStart + inner.length;
    }

    if (kind === 'bold') wrap('**', '**', 'bold text');
    else if (kind === 'italic') wrap('*', '*', 'italic text');
    else if (kind === 'code') wrap('`', '`', 'code');
    else if (kind === 'link') {
      var label = selected || 'link text';
      replacement = '[' + label + '](https://)';
      cursorStart = start + label.length + 3;
      cursorEnd = cursorStart + 8;
    } else if (kind === 'h2') {
      var lineStart = value.lastIndexOf('\n', start - 1) + 1;
      replacement = '## ' + selected;
      start = lineStart; before = value.slice(0, start); after = value.slice(end);
      cursorStart = start + 3; cursorEnd = start + replacement.length;
    } else if (kind === 'quote') {
      var ls = value.lastIndexOf('\n', start - 1) + 1;
      start = ls; before = value.slice(0, start); after = value.slice(end);
      replacement = '> ' + selected;
      cursorStart = start + 2; cursorEnd = start + replacement.length;
    } else if (kind === 'ul') {
      var ls2 = value.lastIndexOf('\n', start - 1) + 1;
      start = ls2; before = value.slice(0, start); after = value.slice(end);
      replacement = '- ' + selected;
      cursorStart = start + 2; cursorEnd = start + replacement.length;
    }
    textarea.value = before + replacement + after;
    textarea.focus();
    if (typeof textarea.setSelectionRange === 'function') textarea.setSelectionRange(cursorStart, cursorEnd);
    textarea.dispatchEvent(new Event('input', { bubbles: true }));
  }

  document.addEventListener('click', function (ev) {
    var target = ev.target && ev.target.closest ? ev.target.closest('[data-md], [data-preview-toggle], [data-editor-form] a') : null;
    if (!target) return;
    var form = target.closest('form[data-editor-form]');
    if (!form) return;
    if (target.hasAttribute('data-md')) {
      ev.preventDefault();
      var textarea = form.querySelector('textarea[name="body"]');
      if (textarea) applyMarkdown(textarea, target.getAttribute('data-md'));
      return;
    }
    if (target.hasAttribute('data-preview-toggle')) {
      ev.preventDefault();
      var body = form.querySelector('textarea[name="body"]');
      var preview = form.querySelector('[data-preview]');
      var showing = preview && !preview.classList.contains('is-hidden');
      if (showing) {
        if (preview) preview.classList.add('is-hidden');
        if (body) body.classList.remove('is-hidden');
        target.textContent = 'Preview';
      } else {
        updatePreview(form);
        if (body) body.classList.add('is-hidden');
        if (preview) preview.classList.remove('is-hidden');
        target.textContent = 'Edit';
      }
    }
  });

  document.addEventListener('input', function (ev) {
    var form = ev.target && ev.target.closest ? ev.target.closest('form[data-editor-form]') : null;
    if (!form) return;
    if (ev.target.matches('input[name="title"], textarea[name="body"]')) {
      updateMeta(form);
      var preview = form.querySelector('[data-preview]');
      if (preview && !preview.classList.contains('is-hidden')) updatePreview(form);
      setStatus(form, 'Unsaved changes');
      scheduleAutosave(form);
    }
  });

  document.addEventListener('keydown', function (ev) {
    var form = ev.target && ev.target.closest ? ev.target.closest('form[data-editor-form]') : null;
    if (!form) return;
    if ((ev.metaKey || ev.ctrlKey) && ev.key === 'Enter') {
      var publish = form.querySelector('button[value="publish"]');
      if (publish) {
        ev.preventDefault();
        publish.click();
      }
    }
  });

  // Keep the live word count and preview useful after SPA navigation as well.
  setInterval(function () {
    document.querySelectorAll('form[data-editor-form]').forEach(function (form) { updateMeta(form); });
  }, 500);
})();
