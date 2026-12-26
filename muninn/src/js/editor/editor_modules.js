  // -------------------------------------------------------------------------
  // Extension story modules (sidebar attachments) editor
  // -------------------------------------------------------------------------
  function moduleDefaults(fields) {
    var out = {};
    (fields || []).forEach(function (f) { out[f.name] = moduleFieldDefault(f); });
    return out;
  }

  function moduleFieldDefault(field) {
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

  function renderModuleField(field, value, onChange, labels, compact) {
    var kind = field.kind;
    var wrap = moduleEl('div', 'editor-module-field is-kind-' + kind + (compact ? ' is-compact' : ''));
    if (!compact) {
      var lab = moduleEl('label', 'editor-module-label', (field.label || field.name) + (field.required ? ' *' : ''));
      wrap.appendChild(lab);
    }
    if (kind === 'list') {
      var items = Array.isArray(value) ? value.slice() : [];
      var list = moduleEl('div', 'editor-module-list');
      var subFields = field.fields || [];
      var gridCols = subFields.map(function (sub) {
        return (sub.kind === 'number' || sub.kind === 'scale') ? '78px' : 'minmax(0, 1fr)';
      });
      gridCols.push('30px');
      var gridStyle = gridCols.join(' ');
      var draw = function () {
        list.innerHTML = '';
        if (subFields.length > 0) {
          var head = moduleEl('div', 'editor-module-list-head');
          head.style.gridTemplateColumns = gridStyle;
          subFields.forEach(function (sub) {
            head.appendChild(moduleEl('div', 'editor-module-list-head-cell is-kind-' + sub.kind, (sub.label || sub.name) + (sub.required ? ' *' : '')));
          });
          head.appendChild(moduleEl('div', 'editor-module-list-head-cell'));
          list.appendChild(head);
        }
        items.forEach(function (item, idx) {
          var row = moduleEl('div', 'editor-module-list-row');
          row.style.gridTemplateColumns = gridStyle;
          var fields = moduleEl('div', 'editor-module-list-fields');
          var obj = (item && typeof item === 'object' && !Array.isArray(item)) ? Object.assign({}, item) : moduleDefaults(field.fields);
          subFields.forEach(function (sub) {
            fields.appendChild(renderModuleField(sub, obj[sub.name], function (v) {
              obj[sub.name] = v;
              items[idx] = obj;
              onChange(items.slice());
            }, labels, true));
          });
          row.appendChild(fields);
          var rm = moduleEl('button', 'editor-module-row-remove', '×');
          rm.type = 'button';
          rm.title = labels.remove;
          rm.setAttribute('aria-label', labels.remove);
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
          items.push(moduleDefaults(field.fields));
          onChange(items.slice());
          draw();
        });
        list.appendChild(add);
      };
      draw();
      wrap.appendChild(list);
    } else if (kind === 'group') {
      var obj = (value && typeof value === 'object' && !Array.isArray(value)) ? value : moduleDefaults(field.fields);
      var groupEl = moduleEl('div', 'editor-module-group');
      (field.fields || []).forEach(function (sub) {
        groupEl.appendChild(renderModuleField(sub, obj[sub.name], function (v) {
          obj = Object.assign({}, obj);
          obj[sub.name] = v;
          onChange(obj);
        }, labels));
      });
      wrap.appendChild(groupEl);
    } else if (kind === 'toggle') {
      var input = moduleEl('input');
      input.type = 'checkbox';
      input.checked = !!value;
      input.addEventListener('change', function () { onChange(input.checked); });
      wrap.appendChild(input);
    } else if (kind === 'select') {
      var sel = moduleEl('select', 'editor-module-input');
      (field.options || []).forEach(function (opt) {
        var o = moduleEl('option', '', opt.label || opt.value);
        o.value = opt.value;
        if (String(value || '') === String(opt.value)) o.selected = true;
        sel.appendChild(o);
      });
      sel.addEventListener('change', function () { onChange(sel.value); });
      wrap.appendChild(sel);
    } else if (kind === 'textarea') {
      var ta = moduleEl('textarea', 'editor-module-input');
      ta.rows = 3;
      ta.value = value == null ? '' : String(value);
      ta.addEventListener('input', function () { onChange(ta.value); });
      wrap.appendChild(ta);
    } else if (kind === 'number' || kind === 'scale') {
      var num = moduleEl('input', 'editor-module-input');
      num.type = 'number';
      if (typeof field.min === 'number' && (field.min !== 0 || kind === 'scale')) num.min = String(field.min);
      if (typeof field.max === 'number' && (field.max !== 0 || kind === 'scale')) num.max = String(field.max);
      if (typeof field.step === 'number' && field.step > 0) num.step = String(field.step);
      num.value = value == null ? '' : String(value);
      num.addEventListener('input', function () {
        var n = parseFloat(num.value);
        onChange(isNaN(n) ? 0 : n);
      });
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
    var storyId = root.getAttribute('data-story-id') || '';
    var idField = form.querySelector('input[name="id"]');
    if (!storyId && idField) storyId = idField.value || '';
    if (!storyId) return;
    var list = root.querySelector('[data-editor-modules-list]');
    if (!list) return;
    var labels = {
      save: root.getAttribute('data-label-save') || 'Save module',
      del: root.getAttribute('data-label-delete') || 'Delete module',
      addItem: root.getAttribute('data-label-add-item') || 'Add item',
      remove: root.getAttribute('data-label-remove') || 'Remove',
      saved: root.getAttribute('data-label-saved') || 'Module saved.',
      saving: root.getAttribute('data-label-saving') || 'Saving…'
    };
    fetch('/api/story-modules?story_id=' + encodeURIComponent(storyId), { credentials: 'same-origin' })
      .then(function (r) { return r.json(); })
      .then(function (data) {
        if (!data || !data.ok) return;
        var defs = data.definitions || [];
        var mods = data.modules || [];
        if (!defs.length) { root.style.display = 'none'; return; }
        list.innerHTML = '';
        defs.forEach(function (def) {
          var existing = null;
          for (var i = 0; i < mods.length; i++) if (mods[i].module_type === def.id) { existing = mods[i]; break; }
          var card = moduleEl('article', 'editor-module-card');
          if (existing && existing.id) card.setAttribute('data-module-id', existing.id);
          card.setAttribute('data-module-type', def.id);
          var head = moduleEl('div', 'editor-module-head');
          head.appendChild(moduleEl('h3', 'editor-module-title', def.name || def.id));
          head.appendChild(moduleEl('code', 'editor-module-type', def.id));
          card.appendChild(head);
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
            body.appendChild(renderModuleField(f, state[f.name], function (v) { state[f.name] = v; }, labels));
          });
          card.appendChild(body);
          var actions = moduleEl('div', 'editor-module-actions');
          var saveBtn = moduleEl('button', 'editor-module-save', labels.save);
          saveBtn.type = 'button';
          var delBtn = moduleEl('button', 'editor-module-delete', labels.del);
          delBtn.type = 'button';
          if (!existing || !existing.id) delBtn.style.display = 'none';
          var status = moduleEl('span', 'editor-module-status', '');
          actions.appendChild(saveBtn);
          actions.appendChild(delBtn);
          actions.appendChild(status);
          card.appendChild(actions);
          saveBtn.addEventListener('click', function () {
            saveBtn.disabled = true;
            status.textContent = labels.saving;
            var params = new URLSearchParams();
            params.set('intent', 'save');
            params.set('story_id', String(storyId));
            params.set('id', existing && existing.id ? existing.id : '');
            params.set('host', 'attachment');
            params.set('module_type', def.id);
            params.set('placement', (existing && existing.placement) || (def.placements && def.placements[0]) || 'sidebar');
            params.set('schema_version', String(def.schema_version || 1));
            params.set('position', String(existing && existing.position != null ? existing.position : 0));
            params.set('data_json', JSON.stringify(state));
            fetch('/api/story-modules', {
              method: 'POST',
              credentials: 'same-origin',
              headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
              body: params.toString()
            }).then(function (r) { return r.json(); }).then(function (res) {
              saveBtn.disabled = false;
              if (!res || !res.ok) { status.textContent = (res && res.error) || 'Error'; return; }
              if (res.id) {
                existing = existing || {};
                existing.id = res.id;
                card.setAttribute('data-module-id', res.id);
                delBtn.style.display = '';
              }
              status.textContent = labels.saved;
            }).catch(function () { saveBtn.disabled = false; status.textContent = 'Error'; });
          });
          delBtn.addEventListener('click', function () {
            if (!existing || !existing.id) return;
            if (!window.confirm(labels.del + '?')) return;
            var params = new URLSearchParams();
            params.set('intent', 'delete');
            params.set('story_id', String(storyId));
            params.set('id', existing.id);
            fetch('/api/story-modules', {
              method: 'POST',
              credentials: 'same-origin',
              headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
              body: params.toString()
            }).then(function (r) { return r.json(); }).then(function (res) {
              if (!res || !res.ok) { status.textContent = (res && res.error) || 'Error'; return; }
              state = moduleDefaults(def.fields);
              card.remove();
            }).catch(function () { status.textContent = 'Error'; });
          });
          list.appendChild(card);
        });
      }).catch(function () {});
  }

  function initEditorModules() {
    document.querySelectorAll('[data-editor-modules]').forEach(function (root) {
      var form = root.closest('form[data-editor-form]') || document.querySelector('form[data-editor-form]');
      if (!form) return;
      initEditorModuleForm(form, root);
    });
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', initEditorModules);
  else initEditorModules();
