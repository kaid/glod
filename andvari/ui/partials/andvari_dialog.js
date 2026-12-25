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


