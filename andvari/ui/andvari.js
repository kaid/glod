/* Andvari progressive UI helpers: Dialog / Dropdown / Toast. */
(function () {
  'use strict';

  var DIALOG_FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]):not([type="hidden"]), select:not([disabled]), textarea:not([disabled]), summary:not([disabled]), [data-select-trigger], [tabindex]:not([tabindex="-1"])';
  var dialogScrollLocks = 0;
  var dialogPreviousOverflow = '';

  function inheritAndvariScope(root, el) {
    if (!root || !el || !root.getAttributeNames) return;
    root.getAttributeNames().forEach(function (name) {
      if (name.indexOf('data-huginn-') === 0) el.setAttribute(name, root.getAttribute(name) || '');
    });
  }

  function syncDialogState(dialog) {
    if (!dialog) return;
    var state = dialog.open || dialog.hasAttribute('open') ? 'open' : 'closed';
    dialog.setAttribute('data-state', state);
    var panel = dialog.querySelector('[data-slot="dialog-content"], [data-slot="sheet-content"]');
    if (panel) panel.setAttribute('data-state', state);
  }

  function syncDetailsState(el) {
    if (!el) return;
    el.setAttribute('data-state', el.open || el.hasAttribute('open') ? 'open' : 'closed');
  }

  function initDetailsState(el) {
    if (!el || el.dataset.andvariStateBound === '1') return;
    el.dataset.andvariStateBound = '1';
    el.addEventListener('toggle', function () { syncDetailsState(el); });
    var summary = el.querySelector('summary');
    if (summary) summary.addEventListener('click', function () { setTimeout(function () { syncDetailsState(el); }, 0); });
    syncDetailsState(el);
  }

  function initSwitchState(root) {
    if (!root || root.dataset.andvariStateBound === '1') return;
    var input = root.querySelector('input[type="checkbox"]');
    if (!input) return;
    root.dataset.andvariStateBound = '1';
    function sync() { root.setAttribute('data-state', input.checked ? 'checked' : 'unchecked'); }
    input.addEventListener('change', sync);
    sync();
  }

  function lockDialogScroll(dialog) {
    if (!dialog || dialog.__andvariScrollLocked) return;
    dialog.__andvariScrollLocked = true;
    if (dialogScrollLocks === 0) {
      dialogPreviousOverflow = document.body ? document.body.style.overflow : '';
      if (document.body) {
        document.body.style.overflow = 'hidden';
        document.body.setAttribute('data-andvari-scroll-lock', '1');
      }
    }
    dialogScrollLocks++;
  }

  function unlockDialogScroll(dialog) {
    if (!dialog || !dialog.__andvariScrollLocked) return;
    dialog.__andvariScrollLocked = false;
    if (dialogScrollLocks > 0) dialogScrollLocks--;
    if (dialogScrollLocks === 0 && document.body) {
      document.body.style.overflow = dialogPreviousOverflow;
      document.body.removeAttribute('data-andvari-scroll-lock');
    }
  }

  function dialogFocusable(dialog) {
    return Array.prototype.filter.call(dialog.querySelectorAll(DIALOG_FOCUSABLE), function (el) {
      return el.getClientRects().length > 0;
    });
  }

  function isNativeModal(dialog) {
    try { return typeof dialog.matches === 'function' && dialog.matches(':modal'); } catch (e) { return false; }
  }

  function focusDialogInitial(dialog) {
    setTimeout(function () {
      if (!dialog.open) return;
      var target = dialog.querySelector('[data-andvari-command-input], [data-site-search-input]') || dialog.querySelector('[autofocus]');
      if (!target) {
        var list = dialogFocusable(dialog);
        target = list.length > 0 ? list[0] : dialog;
      }
      if (target === dialog && !dialog.hasAttribute('tabindex')) dialog.setAttribute('tabindex', '-1');
      try { target.focus(); } catch (e) {}
    }, 0);
  }

  function initDialogFocus(dialog) {
    if (!dialog || dialog.dataset.andvariFocusBound === '1') return;
    dialog.dataset.andvariFocusBound = '1';
    syncDialogState(dialog);
    dialog.addEventListener('close', function () {
      syncDialogState(dialog);
      if (dialog.open || dialog.hasAttribute('open')) return;
      var trigger = dialog.__andvariTrigger;
      dialog.__andvariTrigger = null;
      unlockDialogScroll(dialog);
      resetDialogCommand(dialog);
      if (trigger && trigger.isConnected && typeof trigger.focus === 'function') {
        try { trigger.focus(); } catch (e) {}
      }
    });
    dialog.addEventListener('keydown', function (ev) {
      if (ev.key === 'Escape') {
        if (!isNativeModal(dialog)) {
          ev.preventDefault();
          closeDialog(dialog);
        }
        return;
      }
      if (ev.key !== 'Tab') return;
      var list = dialogFocusable(dialog);
      if (list.length === 0) {
        ev.preventDefault();
        if (!dialog.hasAttribute('tabindex')) dialog.setAttribute('tabindex', '-1');
        try { dialog.focus(); } catch (e) {}
        return;
      }
      var first = list[0];
      var last = list[list.length - 1];
      var active = document.activeElement;
      if (ev.shiftKey) {
        if (active === first || !dialog.contains(active)) {
          ev.preventDefault();
          try { last.focus(); } catch (e) {}
        }
      } else if (active === last || !dialog.contains(active)) {
        ev.preventDefault();
        try { first.focus(); } catch (e) {}
      }
    });
  }

  function openDialog(id, trigger) {
    var dialog = document.getElementById(id);
    if (!dialog) return null;
    initDialogFocus(dialog);
    if (trigger && trigger.getAttribute) {
      var confirmId = trigger.getAttribute('data-confirm-id');
      if (confirmId != null && confirmId !== '') {
        dialog.querySelectorAll('[data-confirm-id]').forEach(function (input) {
          if (input && 'value' in input) input.value = confirmId;
        });
      }
    }
    if (!dialog.open) {
      dialog.__andvariTrigger = trigger || document.activeElement || null;
      if (typeof dialog.showModal === 'function') {
        dialog.showModal();
      } else {
        dialog.setAttribute('open', '');
      }
      lockDialogScroll(dialog);
    }
    syncDialogState(dialog);
    focusDialogInitial(dialog);
    return dialog;
  }

  function resetDialogCommand(dialog) {
    var cmdInput = dialog.querySelector('[data-andvari-command-input]');
    if (cmdInput && cmdInput.value !== '') {
      cmdInput.value = '';
      cmdInput.dispatchEvent(new Event('input', { bubbles: true }));
    }
  }

  function closeDialog(dialog) {
    if (!dialog) return;
    resetDialogCommand(dialog);
    unlockDialogScroll(dialog);
    if (typeof dialog.close === 'function') {
      if (dialog.open) dialog.close();
    } else {
      dialog.removeAttribute('open');
      try { dialog.dispatchEvent(new Event('close')); } catch (e) {}
    }
    syncDialogState(dialog);
  }

  function toast(message, tone) {
    if (!message) return null;
    var region = document.querySelector('[data-andvari-toast-region]');
    if (!region) {
      region = document.createElement('div');
      region.setAttribute('data-andvari-toast-region', '1');
      region.setAttribute('aria-live', 'polite');
      region.style.cssText = 'position:fixed;right:16px;bottom:16px;z-index:100;display:flex;flex-direction:column;align-items:flex-end;gap:8px;pointer-events:none;';
      document.body.appendChild(region);
    }
    var el = document.createElement('div');
    el.className = 'andvari-toast';
    el.setAttribute('role', 'status');
    var bg = 'var(--card, #ffffff)';
    var fg = 'var(--card-foreground, #0f172a)';
    var bd = 'var(--border, #e2e8f0)';
    if (tone === 'success') { bg = '#f0fbf0'; fg = '#146c12'; bd = '#a7d7a5'; }
    else if (tone === 'error') { bg = '#fff1ef'; fg = '#b91c1c'; bd = '#f0b4ae'; }
    el.style.cssText = 'pointer-events:auto;max-width:340px;padding:12px 16px;border-radius:10px;border:1px solid ' + bd + ';background:' + bg + ';color:' + fg + ';font:600 14px/1.4 var(--font-sans, ui-sans-serif, system-ui, sans-serif);box-shadow:0 10px 30px rgba(0,0,0,.14);opacity:0;transform:translateY(6px);transition:opacity .18s ease,transform .18s ease;';
    el.textContent = String(message);
    region.appendChild(el);
    requestAnimationFrame(function () {
      el.style.opacity = '1';
      el.style.transform = 'translateY(0)';
    });
    setTimeout(function () {
      el.style.opacity = '0';
      el.style.transform = 'translateY(6px)';
      setTimeout(function () {
        if (el.parentNode) el.parentNode.removeChild(el);
      }, 220);
    }, 3200);
    return el;
  }

  function scanFlash(root) {
    var scope = root && root.querySelectorAll ? root : document;
    scope.querySelectorAll('[data-toast-message]').forEach(function (el) {
      if (el.getAttribute('data-toast-shown') === '1') return;
      el.setAttribute('data-toast-shown', '1');
      toast(el.getAttribute('data-toast-message'), el.getAttribute('data-toast-tone') || 'default');
    });
  }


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
    field.addEventListener('keydown', function (ev) {
      if (ev.key === 'Enter' || ev.key === ',') {
        ev.preventDefault();
        if (field.value.trim()) {
          commit(field.value);
          field.value = '';
        }
      } else if (ev.key === 'Backspace' && !field.value && tags.length > 0) {
        tags.pop();
        render();
        sync(true);
      }
    });
    field.addEventListener('blur', function () {
      if (field.value.trim()) {
        commit(field.value);
        field.value = '';
      }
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
    });
    field.addEventListener('input', function () {
      if (field.value.indexOf(',') >= 0) {
        var parts = field.value.split(',');
        field.value = parts.pop();
        parts.forEach(commit);
      }
    });
    root.addEventListener('click', function (ev) {
      if (ev.target === root || ev.target === chipsEl || ev.target === field) field.focus();
    });
    render();
  }

  function closeOtherPickers(root) {
    document.querySelectorAll('[data-andvari-datetime-picker], [data-andvari-datetime-range]').forEach(function (other) {
      if (other === root) return;
      var p = other.querySelector('[data-dtp-panel], [data-dtr-panel]');
      var t = other.querySelector('[data-dtp-trigger], [data-dtr-trigger]');
      if (p) p.hidden = true;
      if (t) t.setAttribute('aria-expanded', 'false');
    });
  }

  function initDateTimeRangePicker(root) {
    if (!root || root.dataset.andvariDtrBound === '1') return;
    root.dataset.andvariDtrBound = '1';
    var startHidden = root.querySelector('[data-dtr-start]');
    var endHidden = root.querySelector('[data-dtr-end]');
    var trigger = root.querySelector('[data-dtr-trigger]');
    var label = root.querySelector('[data-dtr-label]');
    var panel = root.querySelector('[data-dtr-panel]');
    var monthEl = root.querySelector('[data-dtr-month]');
    var daysEl = root.querySelector('[data-dtr-days]');
    var summary = root.querySelector('[data-dtr-summary]');
    var startTimeInput = root.querySelector('[data-dtr-start-time]');
    var endTimeInput = root.querySelector('[data-dtr-end-time]');
    if (!startHidden || !trigger || !panel) return;
    var mode = root.getAttribute('data-mode') === 'single' ? 'single' : 'range';
    var placeholder = label ? label.textContent : '';
    var monthsShort = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    var monthsLong = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    function pad(n) { return (n < 10 ? '0' : '') + n; }
    function parseValue(v) {
      var m = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})/.exec(String(v || ''));
      if (!m) return null;
      var y = +m[1], mo = +m[2], d = +m[3], hh = +m[4], mi = +m[5];
      if (mo < 1 || mo > 12 || d < 1 || d > 31 || hh > 23 || mi > 59) return null;
      return { y: y, m: mo, d: d, hh: hh, mm: mi };
    }
    function formatValue(s) {
      return s.y + '-' + pad(s.m) + '-' + pad(s.d) + 'T' + pad(s.hh) + ':' + pad(s.mm);
    }
    function formatShort(s) {
      return monthsShort[s.m - 1] + ' ' + s.d + ', ' + s.y + ' · ' + pad(s.hh) + ':' + pad(s.mm);
    }
    function dateKey(s) { return s.y * 10000 + s.m * 100 + s.d; }
    function formatLabel() {
      if (mode === 'single') return start ? formatShort(start) : placeholder;
      if (!start && !end) return placeholder;
      if (start && !end) return formatShort(start) + ' – …';
      if (!start && end) return '… – ' + formatShort(end);
      if (dateKey(start) === dateKey(end)) return monthsShort[start.m - 1] + ' ' + start.d + ', ' + start.y + ' · ' + pad(start.hh) + ':' + pad(start.mm) + '–' + pad(end.hh) + ':' + pad(end.mm);
      return monthsShort[start.m - 1] + ' ' + start.d + ' ' + pad(start.hh) + ':' + pad(start.mm) + ' – ' + monthsShort[end.m - 1] + ' ' + end.d + ' ' + pad(end.hh) + ':' + pad(end.mm);
    }
    var start = parseValue(startHidden.value);
    var end = endHidden ? parseValue(endHidden.value) : null;
    if (mode === 'single') end = null;
    var startH = start ? start.hh : 0, startM = start ? start.mm : 0;
    var endH = end ? end.hh : 23, endM = end ? end.mm : 59;
    var now = new Date();
    var anchor = start || end;
    var view = anchor ? new Date(anchor.y, anchor.m - 1, 1) : new Date(now.getFullYear(), now.getMonth(), 1);
    function sync(dispatch) {
      startHidden.value = start ? formatValue(start) : '';
      if (endHidden) endHidden.value = (mode === 'range' && end) ? formatValue(end) : '';
      if (label) label.textContent = formatLabel();
      if (startTimeInput) startTimeInput.value = pad(startH) + ':' + pad(startM);
      if (endTimeInput) endTimeInput.value = pad(endH) + ':' + pad(endM);
      if (summary) {
        if (mode === 'single') summary.textContent = start ? 'Selected ' + formatShort(start) : 'Select a date';
        else if (!start) summary.textContent = 'Select a start date';
        else if (!end) summary.textContent = start ? 'Start ' + formatShort(start) + ' · select an end date' : 'Select an end date';
        else summary.textContent = formatShort(start) + ' → ' + formatShort(end);
      }
      if (dispatch) {
        startHidden.dispatchEvent(new Event('input', { bubbles: true }));
        startHidden.dispatchEvent(new Event('change', { bubbles: true }));
        if (endHidden && mode === 'range') {
          endHidden.dispatchEvent(new Event('input', { bubbles: true }));
          endHidden.dispatchEvent(new Event('change', { bubbles: true }));
        }
      }
    }
    function render() {
      if (monthEl) monthEl.textContent = monthsLong[view.getMonth()] + ' ' + view.getFullYear();
      if (!daysEl) return;
      daysEl.innerHTML = '';
      var dayClass = daysEl.getAttribute('data-day-class') || 'andvari-dtr-day';
      var first = new Date(view.getFullYear(), view.getMonth(), 1);
      var offset = (first.getDay() + 6) % 7;
      var daysInMonth = new Date(view.getFullYear(), view.getMonth() + 1, 0).getDate();
      var today = new Date();
      for (var i = 0; i < offset; i++) {
        var empty = document.createElement('button');
        empty.type = 'button';
        empty.className = dayClass + ' is-empty';
        empty.setAttribute('data-empty', '1');
        empty.tabIndex = -1;
        inheritAndvariScope(root, empty);
        daysEl.appendChild(empty);
      }
      for (var d = 1; d <= daysInMonth; d++) {
        var btn = document.createElement('button');
        btn.type = 'button';
        btn.className = dayClass;
        btn.setAttribute('data-dtr-day', String(d));
        btn.textContent = String(d);
        inheritAndvariScope(root, btn);
        var cell = { y: view.getFullYear(), m: view.getMonth() + 1, d: d };
        if (start && start.y === cell.y && start.m === cell.m && start.d === cell.d) { btn.classList.add('is-selected'); btn.setAttribute('data-selected', '1'); }
        if (mode === 'range' && end && end.y === cell.y && end.m === cell.m && end.d === cell.d) { btn.classList.add('is-selected'); btn.setAttribute('data-selected', '1'); }
        if (mode === 'range' && start && end && dateKey(cell) >= dateKey(start) && dateKey(cell) <= dateKey(end)) {
          if (!btn.classList.contains('is-selected')) { btn.classList.add('is-in-range'); btn.setAttribute('data-in-range', '1'); }
        }
        if (today.getFullYear() === view.getFullYear() && today.getMonth() === view.getMonth() && today.getDate() === d) { btn.classList.add('is-today'); btn.setAttribute('data-today', '1'); }
        btn.addEventListener('click', (function (day) {
          return function (ev) {
            ev.preventDefault();
            ev.stopPropagation();
            var picked = { y: view.getFullYear(), m: view.getMonth() + 1, d: day };
            if (mode === 'single') {
              start = { y: picked.y, m: picked.m, d: picked.d, hh: startH, mm: startM };
              end = null;
            } else if (!start || (start && end)) {
              start = { y: picked.y, m: picked.m, d: picked.d, hh: startH, mm: startM };
              end = null;
            } else if (dateKey(picked) < dateKey(start)) {
              start = { y: picked.y, m: picked.m, d: picked.d, hh: startH, mm: startM };
              end = null;
            } else {
              end = { y: picked.y, m: picked.m, d: picked.d, hh: endH, mm: endM };
            }
            render();
            sync(true);
          };
        })(d));
        daysEl.appendChild(btn);
      }
    }
    function setOpen(open) {
      panel.hidden = !open;
      root.setAttribute('data-state', open ? 'open' : 'closed');
      trigger.setAttribute('aria-expanded', open ? 'true' : 'false');
      if (open) {
        closeOtherPickers(root);
        var a = start || end;
        if (a) view = new Date(a.y, a.m - 1, 1);
        else { var t = new Date(); view = new Date(t.getFullYear(), t.getMonth(), 1); }
        render();
        sync(false);
        panel.classList.remove('is-up');
        panel.removeAttribute('data-up');
        var pr = panel.getBoundingClientRect();
        var tr = trigger.getBoundingClientRect();
        if (pr.bottom > window.innerHeight - 8 && tr.top > pr.height + 12) { panel.classList.add('is-up'); panel.setAttribute('data-up', '1'); }
      }
    }
    trigger.addEventListener('click', function (ev) {
      ev.preventDefault();
      ev.stopPropagation();
      setOpen(panel.hidden);
    });
    var prev = root.querySelector('[data-dtr-prev]');
    if (prev) prev.addEventListener('click', function (ev) { ev.preventDefault(); view.setMonth(view.getMonth() - 1); render(); });
    var next = root.querySelector('[data-dtr-next]');
    if (next) next.addEventListener('click', function (ev) { ev.preventDefault(); view.setMonth(view.getMonth() + 1); render(); });
    function parseTime(v) {
      var m = /^(\d{2}):(\d{2})/.exec(v || '');
      if (!m) return null;
      return { h: parseInt(m[1], 10) || 0, m: parseInt(m[2], 10) || 0 };
    }
    function bindTime(input, isEnd) {
      if (!input) return;
      function apply(dispatch) {
        var t = parseTime(input.value);
        if (!t) return;
        if (isEnd) {
          endH = t.h; endM = t.m;
          if (end) { end.hh = t.h; end.mm = t.m; }
        } else {
          startH = t.h; startM = t.m;
          if (start) { start.hh = t.h; start.mm = t.m; }
        }
        sync(dispatch);
      }
      input.addEventListener('input', function () { apply(false); });
      input.addEventListener('change', function () { apply(true); });
    }
    bindTime(startTimeInput, false);
    bindTime(endTimeInput, true);
    var clear = root.querySelector('[data-dtr-clear]');
    if (clear) clear.addEventListener('click', function (ev) { ev.preventDefault(); start = null; end = null; render(); sync(true); setOpen(false); });
    var todayBtn = root.querySelector('[data-dtr-today]');
    if (todayBtn) todayBtn.addEventListener('click', function (ev) {
      ev.preventDefault();
      var t = new Date();
      if (mode === 'single') {
        start = { y: t.getFullYear(), m: t.getMonth() + 1, d: t.getDate(), hh: t.getHours(), mm: t.getMinutes() };
        startH = start.hh; startM = start.mm;
        end = null;
      } else {
        start = { y: t.getFullYear(), m: t.getMonth() + 1, d: t.getDate(), hh: 0, mm: 0 };
        end = { y: t.getFullYear(), m: t.getMonth() + 1, d: t.getDate(), hh: 23, mm: 59 };
        startH = 0; startM = 0; endH = 23; endM = 59;
      }
      view = new Date(t.getFullYear(), t.getMonth(), 1);
      render(); sync(true); setOpen(false);
    });
    document.addEventListener('click', function (ev) {
      if (!root.contains(ev.target) && !panel.hidden) setOpen(false);
    });
    document.addEventListener('keydown', function (ev) {
      if (ev.key === 'Escape' && !panel.hidden) { setOpen(false); trigger.focus(); }
    });
    render();
    sync(false);
    root.setAttribute('data-state', panel.hidden ? 'closed' : 'open');
  }

  function initDateTimePicker(root) {
    if (!root || root.dataset.andvariDtpBound === '1') return;
    root.dataset.andvariDtpBound = '1';
    var hidden = root.querySelector('[data-dtp-value]');
    var trigger = root.querySelector('[data-dtp-trigger]');
    var label = root.querySelector('[data-dtp-label]');
    var panel = root.querySelector('[data-dtp-panel]');
    var monthEl = root.querySelector('[data-dtp-month]');
    var daysEl = root.querySelector('[data-dtp-days]');
    var timeInput = root.querySelector('[data-dtp-time]');
    if (!hidden || !trigger || !panel) return;
    var placeholder = label ? label.textContent : '';
    var monthsShort = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    var monthsLong = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    function pad(n) { return (n < 10 ? '0' : '') + n; }
    function parseValue(v) {
      var m = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})/.exec(String(v || ''));
      if (!m) return null;
      var y = +m[1], mo = +m[2], d = +m[3], hh = +m[4], mi = +m[5];
      if (mo < 1 || mo > 12 || d < 1 || d > 31 || hh > 23 || mi > 59) return null;
      return { y: y, m: mo, d: d, hh: hh, mm: mi };
    }
    var selected = parseValue(hidden.value);
    var now = new Date();
    var timeH = selected ? selected.hh : 9;
    var timeM = selected ? selected.mm : 0;
    var view = selected ? new Date(selected.y, selected.m - 1, 1) : new Date(now.getFullYear(), now.getMonth(), 1);
    function formatValue(s) {
      return s.y + '-' + pad(s.m) + '-' + pad(s.d) + 'T' + pad(s.hh) + ':' + pad(s.mm);
    }
    function formatLabel(s) {
      if (!s) return placeholder;
      return monthsShort[s.m - 1] + ' ' + s.d + ', ' + s.y + ' · ' + pad(s.hh) + ':' + pad(s.mm);
    }
    function sync(dispatch) {
      hidden.value = selected ? formatValue(selected) : '';
      if (label) label.textContent = formatLabel(selected);
      if (timeInput) timeInput.value = pad(timeH) + ':' + pad(timeM);
      if (dispatch) {
        hidden.dispatchEvent(new Event('input', { bubbles: true }));
        hidden.dispatchEvent(new Event('change', { bubbles: true }));
      }
    }
    function render() {
      if (monthEl) monthEl.textContent = monthsLong[view.getMonth()] + ' ' + view.getFullYear();
      if (!daysEl) return;
      daysEl.innerHTML = '';
      var dayClass = daysEl.getAttribute('data-day-class') || 'andvari-dtp-day';
      var first = new Date(view.getFullYear(), view.getMonth(), 1);
      var offset = (first.getDay() + 6) % 7;
      var daysInMonth = new Date(view.getFullYear(), view.getMonth() + 1, 0).getDate();
      var today = new Date();
      for (var i = 0; i < offset; i++) {
        var empty = document.createElement('button');
        empty.type = 'button';
        empty.className = dayClass + ' is-empty';
        empty.setAttribute('data-empty', '1');
        empty.tabIndex = -1;
        inheritAndvariScope(root, empty);
        daysEl.appendChild(empty);
      }
      for (var d = 1; d <= daysInMonth; d++) {
        var btn = document.createElement('button');
        btn.type = 'button';
        btn.className = dayClass;
        btn.setAttribute('data-dtp-day', String(d));
        btn.textContent = String(d);
        inheritAndvariScope(root, btn);
        if (selected && selected.y === view.getFullYear() && selected.m === view.getMonth() + 1 && selected.d === d) { btn.classList.add('is-selected'); btn.setAttribute('data-selected', '1'); }
        if (today.getFullYear() === view.getFullYear() && today.getMonth() === view.getMonth() && today.getDate() === d) { btn.classList.add('is-today'); btn.setAttribute('data-today', '1'); }
        btn.addEventListener('click', (function (day) {
          return function (ev) {
            ev.preventDefault();
            ev.stopPropagation();
            selected = { y: view.getFullYear(), m: view.getMonth() + 1, d: day, hh: timeH, mm: timeM };
            render();
            sync(true);
          };
        })(d));
        daysEl.appendChild(btn);
      }
      if (timeInput) timeInput.value = pad(timeH) + ':' + pad(timeM);
    }
    function setOpen(open) {
      panel.hidden = !open;
      root.setAttribute('data-state', open ? 'open' : 'closed');
      trigger.setAttribute('aria-expanded', open ? 'true' : 'false');
      if (open) {
        closeOtherPickers(root);
        if (selected) view = new Date(selected.y, selected.m - 1, 1);
        else { var t = new Date(); view = new Date(t.getFullYear(), t.getMonth(), 1); }
        render();
        panel.classList.remove('is-up');
        panel.removeAttribute('data-up');
        var pr = panel.getBoundingClientRect();
        var tr = trigger.getBoundingClientRect();
        if (pr.bottom > window.innerHeight - 8 && tr.top > pr.height + 12) { panel.classList.add('is-up'); panel.setAttribute('data-up', '1'); }
      }
    }
    trigger.addEventListener('click', function (ev) {
      ev.preventDefault();
      ev.stopPropagation();
      setOpen(panel.hidden);
    });
    var prev = root.querySelector('[data-dtp-prev]');
    if (prev) prev.addEventListener('click', function (ev) { ev.preventDefault(); view.setMonth(view.getMonth() - 1); render(); });
    var next = root.querySelector('[data-dtp-next]');
    if (next) next.addEventListener('click', function (ev) { ev.preventDefault(); view.setMonth(view.getMonth() + 1); render(); });
    if (timeInput) {
      timeInput.addEventListener('input', function () {
        var m = /^(\d{2}):(\d{2})/.exec(timeInput.value || '');
        if (!m) return;
        timeH = parseInt(m[1], 10) || 0;
        timeM = parseInt(m[2], 10) || 0;
        if (selected) { selected.hh = timeH; selected.mm = timeM; sync(false); }
      });
      timeInput.addEventListener('change', function () {
        var m = /^(\d{2}):(\d{2})/.exec(timeInput.value || '');
        if (!m) return;
        timeH = parseInt(m[1], 10) || 0;
        timeM = parseInt(m[2], 10) || 0;
        if (selected) { selected.hh = timeH; selected.mm = timeM; sync(true); }
      });
    }
    var clear = root.querySelector('[data-dtp-clear]');
    if (clear) clear.addEventListener('click', function (ev) { ev.preventDefault(); selected = null; render(); sync(true); setOpen(false); });
    var todayBtn = root.querySelector('[data-dtp-today]');
    if (todayBtn) todayBtn.addEventListener('click', function (ev) {
      ev.preventDefault();
      var t = new Date();
      selected = { y: t.getFullYear(), m: t.getMonth() + 1, d: t.getDate(), hh: t.getHours(), mm: t.getMinutes() };
      timeH = selected.hh; timeM = selected.mm;
      view = new Date(selected.y, selected.m - 1, 1);
      render(); sync(true); setOpen(false);
    });
    document.addEventListener('click', function (ev) {
      if (!root.contains(ev.target) && !panel.hidden) setOpen(false);
    });
    document.addEventListener('keydown', function (ev) {
      if (ev.key === 'Escape' && !panel.hidden) { setOpen(false); trigger.focus(); }
    });
    render();
    sync(false);
    root.setAttribute('data-state', panel.hidden ? 'closed' : 'open');
  }

  function scanEnhancements() {
    document.querySelectorAll('[data-andvari-command]').forEach(initCommand);
    document.querySelectorAll('[data-andvari-combobox]').forEach(initCombobox);
    document.querySelectorAll('[data-andvari-select]').forEach(initSelect);
    document.querySelectorAll('[data-andvari-tabs]').forEach(initTabs);
    document.querySelectorAll('[data-andvari-tag-input]').forEach(initTagInput);
    document.querySelectorAll('[data-andvari-datetime-picker]').forEach(initDateTimePicker);
    document.querySelectorAll('[data-andvari-datetime-range]').forEach(initDateTimeRangePicker);
    document.querySelectorAll('[data-andvari-dropdown]').forEach(initDropdownKeys);
    document.querySelectorAll('[data-andvari-dialog]').forEach(initDialogFocus);
    document.querySelectorAll('details[data-andvari-combobox], details[data-andvari-select], details[data-andvari-dropdown], details[data-andvari-popover]').forEach(initDetailsState);
    document.querySelectorAll('[data-slot="switch"], [data-slot="checkbox"]').forEach(initSwitchState);
  }

  window.Andvari = window.Andvari || {};
  window.Andvari.openDialog = openDialog;
  window.Andvari.closeDialog = closeDialog;
  window.Andvari.toast = toast;

  document.addEventListener('click', function (ev) {
    var opener = ev.target && ev.target.closest ? ev.target.closest('[data-dialog-open]') : null;
    if (opener) {
      ev.preventDefault();
      var ownerMenu = opener.closest ? opener.closest('[data-andvari-dropdown]') : null;
      if (ownerMenu) ownerMenu.removeAttribute('open');
      openDialog(opener.getAttribute('data-dialog-open'), opener);
      return;
    }
    var closer = ev.target && ev.target.closest ? ev.target.closest('[data-dialog-close]') : null;
    if (closer) {
      ev.preventDefault();
      closeDialog(closer.closest('dialog'));
      return;
    }
    var commandItem = ev.target && ev.target.closest ? ev.target.closest('[data-command-item]') : null;
    if (commandItem) {
      var cmdDialog = commandItem.closest('dialog');
      if (cmdDialog) closeDialog(cmdDialog);
    }
    var dialog = ev.target;
    if (dialog && dialog.tagName === 'DIALOG' && dialog.hasAttribute('data-andvari-dialog')) {
      var r = dialog.getBoundingClientRect();
      if (ev.clientX < r.left || ev.clientX > r.right || ev.clientY < r.top || ev.clientY > r.bottom) closeDialog(dialog);
      return;
    }
    if (!(ev.target && ev.target.closest && ev.target.closest('[data-andvari-dropdown], [data-andvari-popover]'))) {
      document.querySelectorAll('[data-andvari-dropdown][open], [data-andvari-popover][open]').forEach(function (el) { el.removeAttribute('open'); });
    }
  });

  document.addEventListener('keydown', function (ev) {
    if (ev.key === 'Escape') {
      document.querySelectorAll('[data-andvari-dropdown][open], [data-andvari-popover][open]').forEach(function (el) { el.removeAttribute('open'); });
    }
  });

  document.addEventListener('keydown', function (ev) {
    if ((ev.metaKey || ev.ctrlKey) && !ev.altKey && (ev.key === 'k' || ev.key === 'K')) {
      var cmdDialog = document.getElementById('command-dialog');
      if (cmdDialog) {
        ev.preventDefault();
        if (cmdDialog.open) {
          closeDialog(cmdDialog);
        } else {
          openDialog('command-dialog', document.activeElement || null);
          var cmdInput = cmdDialog.querySelector('[data-andvari-command-input]');
          if (cmdInput) setTimeout(function () { try { cmdInput.focus(); } catch (e) {} }, 0);
        }
      }
      return;
    }
    var tab = ev.target && ev.target.closest ? ev.target.closest('[data-andvari-tabs] > a, [data-andvari-tabs] > button') : null;
    if (!tab) return;
    var root = tab.closest('[data-andvari-tabs]');
    var tabs = Array.prototype.slice.call(root.querySelectorAll(':scope > a, :scope > button'));
    if (tabs.length === 0) return;
    var idx = tabs.indexOf(tab);
    var next = -1;
    if (ev.key === 'ArrowRight' || ev.key === 'ArrowDown') next = (idx + 1) % tabs.length;
    else if (ev.key === 'ArrowLeft' || ev.key === 'ArrowUp') next = (idx - 1 + tabs.length) % tabs.length;
    else if (ev.key === 'Home') next = 0;
    else if (ev.key === 'End') next = tabs.length - 1;
    if (next >= 0) {
      ev.preventDefault();
      tabs[next].focus();
      if (tabs[next].click && tabs[next].tagName !== 'SUMMARY') tabs[next].click();
    }
  });

  function initAll() {
    scanFlash(document);
    scanEnhancements();
  }
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', initAll);
  } else {
    initAll();
  }
  var observer = new MutationObserver(function () { scanFlash(document); scanEnhancements(); });
  observer.observe(document.documentElement || document, { childList: true, subtree: true });
})();
