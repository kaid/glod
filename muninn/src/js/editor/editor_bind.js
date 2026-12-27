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
        document.querySelectorAll('[data-editor-modules]').forEach(function (root) {
          root.setAttribute('data-story-id', String(data.id));
        });
        document.dispatchEvent(new CustomEvent('huginn:editor-id', { detail: { id: String(data.id) } }));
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
      if (clickedImg.getAttribute('data-content-locked') === '1') { hideImageToolbar(); return; }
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
    var content = form.querySelector('[data-editor-content]');
    if (content && content.getAttribute('data-content-locked') === '1') { hideSelectionToolbar(); return; }
    updateToolbarState(form);
    if (sel.isCollapsed) { hideSelectionToolbar(); return; }
    positionSelectionToolbar(form);
  });

  document.addEventListener('mouseup', function () {
    setTimeout(function () {
      document.querySelectorAll('form[data-editor-form]').forEach(function (form) {
        var content = form.querySelector('[data-editor-content]');
        if (content && content.getAttribute('data-content-locked') === '1') { hideSelectionToolbar(); hideImageToolbar(); return; }
        updateToolbarState(form);
        if (form.querySelector('[data-link-popover]:not(.is-hidden)')) return;
        positionSelectionToolbar(form);
      });
    }, 0);
  });

  document.addEventListener('scroll', function () {
    hideSelectionToolbar();
    if (typeof positionImageToolbar === 'function') positionImageToolbar();
  }, true);
  window.addEventListener('resize', function () { if (typeof positionImageToolbar === 'function') positionImageToolbar(); });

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

  function updateEditorSidebars() {
    document.querySelectorAll('.editor-sidebar').forEach(function (sidebar) {
      var fits = sidebar.scrollHeight <= window.innerHeight - 94;
      sidebar.classList.toggle('is-sticky', fits);
    });
  }
  window.addEventListener('resize', updateEditorSidebars);
  ensureEditors();
  updateEditorSidebars();
  setInterval(function () {
    ensureEditors();
    updateEditorSidebars();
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
