/* Andvari progressive UI helpers: Dialog / Dropdown / Toast. */
(function () {
  'use strict';

  function openDialog(id, trigger) {
    var dialog = document.getElementById(id);
    if (!dialog) return null;
    if (trigger && trigger.getAttribute) {
      var confirmId = trigger.getAttribute('data-confirm-id');
      if (confirmId != null && confirmId !== '') {
        dialog.querySelectorAll('[data-confirm-id]').forEach(function (input) {
          if (input && 'value' in input) input.value = confirmId;
        });
      }
    }
    if (typeof dialog.showModal === 'function') {
      if (!dialog.open) dialog.showModal();
    } else {
      dialog.setAttribute('open', '');
    }
    return dialog;
  }

  function closeDialog(dialog) {
    if (!dialog) return;
    if (typeof dialog.close === 'function') {
      if (dialog.open) dialog.close();
    } else {
      dialog.removeAttribute('open');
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

  window.Andvari = window.Andvari || {};
  window.Andvari.openDialog = openDialog;
  window.Andvari.closeDialog = closeDialog;
  window.Andvari.toast = toast;

  document.addEventListener('click', function (ev) {
    var opener = ev.target && ev.target.closest ? ev.target.closest('[data-dialog-open]') : null;
    if (opener) {
      ev.preventDefault();
      openDialog(opener.getAttribute('data-dialog-open'), opener);
      return;
    }
    var closer = ev.target && ev.target.closest ? ev.target.closest('[data-dialog-close]') : null;
    if (closer) {
      ev.preventDefault();
      closeDialog(closer.closest('dialog'));
      return;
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

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', function () { scanFlash(document); });
  } else {
    scanFlash(document);
  }
  var observer = new MutationObserver(function () { scanFlash(document); });
  observer.observe(document.documentElement || document, { childList: true, subtree: true });
})();
