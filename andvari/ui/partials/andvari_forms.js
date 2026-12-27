  /* ---- Command / Combobox filtering + keyboard navigation ---- */
  function filterItems(root, query, itemSelector, groupSelector) {
    var q = String(query || '').trim().toLowerCase();
    var items = Array.prototype.slice.call(root.querySelectorAll(itemSelector));
    var visible = [];
    items.forEach(function (el) {
      var text = (el.textContent || '').toLowerCase();
      var match = q.length === 0 || text.indexOf(q) >= 0;
      el.style.display = match ? '' : 'none';
      el.classList.remove('bg-accent', 'text-accent-foreground');
      if (el.setAttribute) el.setAttribute('aria-selected', 'false');
      if (match) visible.push(el);
    });
    if (groupSelector) {
      root.querySelectorAll(groupSelector).forEach(function (group) {
        var has = Array.prototype.some.call(group.querySelectorAll(itemSelector), function (el) {
          return el.style.display !== 'none';
        });
        group.style.display = has ? '' : 'none';
      });
    }
    return visible;
  }

  function setActiveItem(items, index) {
    items.forEach(function (el, i) {
      var on = i === index;
      el.classList.toggle('bg-accent', on);
      el.classList.toggle('text-accent-foreground', on);
      if (el.setAttribute) el.setAttribute('aria-selected', on ? 'true' : 'false');
    });
  }

  function initCommand(root) {
    if (root.dataset.commandBound === '1') return;
    root.dataset.commandBound = '1';
    var input = root.querySelector('[data-andvari-command-input]');
    var empty = root.querySelector('[data-andvari-command-empty]');
    var items = [];
    var active = -1;
    function refresh() {
      items = filterItems(root, input ? input.value : '', '[data-command-item]', '[data-command-group]');
      active = items.length > 0 ? 0 : -1;
      if (active >= 0) setActiveItem(items, active);
      if (empty) empty.style.display = items.length > 0 ? 'none' : 'block';
    }
    if (input) {
      input.addEventListener('input', refresh);
      input.addEventListener('keydown', function (ev) {
        if (ev.key === 'ArrowDown' || ev.key === 'ArrowUp') {
          ev.preventDefault();
          if (items.length === 0) return;
          active = (active + (ev.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length;
          setActiveItem(items, active);
          if (items[active].scrollIntoView) items[active].scrollIntoView({ block: 'nearest' });
        } else if (ev.key === 'Enter') {
          ev.preventDefault();
          if (active >= 0 && items[active]) items[active].click();
        } else if (ev.key === 'Escape') {
          input.value = '';
          refresh();
        }
      });
    }
    root.querySelectorAll('[data-command-item]').forEach(function (el) {
      el.addEventListener('mouseenter', function () {
        var idx = items.indexOf(el);
        if (idx >= 0) { active = idx; setActiveItem(items, active); }
      });
    });
    refresh();
  }

  function initCombobox(root) {
    if (root.dataset.comboboxBound === '1') return;
    root.dataset.comboboxBound = '1';
    var input = root.querySelector('[data-combobox-input]');
    var hidden = root.querySelector('[data-combobox-value]');
    var label = root.querySelector('[data-combobox-label]');
    var empty = root.querySelector('[data-combobox-empty]');
    var multiple = root.getAttribute('data-multiple') === '1';
    var emptyLabel = root.getAttribute('data-placeholder') || (label ? label.textContent : '');
    var items = [];
    var active = -1;
    var selected = [];
    if (multiple && hidden && hidden.value) {
      selected = hidden.value.split(',').map(function (v) { return v.trim(); }).filter(function (v) { return v.length > 0; });
    }
    function refresh() {
      items = filterItems(root, input ? input.value : '', '[data-combobox-item]');
      active = items.length > 0 ? 0 : -1;
      if (active >= 0) setActiveItem(items, active);
      if (empty) empty.style.display = items.length > 0 ? 'none' : 'block';
    }
    function itemLabel(el) {
      return el.getAttribute('data-label') || (el.textContent || '').trim();
    }
    function itemValue(el) {
      var v = el.getAttribute('data-value');
      return v === null ? itemLabel(el) : v;
    }
    if (multiple) {
      root.querySelectorAll('[data-combobox-item]').forEach(function (it) {
        if (!it.hasAttribute('data-label')) it.setAttribute('data-label', (it.textContent || '').trim());
        var check = document.createElement('span');
        check.className = 'andvari-combobox-check';
        check.textContent = '✓';
        check.style.marginLeft = 'auto';
        check.style.fontWeight = '700';
        check.style.opacity = '0';
        it.appendChild(check);
        it.__comboboxCheck = check;
        it.setAttribute('role', 'option');
      });
    }
    function selectedLabels() {
      return selected.map(function (value) {
        var found = null;
        root.querySelectorAll('[data-combobox-item]').forEach(function (it) {
          if (found) return;
          if (itemValue(it) === value) found = itemLabel(it);
        });
        return found || value;
      });
    }
    function syncMulti(dispatch) {
      if (hidden) hidden.value = selected.join(',');
      if (label) label.textContent = selected.length > 0 ? selectedLabels().join(', ') : emptyLabel;
      root.querySelectorAll('[data-combobox-item]').forEach(function (it) {
        var isSelected = selected.indexOf(itemValue(it)) >= 0;
        it.classList.toggle('is-selected', isSelected);
        it.setAttribute('aria-selected', isSelected ? 'true' : 'false');
        if (it.__comboboxCheck) it.__comboboxCheck.style.opacity = isSelected ? '1' : '0';
      });
      if (dispatch && hidden) {
        hidden.dispatchEvent(new Event('input', { bubbles: true }));
        hidden.dispatchEvent(new Event('change', { bubbles: true }));
      }
    }
    if (!multiple && hidden && label) {
      var currentItem = null;
      root.querySelectorAll('[data-combobox-item]').forEach(function (it) {
        if (currentItem) return;
        if (itemValue(it) === hidden.value) currentItem = it;
      });
      if (currentItem) label.textContent = itemLabel(currentItem);
    }
    function selectItem(el) {
      if (!el) return;
      var value = itemValue(el);
      if (multiple) {
        if (value === '' || value === 'all') {
          selected = [];
        } else {
          var idx = selected.indexOf(value);
          if (idx >= 0) selected.splice(idx, 1);
          else selected.push(value);
        }
        syncMulti(true);
        return;
      }
      if (hidden) hidden.value = value;
      if (label) label.textContent = itemLabel(el);
      items.forEach(function (it) { it.classList.remove('font-semibold'); });
      el.classList.add('font-semibold');
      root.removeAttribute('open');
      if (hidden) {
        try { hidden.dispatchEvent(new Event('change', { bubbles: true })); } catch (e) {}
      }
    }
    if (input) {
      input.addEventListener('input', refresh);
      input.addEventListener('keydown', function (ev) {
        if (ev.key === 'ArrowDown' || ev.key === 'ArrowUp') {
          ev.preventDefault();
          if (items.length === 0) return;
          active = (active + (ev.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length;
          setActiveItem(items, active);
        } else if (ev.key === 'Enter') {
          ev.preventDefault();
          if (active >= 0 && items[active]) selectItem(items[active]);
          if (!multiple) root.removeAttribute('open');
        } else if (ev.key === 'Escape' && multiple) {
          root.removeAttribute('open');
        }
      });
    }
    root.querySelectorAll('[data-combobox-item]').forEach(function (el) {
      el.addEventListener('click', function (ev) {
        ev.preventDefault();
        selectItem(el);
      });
      el.addEventListener('mouseenter', function () {
        var idx = items.indexOf(el);
        if (idx >= 0) { active = idx; setActiveItem(items, active); }
      });
    });
    root.addEventListener('toggle', function () {
      if (root.open && input) { input.value = ''; refresh(); setTimeout(function () { input.focus(); }, 0); }
    });
    if (multiple) syncMulti(false);
    refresh();
    if (multiple) syncMulti(false);
  }

  function initSelect(root) {
    if (root.dataset.selectBound === '1') return;
    root.dataset.selectBound = '1';
    var hidden = root.querySelector('[data-select-value]');
    var label = root.querySelector('[data-select-label]');
    var summary = root.querySelector('[data-select-trigger]') || root.querySelector('summary');
    var items = Array.prototype.slice.call(root.querySelectorAll('[data-select-item]'));
    var active = -1;
    function itemLabel(el) {
      return el.getAttribute('data-label') || (el.textContent || '').trim();
    }
    function itemValue(el) {
      var v = el.getAttribute('data-value');
      return v === null ? itemLabel(el) : v;
    }
    function markSelected(el) {
      items.forEach(function (it) {
        var on = it === el;
        it.setAttribute('aria-selected', on ? 'true' : 'false');
        it.setAttribute('data-state', on ? 'selected' : 'unselected');
        var check = it.querySelector('.andvari-select-check');
        if (check) {
          check.classList.toggle('opacity-100', on);
          check.classList.toggle('opacity-0', !on);
        }
      });
    }
    items.forEach(function (it) {
      it.setAttribute('data-state', it.getAttribute('aria-selected') === 'true' ? 'selected' : 'unselected');
    });
    function setActive(index) {
      active = index;
      items.forEach(function (it, i) {
        it.classList.toggle('bg-accent', i === active);
        it.classList.toggle('text-accent-foreground', i === active);
      });
    }
    function selectItem(el) {
      if (!el) return;
      var value = itemValue(el);
      if (hidden) hidden.value = value;
      if (label) label.textContent = itemLabel(el);
      markSelected(el);
      root.removeAttribute('open');
      if (summary) summary.setAttribute('aria-expanded', 'false');
      if (hidden) {
        try { hidden.dispatchEvent(new Event('change', { bubbles: true })); } catch (e) {}
      }
      if (summary) { try { summary.focus(); } catch (e) {} }
    }
    function syncInitial() {
      var current = hidden ? hidden.value : '';
      var matched = null;
      items.forEach(function (it) {
        if (matched) return;
        if (itemValue(it) === current || it.getAttribute('aria-selected') === 'true') matched = it;
      });
      if (matched) {
        if (label) label.textContent = itemLabel(matched);
        markSelected(matched);
        setActive(items.indexOf(matched));
      }
    }
    items.forEach(function (el) {
      el.addEventListener('click', function (ev) {
        ev.preventDefault();
        selectItem(el);
      });
      el.addEventListener('mouseenter', function () {
        var idx = items.indexOf(el);
        if (idx >= 0) setActive(idx);
      });
    });
    if (summary) {
      summary.addEventListener('keydown', function (ev) {
        if (ev.key === 'ArrowDown' || ev.key === 'ArrowUp') {
          ev.preventDefault();
          if (!root.open) {
            root.setAttribute('open', '');
            summary.setAttribute('aria-expanded', 'true');
          }
          if (items.length === 0) return;
          if (active < 0) active = items.findIndex(function (it) { return it.getAttribute('aria-selected') === 'true'; });
          active = (active + (ev.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length;
          setActive(active);
          if (items[active].scrollIntoView) items[active].scrollIntoView({ block: 'nearest' });
        } else if (ev.key === 'Escape' && root.open) {
          ev.preventDefault();
          root.removeAttribute('open');
          summary.setAttribute('aria-expanded', 'false');
        } else if (ev.key === 'Enter' && root.open) {
          ev.preventDefault();
          if (active >= 0 && items[active]) selectItem(items[active]);
        } else if (ev.key === 'Home' && root.open && items.length > 0) {
          ev.preventDefault(); setActive(0);
        } else if (ev.key === 'End' && root.open && items.length > 0) {
          ev.preventDefault(); setActive(items.length - 1);
        }
      });
    }
    root.addEventListener('toggle', function () {
      if (summary) summary.setAttribute('aria-expanded', root.open ? 'true' : 'false');
      if (root.open) {
        var selected = items.findIndex(function (it) { return it.getAttribute('aria-selected') === 'true'; });
        setActive(selected >= 0 ? selected : (items.length > 0 ? 0 : -1));
      }
    });
    syncInitial();
  }

  function initTabs(root) {
    var tabs = Array.prototype.slice.call(root.querySelectorAll('a, button'));
    if (tabs.length === 0) return;
    var activeIdx = tabs.findIndex(function (el) { return el.classList.contains('is-active') || el.getAttribute('aria-selected') === 'true'; });
    if (activeIdx < 0) activeIdx = 0;
    tabs.forEach(function (el, i) {
      var active = i === activeIdx;
      if (!el.hasAttribute('role')) el.setAttribute('role', 'tab');
      if (!el.hasAttribute('data-slot')) el.setAttribute('data-slot', 'tabs-trigger');
      el.setAttribute('aria-selected', active ? 'true' : 'false');
      el.setAttribute('data-state', active ? 'active' : 'inactive');
      el.setAttribute('tabindex', active ? '0' : '-1');
    });
    root.dataset.tabsBound = '1';
  }

  function initDropdownKeys(root) {
    if (root.dataset.dropdownKeysBound === '1') return;
    root.dataset.dropdownKeysBound = '1';
    var summary = root.querySelector('summary');
    if (summary) {
      summary.addEventListener('keydown', function (ev) {
        if (ev.key === 'ArrowDown' && !root.open) {
          ev.preventDefault();
          root.setAttribute('open', '');
          var first = root.querySelector('.andvari-dropdown-menu a, .andvari-dropdown-menu button');
          if (first) first.focus();
        }
      });
    }
    root.addEventListener('keydown', function (ev) {
      if (!root.open) return;
      var focusables = Array.prototype.slice.call(root.querySelectorAll('.andvari-dropdown-menu a, .andvari-dropdown-menu button')).filter(function (el) {
        return !el.disabled && el.offsetParent !== null;
      });
      if (focusables.length === 0) return;
      var idx = focusables.indexOf(document.activeElement);
      if (ev.key === 'ArrowDown') {
        ev.preventDefault();
        idx = (idx + 1 + focusables.length) % focusables.length;
        focusables[idx].focus();
      } else if (ev.key === 'ArrowUp') {
        ev.preventDefault();
        idx = (idx - 1 + focusables.length) % focusables.length;
        focusables[idx].focus();
      } else if (ev.key === 'Home') {
        ev.preventDefault(); focusables[0].focus();
      } else if (ev.key === 'End') {
        ev.preventDefault(); focusables[focusables.length - 1].focus();
      } else if (ev.key === 'Escape') {
        ev.preventDefault();
        root.removeAttribute('open');
        if (summary) summary.focus();
      }
    });
  }

  function initTagInput(root) {
    if (!root || root.dataset.andvariTagBound === '1') return;
    root.dataset.andvariTagBound = '1';
    var hidden = root.querySelector('[data-tag-value]');
    var field = root.querySelector('[data-tag-field]');
    var chipsEl = root.querySelector('[data-tag-chips]');
    if (!hidden || !field || !chipsEl) return;
    var max = parseInt(root.getAttribute('data-tag-max') || '5', 10);
    if (!isFinite(max) || max <= 0) max = 5;
    var placeholder = root.getAttribute('data-tag-placeholder') || '';
    var tags = [];
    var suggestUrl = root.getAttribute('data-tag-suggestions-url') || '';
    var suggestEl = null;
    var suggestItems = [];
    var activeSuggest = -1;
    var suggestSeq = 0;
    var suggestTimer = null;
    if (suggestUrl) {
      root.style.position = 'relative';
      suggestEl = document.createElement('div');
      suggestEl.className = 'andvari-tag-suggest';
      suggestEl.setAttribute('data-tag-suggest', '1');
      suggestEl.setAttribute('role', 'listbox');
      suggestEl.hidden = true;
      root.appendChild(suggestEl);
      suggestEl.addEventListener('mousedown', function (ev) { ev.preventDefault(); });
      suggestEl.addEventListener('click', function (ev) {
        var btn = ev.target && ev.target.closest ? ev.target.closest('[data-tag-suggestion]') : null;
        if (!btn) return;
        ev.preventDefault();
        ev.stopPropagation();
        var name = btn.getAttribute('data-tag-suggestion') || '';
        if (name) commit(name);
        field.value = '';
        hideSuggest();
      });
    }
    function hideSuggest() {
      if (!suggestEl) return;
      if (suggestTimer) { clearTimeout(suggestTimer); suggestTimer = null; }
      suggestSeq++;
      suggestEl.hidden = true;
      suggestItems = [];
      activeSuggest = -1;
    }
    function setActive(idx) {
      if (!suggestEl) return;
      suggestItems = Array.prototype.slice.call(suggestEl.querySelectorAll('[data-tag-suggest-item]'));
      if (suggestItems.length === 0) { activeSuggest = -1; return; }
      if (idx < 0) idx = suggestItems.length - 1;
      if (idx >= suggestItems.length) idx = 0;
      activeSuggest = idx;
      suggestItems.forEach(function (el, i) {
        el.classList.toggle('is-active', i === idx);
        el.setAttribute('aria-selected', i === idx ? 'true' : 'false');
      });
      try { suggestItems[idx].scrollIntoView({ block: 'nearest' }); } catch (e) {}
    }
    function fetchSuggest() {
      if (!suggestEl || !suggestUrl) return;
      if (tags.length >= max) { hideSuggest(); return; }
      var seq = ++suggestSeq;
      var url = suggestUrl + (suggestUrl.indexOf('?') >= 0 ? '&' : '?') + 'q=' + encodeURIComponent(String(field.value || '').trim()) + '&selected=' + encodeURIComponent(tags.join(','));
      fetch(url, { credentials: 'same-origin', headers: { 'X-Huginn-Fragment': '1' } }).then(function (r) {
        if (!r.ok) throw new Error('HTTP ' + r.status);
        return r.text();
      }).then(function (html) {
        if (seq !== suggestSeq || !suggestEl) return;
        suggestEl.innerHTML = html || '';
        suggestItems = Array.prototype.slice.call(suggestEl.querySelectorAll('[data-tag-suggest-item]'));
        activeSuggest = suggestItems.length ? 0 : -1;
        if (activeSuggest >= 0) setActive(0);
        suggestEl.hidden = false;
      }).catch(function () {
        if (seq === suggestSeq && suggestEl) hideSuggest();
      });
    }
    function scheduleSuggest() {
      if (!suggestEl) return;
      if (suggestTimer) clearTimeout(suggestTimer);
      suggestTimer = setTimeout(function () { suggestTimer = null; fetchSuggest(); }, 120);
    }
    function addTag(raw) {
      var label = String(raw || '').trim().replace(/^#+/, '').trim();
      if (!label || tags.length >= max) return false;
      for (var i = 0; i < tags.length; i++) {
        if (tags[i].toLowerCase() === label.toLowerCase()) return false;
      }
      tags.push(label);
      return true;
    }
    (hidden.value || '').split(',').forEach(addTag);
    function sync(dispatch) {
      hidden.value = tags.join(', ');
      field.placeholder = tags.length >= max ? '' : placeholder;
      if (dispatch) {
        hidden.dispatchEvent(new Event('input', { bubbles: true }));
        hidden.dispatchEvent(new Event('change', { bubbles: true }));
      }
      if (tags.length >= max) hideSuggest();
    }
    function render() {
      chipsEl.innerHTML = '';
      tags.forEach(function (tag, idx) {
        var chip = document.createElement('span');
        chip.className = 'andvari-tag-chip';
        chip.setAttribute('data-tag-chip', '1');
        inheritAndvariScope(root, chip);
        var text = document.createElement('span');
        text.textContent = tag;
        inheritAndvariScope(root, text);
        chip.appendChild(text);
        var remove = document.createElement('button');
        remove.type = 'button';
        remove.className = 'andvari-tag-remove';
        remove.setAttribute('data-tag-remove', '1');
        remove.setAttribute('aria-label', 'Remove ' + tag);
        remove.textContent = '×';
        inheritAndvariScope(root, remove);
        remove.addEventListener('click', function (ev) {
          ev.preventDefault();
          ev.stopPropagation();
          tags.splice(idx, 1);
          render();
          sync(true);
          field.focus();
          if (suggestEl) scheduleSuggest();
        });
        chip.appendChild(remove);
        chipsEl.appendChild(chip);
      });
      sync(false);
    }
    function commit(raw) {
      if (addTag(raw)) {
        render();
        sync(true);
        return true;
      }
      return false;
    }
    field.addEventListener('focus', function () {
      if (suggestEl) scheduleSuggest();
    });
    field.addEventListener('keydown', function (ev) {
      if (suggestEl && !suggestEl.hidden) {
        if (ev.key === 'ArrowDown') {
          ev.preventDefault();
          if (activeSuggest < 0) setActive(0);
          else setActive(activeSuggest + 1);
          return;
        }
        if (ev.key === 'ArrowUp') {
          ev.preventDefault();
          if (activeSuggest < 0) setActive(suggestItems.length - 1);
          else setActive(activeSuggest - 1);
          return;
        }
        if (ev.key === 'Escape') {
          ev.preventDefault();
          hideSuggest();
          return;
        }
        if (ev.key === 'Enter' && activeSuggest >= 0 && suggestItems[activeSuggest]) {
          ev.preventDefault();
          var picked = suggestItems[activeSuggest].getAttribute('data-tag-suggestion') || '';
          if (picked) commit(picked);
          field.value = '';
          hideSuggest();
          return;
        }
      }
      if (ev.key === 'Enter' || ev.key === ',') {
        ev.preventDefault();
        if (field.value.trim()) {
          commit(field.value);
          field.value = '';
          if (suggestEl) scheduleSuggest();
        }
      } else if (ev.key === 'Backspace' && !field.value && tags.length > 0) {
        tags.pop();
        render();
        sync(true);
        if (suggestEl) scheduleSuggest();
      }
    });
    field.addEventListener('blur', function () {
      if (field.value.trim()) {
        commit(field.value);
        field.value = '';
      }
      setTimeout(function () {
        if (!root.contains(document.activeElement)) hideSuggest();
      }, 100);
    });
    field.addEventListener('paste', function (ev) {
      var text = ev.clipboardData && ev.clipboardData.getData('text');
      if (!text || text.indexOf(',') < 0) return;
      ev.preventDefault();
      var parts = text.split(',');
      parts.forEach(function (part, i) {
        if (i === parts.length - 1) field.value = part;
        else commit(part);
      });
      if (suggestEl) scheduleSuggest();
    });
    field.addEventListener('input', function () {
      if (field.value.indexOf(',') >= 0) {
        var parts = field.value.split(',');
        field.value = parts.pop();
        parts.forEach(commit);
      }
      if (suggestEl) scheduleSuggest();
    });
    root.addEventListener('click', function (ev) {
      if (ev.target === root || ev.target === chipsEl || ev.target === field) field.focus();
    });
    render();
  }
