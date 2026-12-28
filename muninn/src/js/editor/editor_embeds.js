  // -------------------------------------------------------------------------
  // Generic extension content blocks in the rich editor.
  // Provider-specific previews are registered by extension-owned JS assets via
  // window.MuninnEditorExtensions.registerContentBlock(id, { preview(data) }).
  // -------------------------------------------------------------------------
  var extensionBlockDefs = {};
  var extensionBlockRenderers = window.__muninnContentBlockRenderers || (window.__muninnContentBlockRenderers = {});

  function extensionBlockLabels(form) {
    return {
      edit: (form && form.getAttribute('data-label-edit-block')) || 'Edit',
      remove: (form && form.getAttribute('data-label-remove-block')) || 'Remove'
    };
  }

  function decorateExtensionBlock(el, b) {
    if (!el || !b || !extensionBlockDefs[b.block_type]) return false;
    var def = extensionBlockDefs[b.block_type];
    var content = el.closest ? el.closest('[data-editor-content]') : null;
    if (content && content.getAttribute('data-content-locked') === '1') return false;
    el.__extensionBlock = JSON.parse(JSON.stringify(b));
    var data = el.__extensionBlock.data || {};
    var form = el.closest ? el.closest('form[data-editor-form]') : null;
    var labels = extensionBlockLabels(form);
    el.innerHTML = '';
    el.className = 'editor-extension-block editor-embed-block' + (b.read_only ? ' is-readonly' : '');
    el.setAttribute('contenteditable', 'false');
    el.setAttribute('data-content-extension-type', b.block_type);
    var bar = document.createElement('div');
    bar.className = 'editor-embed-bar';
    var label = document.createElement('strong');
    label.className = 'editor-embed-label';
    label.textContent = def.label || b.block_type;
    bar.appendChild(label);
    var meta = document.createElement('span');
    meta.className = 'editor-embed-meta';
    bar.appendChild(meta);
    var preview = null;
    var spec = extensionBlockRenderers[b.block_type];
    if (spec && typeof spec.preview === 'function') {
      try { preview = spec.preview(data); } catch (e) { preview = null; }
    }
    if (!b.read_only) {
      if (b.block_type === 'exound.video_embed' && preview && preview.src) {
        var autoplayOn = !!data.autoplay;
        var autoplayLabel = document.createElement('label');
        autoplayLabel.className = 'editor-embed-toggle group inline-flex items-center gap-2';
        autoplayLabel.setAttribute('data-slot', 'switch');
        autoplayLabel.setAttribute('data-state', autoplayOn ? 'checked' : 'unchecked');
        var autoplayInput = document.createElement('input');
        autoplayInput.className = 'peer sr-only';
        autoplayInput.type = 'checkbox';
        autoplayInput.setAttribute('role', 'switch');
        autoplayInput.setAttribute('data-embed-autoplay', '1');
        autoplayInput.checked = autoplayOn;
        autoplayLabel.appendChild(autoplayInput);
        var autoplayTrack = document.createElement('span');
        autoplayTrack.className = 'andvari-switch-track peer inline-flex h-5 w-9 shrink-0 cursor-pointer items-center rounded-full border-2 border-transparent bg-input shadow-sm transition-colors group-data-[state=checked]:bg-primary peer-focus-visible:ring-2 peer-focus-visible:ring-ring peer-focus-visible:ring-offset-2 peer-disabled:cursor-not-allowed peer-disabled:opacity-50';
        autoplayTrack.setAttribute('data-slot', 'switch-track');
        var autoplayThumb = document.createElement('span');
        autoplayThumb.className = 'andvari-switch-thumb pointer-events-none block h-4 w-4 rounded-full bg-background shadow-lg ring-0 transition-transform group-data-[state=checked]:translate-x-4';
        autoplayThumb.setAttribute('data-slot', 'switch-thumb');
        autoplayTrack.appendChild(autoplayThumb);
        autoplayLabel.appendChild(autoplayTrack);
        var autoplayText = document.createElement('span');
        autoplayText.textContent = autoplayOn ? '自动播放：开' : '自动播放：关';
        autoplayLabel.appendChild(autoplayText);
        bar.appendChild(autoplayLabel);
      }
      var edit = document.createElement('button');
      edit.type = 'button';
      edit.className = 'editor-embed-btn';
      edit.setAttribute('data-embed-edit', '1');
      edit.textContent = labels.edit;
      bar.appendChild(edit);
      var rm = document.createElement('button');
      rm.type = 'button';
      rm.className = 'editor-embed-btn editor-embed-remove';
      rm.setAttribute('data-embed-remove', '1');
      rm.textContent = labels.remove;
      bar.appendChild(rm);
    }
    el.appendChild(bar);
    var box = document.createElement('div');
    box.className = 'editor-embed-preview' + (preview && preview.music ? ' is-music' : '');
    if (preview && preview.src) {
      meta.textContent = preview.label || '';
      var frame = document.createElement('iframe');
      frame.src = preview.src;
      frame.title = data.title || preview.label || def.label || '';
      frame.loading = 'lazy';
      frame.setAttribute('allowfullscreen', '');
      box.appendChild(frame);
    } else {
      meta.textContent = '';
      var fallback = [];
      Object.keys(data).forEach(function (k) {
        if (data[k] !== null && data[k] !== undefined && String(data[k]).trim() !== '') fallback.push(String(data[k]));
      });
      box.textContent = fallback.length ? fallback.join(' · ') : (def.label || b.block_type);
      box.classList.add('is-invalid');
    }
    el.appendChild(box);
    el.setAttribute('data-extension-decorated', '1');
    if (!el.__embedActionsBound) {
      el.__embedActionsBound = true;
      el.addEventListener('click', function (ev) {
        var t = ev.target;
        if (!t || !t.closest) return;
        if (t.closest('[data-embed-edit]')) {
          ev.preventDefault();
          var pform = el.closest('form[data-editor-form]');
          if (!pform) return;
          var cur = el.__extensionBlock || b;
          openExtensionFieldPopover(pform, def, cur.data || {}, el, function (nextData) {
            cur.data = nextData;
            decorateExtensionBlock(el, cur);
            if (typeof syncSource === 'function') syncSource(pform);
            if (typeof setStatus === 'function') setStatus(pform, 'Unsaved changes');
            if (typeof pushHistory === 'function') pushHistory(pform);
            if (typeof scheduleAutosave === 'function') scheduleAutosave(pform);
          });
          return;
        }
        if (t.closest('[data-embed-remove]')) {
          ev.preventDefault();
          var pform = el.closest('form[data-editor-form]');
          var content = pform ? pform.querySelector('[data-editor-content]') : null;
          var parent = el.parentNode;
          if (parent) parent.removeChild(el);
          if (content) {
            if (!content.firstElementChild) content.innerHTML = '<p><br></p>';
            if (typeof placeCaret === 'function') placeCaret(content.lastElementChild, 0);
          }
          if (pform) {
            if (typeof syncSource === 'function') syncSource(pform);
            if (typeof setStatus === 'function') setStatus(pform, 'Unsaved changes');
            if (typeof pushHistory === 'function') pushHistory(pform);
            if (typeof scheduleAutosave === 'function') scheduleAutosave(pform);
          }
        }
      });
      el.addEventListener('change', function (ev) {
        var t = ev.target;
        if (!t || !t.matches || !t.matches('[data-embed-autoplay]')) return;
        var pformA = el.closest('form[data-editor-form]');
        if (!pformA) return;
        var curA = el.__extensionBlock || b;
        curA.data = Object.assign({}, curA.data || {});
        curA.data.autoplay = !!t.checked;
        decorateExtensionBlock(el, curA);
        if (typeof syncSource === 'function') syncSource(pformA);
        if (typeof setStatus === 'function') setStatus(pformA, 'Unsaved changes');
        if (typeof pushHistory === 'function') pushHistory(pformA);
        if (typeof scheduleAutosave === 'function') scheduleAutosave(pformA);
      });
    }
    return true;
  }

  var blockPopoverState = null;

  function hideExtensionFieldPopover() {
    document.querySelectorAll('[data-editor-field-popover]').forEach(function (el) { el.classList.add('is-hidden'); });
    blockPopoverState = null;
  }

  function positionFloatingPopover(popover, anchor, fallbackRect) {
    var rect = null;
    if (anchor && anchor.getBoundingClientRect) {
      var ar = anchor.getBoundingClientRect();
      if (ar && (ar.width > 0 || ar.height > 0)) rect = ar;
    }
    if (!rect && fallbackRect && (fallbackRect.width > 0 || fallbackRect.height > 0)) rect = fallbackRect;
    if (!rect) {
      var form = document.querySelector('form[data-editor-form]');
      var content = form && form.querySelector('[data-editor-content]');
      if (content && content.getBoundingClientRect) {
        var cr = content.getBoundingClientRect();
        if (cr.width > 0 || cr.height > 0) rect = cr;
      }
    }
    if (!rect) rect = { left: 24, top: 120, right: 220, bottom: 150, width: 0, height: 0 };
    var pw = popover.offsetWidth || 300;
    var ph = popover.offsetHeight || 140;
    var left = Math.max(12, Math.min(rect.left, window.innerWidth - pw - 12));
    var top = Math.max(12, Math.min(rect.top, window.innerHeight - ph - 12));
    popover.style.left = left + 'px';
    popover.style.top = top + 'px';
  }

  function repositionExtensionFieldPopover() {
    if (!blockPopoverState || !blockPopoverState.form) return;
    var popover = blockPopoverState.form.querySelector('[data-editor-field-popover]');
    if (!popover || popover.classList.contains('is-hidden')) return;
    positionFloatingPopover(popover, blockPopoverState.anchor, null);
  }

  function openExtensionFieldPopover(form, def, current, anchor, onApply) {
    var popover = form.querySelector('[data-editor-field-popover]');
    if (!popover) return;
    var fieldsEl = popover.querySelector('[data-editor-field-popover-fields]');
    if (!fieldsEl) return;
    fieldsEl.innerHTML = '';
    var inputs = [];
    (def.fields || []).forEach(function (f) {
      var wrap = document.createElement('label');
      wrap.className = 'editor-field-popover-field';
      var lab = document.createElement('span');
      lab.className = 'editor-field-popover-label';
      lab.textContent = (f.label || f.name) + (f.required ? ' *' : '');
      wrap.appendChild(lab);
      var inp = document.createElement('input');
      inp.className = 'link-input';
      inp.type = (f.kind === 'number' || f.kind === 'scale') ? 'number' : 'text';
      inp.value = current && current[f.name] !== undefined && current[f.name] !== null ? String(current[f.name]) : '';
      if (f.kind !== 'number' && f.kind !== 'scale') {
        inp.placeholder = f.placeholder || (/url|link/i.test(f.name) || /链接|网址/.test(f.label || '') ? 'https://…' : (f.label || f.name || ''));
      }
      if (f.required) inp.required = true;
      if (f.kind === 'number' || f.kind === 'scale') {
        if (typeof f.min === 'number' && (f.min !== 0 || f.kind === 'scale')) inp.min = String(f.min);
        if (typeof f.max === 'number' && (f.max !== 0 || f.kind === 'scale')) inp.max = String(f.max);
        if (typeof f.step === 'number' && f.step > 0) inp.step = String(f.step);
      }
      inputs.push({ field: f, input: inp });
      wrap.appendChild(inp);
      fieldsEl.appendChild(wrap);
    });
    var rect = null;
    try {
      var sel = window.getSelection && window.getSelection();
      if (sel && sel.rangeCount > 0) rect = sel.getRangeAt(0).getBoundingClientRect();
    } catch (e) {}
    popover.classList.toggle('is-single', inputs.length === 1);
    popover.classList.remove('is-hidden');
    positionFloatingPopover(popover, anchor, rect);
    var first = inputs.length ? inputs[0].input : null;
    if (first) setTimeout(function () { try { first.focus(); first.select(); } catch (e) {} }, 0);
    blockPopoverState = { form: form, def: def, inputs: inputs, onApply: onApply, anchor: anchor };
  }

  function applyExtensionFieldPopover() {
    var st = blockPopoverState;
    if (!st) return;
    var data = {};
    for (var i = 0; i < st.inputs.length; i++) {
      var item = st.inputs[i];
      var f = item.field;
      var raw = String(item.input.value || '').trim();
      if (f.required && !raw) { item.input.focus(); return; }
      if (raw === '') {
        if (f.kind === 'number' || f.kind === 'scale') data[f.name] = 0;
        else if (f.kind === 'toggle') data[f.name] = false;
        continue;
      }
      if (f.kind === 'number' || f.kind === 'scale') {
        var n = parseFloat(raw);
        if (isNaN(n)) { item.input.focus(); return; }
        if (typeof f.min === 'number' && (f.min !== 0 || f.kind === 'scale')) n = Math.max(f.min, n);
        if (typeof f.max === 'number' && (f.max !== 0 || f.kind === 'scale')) n = Math.min(f.max, n);
        data[f.name] = n;
      } else {
        data[f.name] = raw;
      }
    }
    var cb = st.onApply;
    hideExtensionFieldPopover();
    if (cb) cb(data);
  }

  var embedDocBound = false;
  function bindExtensionFieldPopover() {
    document.querySelectorAll('[data-editor-field-popover]').forEach(function (popover) {
      if (popover.__bound) return;
      popover.__bound = true;
      var apply = popover.querySelector('[data-editor-field-apply]');
      var cancel = popover.querySelector('[data-editor-field-cancel]');
      if (apply) apply.addEventListener('click', function (ev) { ev.preventDefault(); applyExtensionFieldPopover(); });
      if (cancel) cancel.addEventListener('click', function (ev) { ev.preventDefault(); hideExtensionFieldPopover(); });
      popover.addEventListener('keydown', function (ev) {
        if (ev.key === 'Escape') { ev.preventDefault(); hideExtensionFieldPopover(); }
        if (ev.key === 'Enter') { ev.preventDefault(); applyExtensionFieldPopover(); }
      });
    });
    if (embedDocBound) return;
    embedDocBound = true;
    document.addEventListener('click', function (ev) {
      if (!blockPopoverState) return;
      if (ev.target && ev.target.closest && ev.target.closest('[data-editor-field-popover], [data-embed-edit], [data-slash]')) return;
      hideExtensionFieldPopover();
    });
    document.addEventListener('scroll', function () {
      if (!blockPopoverState) return;
      repositionExtensionFieldPopover();
    }, true);
    window.addEventListener('resize', function () {
      if (!blockPopoverState) return;
      repositionExtensionFieldPopover();
    });
  }

  function insertExtensionBlock(form, blockType, anchorArg) {
    var def = extensionBlockDefs[blockType];
    if (!def) return;
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    var block = anchorArg && anchorArg.parentNode === content ? anchorArg : getCurrentBlock(content);
    if (block && block.tagName === 'P' && block.textContent.trim().startsWith('/')) {
      block.innerHTML = '<br>';
    }
    openExtensionFieldPopover(form, def, {}, block, function (data) {
      var targetContent = form.querySelector('[data-editor-content]');
      if (!targetContent) return;
      var anchorBlock = block && block.parentNode === targetContent ? block : getCurrentBlock(targetContent);
      var doc = {
        id: (typeof makeBlockId === 'function' ? makeBlockId() : 'b' + Date.now().toString(16)),
        type: 'extension',
        block_type: blockType,
        data: data
      };
      var el = document.createElement('div');
      el.className = 'editor-extension-block editor-embed-block';
      el.setAttribute('contenteditable', 'false');
      el.setAttribute('data-content-extension-type', blockType);
      el.setAttribute('data-content-block-id', doc.id);
      el.__extensionBlock = JSON.parse(JSON.stringify(doc));
      if (anchorBlock && anchorBlock.parentNode === targetContent) {
        targetContent.replaceChild(el, anchorBlock);
      } else {
        targetContent.appendChild(el);
      }
      decorateExtensionBlock(el, doc);
      var after = el.nextElementSibling;
      if (!after) {
        after = document.createElement('p');
        after.innerHTML = '<br>';
        targetContent.appendChild(after);
      }
      if (after && typeof placeCaret === 'function') {
        try { placeCaret(after, 0); } catch (e) {}
      }
      if (typeof syncSource === 'function') syncSource(form);
      if (typeof setStatus === 'function') setStatus(form, 'Unsaved changes');
      if (typeof pushHistory === 'function') pushHistory(form);
      if (typeof scheduleAutosave === 'function') scheduleAutosave(form);
    });
  }

  function refreshExtensionPreviews() {
    document.querySelectorAll('[data-content-extension-type]').forEach(function (el) {
      var b = el.__extensionBlock;
      if (b && extensionBlockDefs[b.block_type]) decorateExtensionBlock(el, b);
    });
  }

  window.MuninnEditorExtensions = window.MuninnEditorExtensions || {};
  window.MuninnEditorExtensions.registerContentBlock = function (id, spec) {
    if (!id) return;
    extensionBlockRenderers[id] = spec || {};
    refreshExtensionPreviews();
  };
  var pendingExtensionBlocks = window.MuninnEditorExtensions.pending || [];
  window.MuninnEditorExtensions.pending = [];
  pendingExtensionBlocks.forEach(function (item) {
    if (item && item.id) window.MuninnEditorExtensions.registerContentBlock(item.id, item.spec);
  });

  function syncExtensionSlashMenus() {
    Object.keys(extensionBlockDefs).forEach(function (id) {
      var def = extensionBlockDefs[id];
      document.querySelectorAll('[data-slash-menu]').forEach(function (menu) {
        if (menu.querySelector('[data-slash="ext:' + id + '"]')) return;
        var btn = document.createElement('button');
        btn.className = 'slash-item';
        btn.type = 'button';
        btn.setAttribute('data-slash', 'ext:' + id);
        var iconName = def.icon || 'puzzle';
        var svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
        svg.setAttribute('class', 'icon');
        svg.setAttribute('aria-hidden', 'true');
        var use = document.createElementNS('http://www.w3.org/2000/svg', 'use');
        var iconBase = (window.__HUGINN_ASSETS && window.__HUGINN_ASSETS['/icons.svg']) || '/icons.svg';
        use.setAttribute('href', iconBase + '#' + iconName);
        svg.appendChild(use);
        btn.appendChild(svg);
        var span = document.createElement('span');
        span.textContent = def.label || def.id;
        btn.appendChild(span);
        menu.appendChild(btn);
      });
    });
  }

  function syncExtensionBlocks() {
    document.querySelectorAll('[data-content-extension-type]').forEach(function (el) {
      var b = el.__extensionBlock;
      if (!b || !extensionBlockDefs[b.block_type]) return;
      if (el.getAttribute('data-extension-decorated') === '1') return;
      decorateExtensionBlock(el, b);
    });
  }

  var extensionDefsRequested = false;
  function initEditorEmbeds() {
    bindExtensionFieldPopover();
    syncExtensionSlashMenus();
    syncExtensionBlocks();
    if (extensionDefsRequested) return;
    extensionDefsRequested = true;
    fetch('/api/content-blocks', { credentials: 'same-origin' })
      .then(function (r) { return r.json(); })
      .then(function (data) {
        if (!data || !data.ok) return;
        (data.blocks || []).forEach(function (def) { extensionBlockDefs[def.id] = def; });
        syncExtensionSlashMenus();
        syncExtensionBlocks();
      }).catch(function () { extensionDefsRequested = false; });
  }

  var embedsScanScheduled = false;
  function scheduleInitEditorEmbeds() {
    if (embedsScanScheduled) return;
    embedsScanScheduled = true;
    var flush = function () { embedsScanScheduled = false; initEditorEmbeds(); };
    if (typeof window.requestAnimationFrame === 'function') window.requestAnimationFrame(flush);
    else setTimeout(flush, 0);
  }
  document.addEventListener('huginn:navigate', function () { hideExtensionFieldPopover(); scheduleInitEditorEmbeds(); });
  if (typeof MutationObserver === 'function') {
    try {
      new MutationObserver(scheduleInitEditorEmbeds).observe(document.documentElement || document, { childList: true, subtree: true });
    } catch (e) {}
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', initEditorEmbeds);
  else initEditorEmbeds();
