/* Andvari progressive UI helpers: Dialog / Dropdown / Toast. */
(function () {
  'use strict';

  var DIALOG_FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]):not([type="hidden"]), select:not([disabled]), textarea:not([disabled]), summary:not([disabled]), [data-select-trigger], [tabindex]:not([tabindex="-1"])';
  var dialogScrollLocks = 0;
  var dialogPreviousOverflow = '';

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
      var target = dialog.querySelector('[data-andvari-command-input]') || dialog.querySelector('[autofocus]');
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
    dialog.addEventListener('close', function () {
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
    var items = [];
    var active = -1;
    function refresh() {
      items = filterItems(root, input ? input.value : '', '[data-combobox-item]');
      active = items.length > 0 ? 0 : -1;
      if (active >= 0) setActiveItem(items, active);
      if (empty) empty.style.display = items.length > 0 ? 'none' : 'block';
    }
    function itemLabel(el) {
      return el.getAttribute('data-label') || (el.textContent || '').trim();
    }
    if (hidden && label) {
      var currentItem = null;
      root.querySelectorAll('[data-combobox-item]').forEach(function (it) {
        if (currentItem) return;
        var val = it.getAttribute('data-value');
        if (val === null) val = (it.textContent || '').trim();
        if (val === hidden.value) currentItem = it;
      });
      if (currentItem) label.textContent = itemLabel(currentItem);
    }
    function selectItem(el) {
      if (!el) return;
      var value = el.getAttribute('data-value');
      if (value === null) value = (el.textContent || '').trim();
      if (hidden) hidden.value = value;
      if (label) label.textContent = itemLabel(el);
      items.forEach(function (it) { it.classList.remove('font-semibold'); });
      el.classList.add('font-semibold');
      root.removeAttribute('open');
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
    refresh();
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
      items.forEach(function (it) { it.setAttribute('aria-selected', it === el ? 'true' : 'false'); });
    }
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
      if (!el.hasAttribute('role')) el.setAttribute('role', 'tab');
      el.setAttribute('aria-selected', i === activeIdx ? 'true' : 'false');
      el.setAttribute('tabindex', i === activeIdx ? '0' : '-1');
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

  function scanEnhancements() {
    document.querySelectorAll('[data-andvari-command]').forEach(initCommand);
    document.querySelectorAll('[data-andvari-combobox]').forEach(initCombobox);
    document.querySelectorAll('[data-andvari-select]').forEach(initSelect);
    document.querySelectorAll('[data-andvari-tabs]').forEach(initTabs);
    document.querySelectorAll('[data-andvari-dropdown]').forEach(initDropdownKeys);
    document.querySelectorAll('[data-andvari-dialog]').forEach(initDialogFocus);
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
