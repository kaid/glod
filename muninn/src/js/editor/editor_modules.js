  // -------------------------------------------------------------------------
  // Extension story modules (sidebar attachments) editor
  // -------------------------------------------------------------------------
  function moduleDefaults(fields) {
    var out = {};
    (fields || []).forEach(function (f) { out[f.name] = moduleFieldDefault(f); });
    return out;
  }

  function moduleFieldDefault(field) {
    if (field && typeof field.default_json === 'string' && field.default_json.trim() !== '') {
      try {
        var parsed = JSON.parse(field.default_json);
        if (parsed !== undefined) return parsed;
      } catch (e) {}
    }
    switch (field.kind) {
      case 'list': return [];
      case 'group': return moduleDefaults(field.fields);
      case 'toggle': return false;
      case 'number': case 'scale': return 0;
      default: return '';
    }
  }

  function moduleEl(tag, cls, text) {
    var el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = text;
    return el;
  }

  function moduleIcon(name) {
    var ns = 'http://www.w3.org/2000/svg';
    var svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('class', 'icon');
    svg.setAttribute('aria-hidden', 'true');
    var use = document.createElementNS(ns, 'use');
    var base = (window.__HUGINN_ASSETS && window.__HUGINN_ASSETS['/icons.svg']) || '/icons.svg';
    use.setAttribute('href', base + '#' + name);
    svg.appendChild(use);
    return svg;
  }

  function moduleNumberBounds(field) {
    var kind = field.kind;
    var min = (typeof field.min === 'number' && (field.min !== 0 || kind === 'scale')) ? field.min : null;
    var max = (typeof field.max === 'number' && (field.max !== 0 || kind === 'scale')) ? field.max : null;
    return { min: min, max: max };
  }

  function moduleRadarSvg(field, items) {
    var subs = field.fields || [];
    var keyField = null;
    var scoreField = null;
    subs.forEach(function (f) {
      if (!keyField && f.name === 'key') keyField = f;
      if (!scoreField && f.name === 'score') scoreField = f;
    });
    if (!keyField) keyField = subs[0] || null;
    if (!scoreField) scoreField = subs[subs.length - 1] || null;
    if (!keyField || !scoreField) return null;
    var valid = [];
    items.forEach(function (it) {
      if (!it || typeof it !== 'object') return;
      var key = String(it[keyField.name] == null ? '' : it[keyField.name]).trim();
      if (!key) return;
      var score = Number(it[scoreField.name]);
      if (isNaN(score)) score = 0;
      var max = typeof scoreField.max === 'number' && scoreField.max > 0 ? scoreField.max : 5;
      if (score < 0) score = 0;
      if (score > max) score = max;
      valid.push({ key: key, ratio: score / max });
    });
    if (valid.length < 3) return null;
    var ns = 'http://www.w3.org/2000/svg';
    var svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('class', 'editor-module-radar-svg');
    svg.setAttribute('viewBox', '-28 -28 296 296');
    svg.setAttribute('role', 'img');
    svg.setAttribute('aria-label', 'radar preview');
    var cx = 120, cy = 120, radius = 78;
    var n = valid.length;
    var angles = valid.map(function (_, i) { return -Math.PI / 2 + (2 * Math.PI * i) / n; });
    function point(angle, r) { return (cx + r * Math.cos(angle)).toFixed(1) + ',' + (cy + r * Math.sin(angle)).toFixed(1); }
    for (var ring = 1; ring <= 4; ring++) {
      var poly = document.createElementNS(ns, 'polygon');
      poly.setAttribute('class', 'editor-radar-ring');
      poly.setAttribute('points', angles.map(function (a) { return point(a, radius * ring / 4); }).join(' '));
      svg.appendChild(poly);
    }
    angles.forEach(function (a) {
      var line = document.createElementNS(ns, 'line');
      line.setAttribute('class', 'editor-radar-axis');
      line.setAttribute('x1', String(cx)); line.setAttribute('y1', String(cy));
      line.setAttribute('x2', (cx + radius * Math.cos(a)).toFixed(1));
      line.setAttribute('y2', (cy + radius * Math.sin(a)).toFixed(1));
      svg.appendChild(line);
    });
    var dataPoly = document.createElementNS(ns, 'polygon');
    dataPoly.setAttribute('class', 'editor-radar-data');
    dataPoly.setAttribute('points', valid.map(function (it, i) { return point(angles[i], radius * it.ratio); }).join(' '));
    svg.appendChild(dataPoly);
    valid.forEach(function (it, i) {
      var dot = document.createElementNS(ns, 'circle');
      dot.setAttribute('class', 'editor-radar-dot');
      dot.setAttribute('cx', (cx + radius * it.ratio * Math.cos(angles[i])).toFixed(1));
      dot.setAttribute('cy', (cy + radius * it.ratio * Math.sin(angles[i])).toFixed(1));
      dot.setAttribute('r', '3.2');
      svg.appendChild(dot);
      var label = document.createElementNS(ns, 'text');
      label.setAttribute('class', 'editor-radar-label');
      label.setAttribute('x', (cx + (radius + 16) * Math.cos(angles[i])).toFixed(1));
      label.setAttribute('y', (cy + (radius + 16) * Math.sin(angles[i])).toFixed(1));
      var cos = Math.cos(angles[i]);
      label.setAttribute('text-anchor', cos > 0.35 ? 'start' : (cos < -0.35 ? 'end' : 'middle'));
      label.setAttribute('dominant-baseline', 'middle');
      label.textContent = it.key.length > 10 ? it.key.slice(0, 10) + '…' : it.key;
      svg.appendChild(label);
    });
    return svg;
  }

  function renderModuleField(field, value, onChange, labels, compact) {
    var kind = field.kind;
    var wrap = moduleEl('div', 'editor-module-field is-kind-' + kind + (compact ? ' is-compact' : ''));
    if (!compact) {
      wrap.appendChild(moduleEl('label', 'editor-module-label', (field.label || field.name) + (field.required ? ' *' : '')));
    }
    if (kind === 'list') {
      var items = Array.isArray(value) ? value.slice() : [];
      var list = moduleEl('div', 'editor-module-list');
      var subFields = field.fields || [];
      var gridCols = ['20px'];
      subFields.forEach(function (sub) {
        gridCols.push((sub.kind === 'number' || sub.kind === 'scale') ? '78px' : 'minmax(0, 1fr)');
      });
      gridCols.push('30px');
      var gridStyle = gridCols.join(' ');
      var radarWrap = null;
      var radarEl = null;
      var updateRadar = function () {};
      if (field.preview === 'radar') {
        radarWrap = moduleEl('div', 'editor-module-preview');
        radarEl = moduleEl('div', 'editor-module-radar');
        radarWrap.appendChild(radarEl);
        updateRadar = function () {
          radarEl.innerHTML = '';
          var svg = moduleRadarSvg(field, items);
          if (svg) radarEl.appendChild(svg);
          else radarEl.appendChild(moduleEl('div', 'editor-module-radar-empty', labels.radarHint || 'At least 3 items to preview radar'));
        };
      }
      var draggingRow = null;
      var draw = function () {
        list.innerHTML = '';
        if (subFields.length > 0) {
          var head = moduleEl('div', 'editor-module-list-head');
          head.style.gridTemplateColumns = gridStyle;
          head.appendChild(moduleEl('div', 'editor-module-list-head-cell'));
          subFields.forEach(function (sub) {
            head.appendChild(moduleEl('div', 'editor-module-list-head-cell is-kind-' + sub.kind, (sub.label || sub.name) + (sub.required ? ' *' : '')));
          });
          head.appendChild(moduleEl('div', 'editor-module-list-head-cell'));
          list.appendChild(head);
        }
        items.forEach(function (item, idx) {
          var row = moduleEl('div', 'editor-module-list-row');
          row.style.gridTemplateColumns = gridStyle;
          row.setAttribute('data-row-index', String(idx));
          var handle = moduleEl('span', 'editor-module-row-drag');
          handle.setAttribute('draggable', 'true');
          handle.setAttribute('title', labels.drag || 'Drag to reorder');
          handle.setAttribute('aria-label', labels.drag || 'Drag to reorder');
          var ns = 'http://www.w3.org/2000/svg';
          var grip = document.createElementNS(ns, 'svg');
          grip.setAttribute('viewBox', '0 0 24 24');
          grip.setAttribute('width', '14'); grip.setAttribute('height', '14');
          grip.setAttribute('fill', 'none'); grip.setAttribute('stroke', 'currentColor');
          grip.setAttribute('stroke-width', '2'); grip.setAttribute('stroke-linecap', 'round');
          grip.setAttribute('aria-hidden', 'true');
          var gp = document.createElementNS(ns, 'path');
          gp.setAttribute('d', 'M4 7h16M4 12h16M4 17h16');
          grip.appendChild(gp);
          handle.appendChild(grip);
          handle.addEventListener('dragstart', function (ev) {
            draggingRow = row;
            row.classList.add('is-dragging');
            if (ev.dataTransfer) {
              ev.dataTransfer.effectAllowed = 'move';
              try { ev.dataTransfer.setData('text/plain', String(idx)); } catch (e) {}
            }
          });
          handle.addEventListener('dragend', function () {
            if (!draggingRow) return;
            draggingRow.classList.remove('is-dragging');
            var activeRow = draggingRow;
            draggingRow = null;
            var rows = list.querySelectorAll('.editor-module-list-row');
            var order = [];
            Array.prototype.forEach.call(rows, function (r) {
              var ri = parseInt(r.getAttribute('data-row-index'), 10);
              if (!isNaN(ri)) order.push(ri);
            });
            var changed = false;
            for (var k = 0; k < order.length; k++) if (order[k] !== k) { changed = true; break; }
            if (changed && order.length === items.length) {
              var next = [];
              order.forEach(function (ri) { next.push(items[ri]); });
              items = next;
              onChange(items.slice());
              draw();
            } else {
              activeRow.classList.remove('is-dragging');
            }
          });
          row.addEventListener('dragover', function (ev) {
            if (!draggingRow || draggingRow === row) return;
            ev.preventDefault();
            if (ev.dataTransfer) ev.dataTransfer.dropEffect = 'move';
            var rect = row.getBoundingClientRect();
            if (ev.clientY < rect.top + rect.height / 2) list.insertBefore(draggingRow, row);
            else list.insertBefore(draggingRow, row.nextSibling);
          });
          row.appendChild(handle);
          var fields = moduleEl('div', 'editor-module-list-fields');
          var obj = (item && typeof item === 'object' && !Array.isArray(item)) ? Object.assign({}, item) : moduleDefaults(subFields);
          subFields.forEach(function (sub) {
            fields.appendChild(renderModuleField(sub, obj[sub.name], function (v) {
              obj[sub.name] = v;
              items[idx] = obj;
              onChange(items.slice());
              updateRadar();
            }, labels, true));
          });
          row.appendChild(fields);
          var rm = moduleEl('button', 'editor-module-row-remove');
          rm.type = 'button';
          rm.title = labels.remove;
          rm.setAttribute('aria-label', labels.remove);
          rm.appendChild(moduleIcon('x'));
          rm.addEventListener('click', function () {
            items.splice(idx, 1);
            onChange(items.slice());
            draw();
          });
          row.appendChild(rm);
          list.appendChild(row);
        });
        var add = moduleEl('button', 'editor-module-add', '+ ' + labels.addItem);
        add.type = 'button';
        add.addEventListener('click', function () {
          if (field.max_items > 0 && items.length >= field.max_items) return;
          items.push(moduleDefaults(subFields));
          onChange(items.slice());
          draw();
        });
        list.appendChild(add);
        updateRadar();
      };
      draw();
      if (radarWrap) wrap.appendChild(radarWrap);
      wrap.appendChild(list);
    } else if (kind === 'group') {
      var obj = (value && typeof value === 'object' && !Array.isArray(value)) ? value : moduleDefaults(field.fields);
      var groupEl = moduleEl('div', 'editor-module-group');
      (field.fields || []).forEach(function (sub) {
        groupEl.appendChild(renderModuleField(sub, obj[sub.name], function (v) {
          obj = Object.assign({}, obj);
          obj[sub.name] = v;
          onChange(obj);
        }, labels, compact));
      });
      wrap.appendChild(groupEl);
    } else if (kind === 'toggle') {
      var input = moduleEl('input');
      input.type = 'checkbox';
      input.checked = !!value;
      input.addEventListener('change', function () { onChange(input.checked); });
      wrap.appendChild(input);
    } else if (kind === 'select') {
      var options = (field.options || []).slice();
      var initialValue = value == null ? '' : String(value);
      if (!initialValue && field.default_json) {
        try {
          var defVal = JSON.parse(field.default_json);
          if (defVal !== undefined && defVal !== null) initialValue = String(defVal);
        } catch (e) {}
      }
      var matchedOption = null;
      options.forEach(function (opt) {
        if (!matchedOption && String(opt.value) === initialValue) matchedOption = opt;
      });
      if (!matchedOption && options.length > 0) matchedOption = options[0];
      var selectedValue = matchedOption ? String(matchedOption.value) : initialValue;
      var selectedLabel = matchedOption ? (matchedOption.label || matchedOption.value) : '—';
      var selectRoot = moduleEl('details', 'group relative w-full text-left [&>summary::-webkit-details-marker]:hidden [&_[data-select-list]>*]:block [&_[data-select-list]>*]:w-full');
      selectRoot.setAttribute('data-slot', 'select');
      selectRoot.setAttribute('data-andvari-select', '1');
      selectRoot.setAttribute('data-andvari-popover', '1');
      var summary = moduleEl('summary', 'flex h-9 w-full items-center justify-between whitespace-nowrap rounded-md border border-input bg-transparent px-3 py-2 text-sm shadow-sm ring-offset-background placeholder:text-muted-foreground focus:outline-none focus:ring-1 focus:ring-ring disabled:cursor-not-allowed disabled:opacity-50');
      summary.setAttribute('data-slot', 'select-trigger');
      summary.setAttribute('data-select-trigger', '1');
      summary.setAttribute('aria-haspopup', 'listbox');
      summary.setAttribute('aria-expanded', 'false');
      var labelEl = moduleEl('span', '', selectedLabel);
      labelEl.setAttribute('data-select-label', '1');
      summary.appendChild(labelEl);
      var ns = 'http://www.w3.org/2000/svg';
      var chev = document.createElementNS(ns, 'svg');
      chev.setAttribute('class', 'icon icon-sm opacity-50');
      chev.setAttribute('aria-hidden', 'true');
      chev.setAttribute('viewBox', '0 0 24 24');
      chev.setAttribute('fill', 'none');
      chev.setAttribute('stroke', 'currentColor');
      chev.setAttribute('stroke-width', '2');
      chev.setAttribute('stroke-linecap', 'round');
      chev.setAttribute('stroke-linejoin', 'round');
      var path = document.createElementNS(ns, 'path');
      path.setAttribute('d', 'm6 9 6 6 6-6');
      chev.appendChild(path);
      summary.appendChild(chev);
      selectRoot.appendChild(summary);
      var content = moduleEl('div', 'absolute left-0 z-50 mt-1 w-full min-w-[8rem] rounded-md border border-border bg-popover p-1 text-popover-foreground shadow-md outline-none');
      content.setAttribute('data-slot', 'select-content');
      content.setAttribute('data-select-content', '1');
      var listEl = moduleEl('div', 'max-h-[260px] overflow-y-auto p-1');
      listEl.setAttribute('data-slot', 'select-list');
      listEl.setAttribute('data-select-list', '1');
      listEl.setAttribute('role', 'listbox');
      options.forEach(function (opt) {
        var selected = String(opt.value) === selectedValue;
        var item = moduleEl('div', 'relative flex w-full cursor-pointer select-none items-center rounded-sm py-1.5 pl-8 pr-2 text-sm outline-none hover:bg-accent hover:text-accent-foreground focus:bg-accent focus:text-accent-foreground');
        item.setAttribute('data-slot', 'select-item');
        item.setAttribute('data-select-item', '1');
        item.setAttribute('data-state', selected ? 'selected' : 'unselected');
        item.setAttribute('data-value', String(opt.value));
        item.setAttribute('data-label', opt.label || opt.value);
        item.setAttribute('role', 'option');
        item.setAttribute('tabindex', '-1');
        item.setAttribute('aria-selected', selected ? 'true' : 'false');
        var check = moduleEl('span', 'andvari-select-check absolute left-2 h-4 w-4 inline-flex items-center justify-center opacity-0 pointer-events-none' + (selected ? ' opacity-100' : ''));
        check.setAttribute('aria-hidden', 'true');
        var checkSvg = document.createElementNS(ns, 'svg');
        checkSvg.setAttribute('class', 'icon icon-sm');
        checkSvg.setAttribute('viewBox', '0 0 24 24');
        checkSvg.setAttribute('fill', 'none');
        checkSvg.setAttribute('stroke', 'currentColor');
        checkSvg.setAttribute('stroke-width', '2');
        checkSvg.setAttribute('stroke-linecap', 'round');
        checkSvg.setAttribute('stroke-linejoin', 'round');
        var checkPath = document.createElementNS(ns, 'path');
        checkPath.setAttribute('d', 'M20 6 9 17l-5-5');
        checkSvg.appendChild(checkPath);
        check.appendChild(checkSvg);
        item.appendChild(check);
        item.appendChild(moduleEl('span', '', opt.label || opt.value));
        listEl.appendChild(item);
      });
      content.appendChild(listEl);
      selectRoot.appendChild(content);
      var hiddenInput = moduleEl('input');
      hiddenInput.type = 'hidden';
      hiddenInput.setAttribute('data-select-value', '1');
      hiddenInput.value = selectedValue;
      hiddenInput.addEventListener('change', function () { onChange(hiddenInput.value); });
      selectRoot.appendChild(hiddenInput);
      selectRoot.addEventListener('toggle', function () {
        summary.setAttribute('aria-expanded', selectRoot.open ? 'true' : 'false');
      });
      wrap.appendChild(selectRoot);
    } else if (kind === 'textarea') {
      var ta = moduleEl('textarea', 'editor-module-input');
      ta.rows = 3;
      ta.value = value == null ? '' : String(value);
      ta.addEventListener('input', function () { onChange(ta.value); });
      wrap.appendChild(ta);
    } else if (kind === 'number' || kind === 'scale') {
      var num = moduleEl('input', 'editor-module-input');
      num.type = 'number';
      num.inputMode = 'decimal';
      var bounds = moduleNumberBounds(field);
      if (bounds.min !== null) num.min = String(bounds.min);
      if (bounds.max !== null) num.max = String(bounds.max);
      if (typeof field.step === 'number' && field.step > 0) num.step = String(field.step);
      num.value = value == null ? '' : String(value);
      var lastValid = value == null ? 0 : Number(value);
      if (isNaN(lastValid)) lastValid = bounds.min !== null ? bounds.min : 0;
      var applyNumber = function (clamp) {
        var raw = num.value;
        if (raw === '') {
          if (clamp) {
            var emptyVal = bounds.min !== null ? bounds.min : 0;
            if (bounds.min !== null || bounds.max !== null) num.value = String(emptyVal);
            lastValid = emptyVal;
            onChange(emptyVal);
          }
          return;
        }
        var n = parseFloat(raw);
        if (isNaN(n)) {
          if (clamp) { num.value = String(lastValid); onChange(lastValid); }
          return;
        }
        if (bounds.min !== null && n < bounds.min) n = bounds.min;
        if (bounds.max !== null && n > bounds.max) n = bounds.max;
        if (String(n) !== raw) {
          // Preserve decimal-in-progress like "5." / "0." when still in range.
          if (!(raw === String(n) + '.' || raw === String(n) + '.0')) num.value = String(n);
        }
        lastValid = n;
        onChange(n);
      };
      num.addEventListener('keydown', function (ev) {
        if (ev.key === 'e' || ev.key === 'E' || ev.key === '+' || ev.key === '-') ev.preventDefault();
      });
      num.addEventListener('input', function () { applyNumber(true); });
      num.addEventListener('change', function () { applyNumber(true); });
      num.addEventListener('blur', function () { applyNumber(true); });
      wrap.appendChild(num);
    } else {
      var text = moduleEl('input', 'editor-module-input');
      text.type = kind === 'image' ? 'url' : 'text';
      text.value = value == null ? '' : String(value);
      text.addEventListener('input', function () { onChange(text.value); });
      wrap.appendChild(text);
    }
    return wrap;
  }

  function initEditorModuleForm(form, root) {
    var idField = form ? form.querySelector('input[name="id"]') : null;
    var initialStoryId = root.getAttribute('data-story-id') || '';
    if (!initialStoryId && idField) initialStoryId = idField.value || '';
    function currentStoryId() {
      var sid = root.getAttribute('data-story-id') || '';
      if (!sid && idField) sid = idField.value || '';
      return String(sid || '').trim();
    }
    var list = root.querySelector('[data-editor-modules-list]');
    var picker = root.querySelector('[data-editor-modules-picker]');
    if (!list) return;
    list.innerHTML = '';
    if (picker) picker.innerHTML = '';
    var labels = {
      save: root.getAttribute('data-label-save') || 'Save module',
      del: root.getAttribute('data-label-delete') || 'Delete module',
      addItem: root.getAttribute('data-label-add-item') || 'Add item',
      remove: root.getAttribute('data-label-remove') || 'Remove',
      saved: root.getAttribute('data-label-saved') || 'Module saved.',
      saving: root.getAttribute('data-label-saving') || 'Saving…',
      addModule: root.getAttribute('data-label-add-module') || 'Add module',
      added: root.getAttribute('data-label-added') || 'Added',
      available: root.getAttribute('data-label-available') || 'Available modules',
      enabled: root.getAttribute('data-label-enabled') || 'Enabled',
      disabled: root.getAttribute('data-label-disabled') || 'Disabled',
      drag: root.getAttribute('data-label-drag') || 'Drag to reorder',
      radarHint: root.getAttribute('data-label-radar-hint') || 'At least 3 items to preview radar'
    };
    var added = {};
    var cards = {};
    var defs = [];

    function renderPicker() {
      if (!picker) return;
      picker.innerHTML = '';
      if (!defs.length) return;
      picker.appendChild(moduleEl('div', 'editor-module-picker-head', labels.available));
      var listEl = moduleEl('div', 'editor-module-picker-list');
      defs.forEach(function (def) {
        var item = moduleEl('div', 'editor-module-picker-item' + (added[def.id] ? ' is-added' : ''));
        item.appendChild(moduleEl('span', 'editor-module-picker-name', def.name || def.id));
        var btn = moduleEl('button', 'editor-module-picker-add', added[def.id] ? labels.added : '+ ' + labels.addModule);
        btn.type = 'button';
        btn.disabled = !!added[def.id];
        if (!added[def.id]) {
          btn.addEventListener('click', function () {
            if (added[def.id]) return;
            addCard(def, null);
          });
        }
        item.appendChild(btn);
        listEl.appendChild(item);
      });
      picker.appendChild(listEl);
    }

    function buildCard(def, existing) {
      var card = moduleEl('article', 'editor-module-card');
      var saveTimer = null;
      var saving = false;
      var saveQueued = false;
      var cardStatus = null;
      var scheduleModuleSave = function () {
        if (!cardStatus) return;
        cardStatus.textContent = '';
        if (saveTimer) clearTimeout(saveTimer);
        saveTimer = setTimeout(saveModuleNow, 650);
      };
      var saveModuleNow = function () {
        if (saving) { saveQueued = true; return; }
        if (!cardStatus) return;
        var sid = currentStoryId();
        if (!sid) {
          card.__pendingSave = saveModuleNow;
          if (typeof scheduleAutosave === 'function' && form) scheduleAutosave(form);
          return;
        }
        card.__pendingSave = null;
        saving = true;
        cardStatus.textContent = labels.saving;
        var params = new URLSearchParams();
        params.set('intent', 'save');
        params.set('story_id', sid);
        params.set('id', existing && existing.id ? existing.id : '');
        params.set('host', 'attachment');
        params.set('module_type', def.id);
        params.set('placement', (existing && existing.placement) || (def.placements && def.placements[0]) || 'sidebar');
        params.set('schema_version', String(def.schema_version || 1));
        params.set('position', String(existing && existing.position != null ? existing.position : 0));
        params.set('disabled', disabledState ? '1' : '0');
        params.set('data_json', JSON.stringify(state));
        fetch('/api/story-modules', {
          method: 'POST',
          credentials: 'same-origin',
          headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
          body: params.toString()
        }).then(function (r) { return r.json(); }).then(function (res) {
          saving = false;
          if (!res || !res.ok) {
            cardStatus.textContent = (res && res.error) || 'Error';
            if (saveQueued) { saveQueued = false; scheduleModuleSave(); }
            return;
          }
          if (res.id) {
            existing = existing || {};
            existing.id = res.id;
            card.setAttribute('data-module-id', res.id);
            if (delBtn) delBtn.style.display = '';
          }
          cardStatus.textContent = labels.saved;
          if (saveQueued) { saveQueued = false; saveModuleNow(); }
          else if (typeof scheduleAutosave === 'function' && form) scheduleAutosave(form);
        }).catch(function () {
          saving = false;
          cardStatus.textContent = 'Error';
          if (saveQueued) { saveQueued = false; scheduleModuleSave(); }
        });
      };
      if (existing && existing.id) card.setAttribute('data-module-id', existing.id);
      card.setAttribute('data-module-type', def.id);
      var disabledState = !!(existing && existing.disabled);
      var head = moduleEl('div', 'editor-module-head');
      var headTitle = moduleEl('div', 'editor-module-head-title');
      headTitle.appendChild(moduleEl('h3', 'editor-module-title', def.name || def.id));
      headTitle.appendChild(moduleEl('code', 'editor-module-type', def.id));
      head.appendChild(headTitle);
      var toggleLabel = moduleEl('label', 'editor-module-toggle group inline-flex items-center gap-2');
      toggleLabel.setAttribute('data-slot', 'switch');
      toggleLabel.setAttribute('data-state', disabledState ? 'unchecked' : 'checked');
      var toggle = moduleEl('input', 'peer sr-only');
      toggle.type = 'checkbox';
      toggle.setAttribute('role', 'switch');
      toggle.checked = !disabledState;
      toggleLabel.appendChild(toggle);
      var toggleTrack = moduleEl('span', 'andvari-switch-track peer inline-flex h-5 w-9 shrink-0 cursor-pointer items-center rounded-full border-2 border-transparent bg-input shadow-sm transition-colors group-data-[state=checked]:bg-primary peer-focus-visible:ring-2 peer-focus-visible:ring-ring peer-focus-visible:ring-offset-2 peer-disabled:cursor-not-allowed peer-disabled:opacity-50');
      toggleTrack.setAttribute('data-slot', 'switch-track');
      var toggleThumb = moduleEl('span', 'andvari-switch-thumb pointer-events-none block h-4 w-4 rounded-full bg-background shadow-lg ring-0 transition-transform group-data-[state=checked]:translate-x-4');
      toggleThumb.setAttribute('data-slot', 'switch-thumb');
      toggleTrack.appendChild(toggleThumb);
      toggleLabel.appendChild(toggleTrack);
      var toggleText = moduleEl('span', '', disabledState ? labels.disabled : labels.enabled);
      toggleLabel.appendChild(toggleText);
      head.appendChild(toggleLabel);
      card.appendChild(head);
      if (disabledState) card.classList.add('is-disabled');
      var state = moduleDefaults(def.fields);
      if (existing && existing.data_json) {
        try {
          var parsed = JSON.parse(existing.data_json);
          if (parsed && typeof parsed === 'object') Object.keys(parsed).forEach(function (k) { state[k] = parsed[k]; });
        } catch (e) {}
      } else if (def.fields && def.fields.length === 1 && def.fields[0].kind === 'list') {
        state[def.fields[0].name] = [moduleDefaults(def.fields[0].fields)];
      }
      var body = moduleEl('div', 'editor-module-fields');
      (def.fields || []).forEach(function (f) {
        body.appendChild(renderModuleField(f, state[f.name], function (v) {
          state[f.name] = v;
          scheduleModuleSave();
        }, labels));
      });
      card.appendChild(body);
      var actions = moduleEl('div', 'editor-module-actions');
      var delBtn = moduleEl('button', 'editor-module-delete', labels.del);
      delBtn.type = 'button';
      if (!existing || !existing.id) delBtn.style.display = 'none';
      var status = moduleEl('span', 'editor-module-status', '');
      cardStatus = status;
      actions.appendChild(delBtn);
      actions.appendChild(status);
      card.appendChild(actions);

      toggle.addEventListener('change', function () {
        var nextDisabled = !toggle.checked;
        toggleLabel.setAttribute('data-state', nextDisabled ? 'unchecked' : 'checked');
        toggleText.textContent = nextDisabled ? labels.disabled : labels.enabled;
        card.classList.toggle('is-disabled', nextDisabled);
        disabledState = nextDisabled;
        if (!existing || !existing.id) { scheduleModuleSave(); return; }
        var params = new URLSearchParams();
        params.set('intent', 'disabled');
        params.set('story_id', currentStoryId());
        params.set('id', existing.id);
        params.set('disabled', nextDisabled ? '1' : '0');
        fetch('/api/story-modules', {
          method: 'POST',
          credentials: 'same-origin',
          headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
          body: params.toString()
        }).then(function (r) { return r.json(); }).then(function (res) {
          if (!res || !res.ok) {
            disabledState = !nextDisabled;
            toggle.checked = !nextDisabled;
            toggleLabel.setAttribute('data-state', disabledState ? 'unchecked' : 'checked');
            toggleText.textContent = disabledState ? labels.disabled : labels.enabled;
            card.classList.toggle('is-disabled', disabledState);
            status.textContent = (res && res.error) || 'Error';
          } else {
            status.textContent = nextDisabled ? labels.disabled : labels.enabled;
            if (typeof scheduleAutosave === 'function' && form) scheduleAutosave(form);
          }
        }).catch(function () {
          disabledState = !nextDisabled;
          toggle.checked = !nextDisabled;
          toggleLabel.setAttribute('data-state', disabledState ? 'unchecked' : 'checked');
          toggleText.textContent = disabledState ? labels.disabled : labels.enabled;
          card.classList.toggle('is-disabled', disabledState);
          status.textContent = 'Error';
        });
      });


      delBtn.addEventListener('click', function () {
        if (!existing || !existing.id) {
          if (saveTimer) clearTimeout(saveTimer);
          card.remove();
          delete added[def.id];
          delete cards[def.id];
          renderPicker();
          return;
        }
        if (!window.confirm(labels.del + '?')) return;
        var params = new URLSearchParams();
        params.set('intent', 'delete');
        params.set('story_id', currentStoryId());
        params.set('id', existing.id);
        fetch('/api/story-modules', {
          method: 'POST',
          credentials: 'same-origin',
          headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
          body: params.toString()
        }).then(function (r) { return r.json(); }).then(function (res) {
          if (!res || !res.ok) { status.textContent = (res && res.error) || 'Error'; return; }
          if (saveTimer) clearTimeout(saveTimer);
          card.remove();
          delete added[def.id];
          delete cards[def.id];
          renderPicker();
          if (typeof scheduleAutosave === 'function' && form) scheduleAutosave(form);
        }).catch(function () { status.textContent = 'Error'; });
      });

      card.__saveNow = saveModuleNow;
      card.__retrySave = function () {
        if (card.__pendingSave) {
          var fn = card.__pendingSave;
          card.__pendingSave = null;
          fn();
        }
      };
      return card;
    }

    function addCard(def, existing) {
      if (!def || added[def.id]) return null;
      var card = buildCard(def, existing);
      added[def.id] = true;
      cards[def.id] = card;
      list.appendChild(card);
      renderPicker();
      return card;
    }

    fetch('/api/story-modules?story_id=' + encodeURIComponent(currentStoryId()), { credentials: 'same-origin' })
      .then(function (r) { return r.json(); })
      .then(function (data) {
        if (!data || !data.ok) return;
        if (!root.isConnected || !root.__editorModulesReady) return;
        defs = data.definitions || [];
        var mods = data.modules || [];
        if (!defs.length) { root.style.display = 'none'; return; }
        mods.forEach(function (mod) {
          var def = null;
          for (var i = 0; i < defs.length; i++) if (defs[i].id === mod.module_type) { def = defs[i]; break; }
          if (def && !added[def.id]) addCard(def, mod);
        });
        defs.forEach(function (def) {
          if (!def || !def.default_enabled || added[def.id]) return;
          var card = addCard(def, null);
          if (card && typeof card.__saveNow === 'function') setTimeout(card.__saveNow, 80);
        });
        renderPicker();
      }).catch(function () {});
  }

  document.addEventListener('huginn:editor-id', function () {
    document.querySelectorAll('.editor-module-card').forEach(function (card) {
      if (typeof card.__retrySave === 'function') card.__retrySave();
    });
  });

  function initEditorModules() {
    document.querySelectorAll('[data-editor-modules]').forEach(function (root) {
      var form = root.closest('form[data-editor-form]') || document.querySelector('form[data-editor-form]');
      if (!form) return;
      if (root.isConnected && root.__editorModulesReady) return;
      root.__editorModulesReady = true;
      initEditorModuleForm(form, root);
    });
  }

  var modulesScanScheduled = false;
  function scheduleInitEditorModules() {
    if (modulesScanScheduled) return;
    modulesScanScheduled = true;
    var flush = function () { modulesScanScheduled = false; initEditorModules(); };
    if (typeof window.requestAnimationFrame === 'function') window.requestAnimationFrame(flush);
    else setTimeout(flush, 0);
  }
  document.addEventListener('huginn:navigate', scheduleInitEditorModules);
  if (typeof MutationObserver === 'function') {
    try {
      new MutationObserver(scheduleInitEditorModules).observe(document.documentElement || document, { childList: true, subtree: true });
    } catch (e) {}
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', initEditorModules);
  else initEditorModules();
