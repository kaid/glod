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
