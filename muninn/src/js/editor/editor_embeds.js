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
    if (!b.read_only) {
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
    var preview = null;
    var spec = extensionBlockRenderers[b.block_type];
    if (spec && typeof spec.preview === 'function') {
      try { preview = spec.preview(data); } catch (e) { preview = null; }
    }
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
          openExtensionFieldPopover(pform, def, cur.data || {}, t.closest('[data-embed-edit]'), function (nextData) {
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
    }
    return true;
  }

  var blockPopoverState = null;

  function hideExtensionFieldPopover() {
    document.querySelectorAll('[data-editor-field-popover]').forEach(function (el) { el.classList.add('is-hidden'); });
    blockPopoverState = null;
  }

  function positionFloatingPopover(popover, anchor, fallbackRect) {
    var rect = anchor && anchor.getBoundingClientRect ? anchor.getBoundingClientRect() : fallbackRect;
    if (!rect) rect = { left: 24, top: 120, right: 220, bottom: 150, width: 0, height: 0 };
    var pw = popover.offsetWidth || 300;
    var ph = popover.offsetHeight || 140;
    var left = Math.max(12, Math.min(rect.left, window.innerWidth - pw - 12));
    var top = rect.bottom + 8;
    if (top + ph > window.innerHeight - 12) top = Math.max(12, rect.top - ph - 8);
    popover.style.left = left + 'px';
    popover.style.top = top + 'px';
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
    popover.classList.remove('is-hidden');
    positionFloatingPopover(popover, anchor, rect);
    var first = inputs.length ? inputs[0].input : null;
    if (first) setTimeout(function () { try { first.focus(); first.select(); } catch (e) {} }, 0);
    blockPopoverState = { form: form, def: def, inputs: inputs, onApply: onApply };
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
    document.addEventListener('click', function (ev) {
      if (!blockPopoverState) return;
      if (ev.target && ev.target.closest && ev.target.closest('[data-editor-field-popover], [data-embed-edit]')) return;
      hideExtensionFieldPopover();
    });
    document.addEventListener('scroll', function () {
      if (!blockPopoverState) return;
      var popover = blockPopoverState.form.querySelector('[data-editor-field-popover]');
      if (popover && !popover.classList.contains('is-hidden')) hideExtensionFieldPopover();
    }, true);
  }

  function insertExtensionBlock(form, blockType) {
    var def = extensionBlockDefs[blockType];
    if (!def) return;
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    var block = getCurrentBlock(content);
    openExtensionFieldPopover(form, def, {}, null, function (data) {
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
        targetContent.insertBefore(el, anchorBlock.nextSibling);
      } else {
        targetContent.appendChild(el);
      }
      decorateExtensionBlock(el, doc);
      var after = document.createElement('p');
      after.innerHTML = '<br>';
      targetContent.insertBefore(after, el.nextSibling);
      placeCaret(after, 0);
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

  function initEditorEmbeds() {
    bindExtensionFieldPopover();
    fetch('/api/content-blocks', { credentials: 'same-origin' })
      .then(function (r) { return r.json(); })
      .then(function (data) {
        if (!data || !data.ok) return;
        (data.blocks || []).forEach(function (def) {
          extensionBlockDefs[def.id] = def;
          document.querySelectorAll('[data-slash-menu]').forEach(function (menu) {
            if (menu.querySelector('[data-slash="ext:' + def.id + '"]')) return;
            var btn = document.createElement('button');
            btn.className = 'slash-item';
            btn.type = 'button';
            btn.setAttribute('data-slash', 'ext:' + def.id);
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
        document.querySelectorAll('[data-content-extension-type]').forEach(function (el) {
          var b = el.__extensionBlock;
          if (b && extensionBlockDefs[b.block_type]) decorateExtensionBlock(el, b);
        });
      }).catch(function () {});
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', initEditorEmbeds);
  else initEditorEmbeds();
