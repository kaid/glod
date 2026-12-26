/* Admin lists: bulk selection toolbars (stories, comments, reports). */
(function () {
  'use strict';

  function forms() {
    return Array.prototype.slice.call(document.querySelectorAll('[data-bulk-form]'));
  }

  function boxesFor(form) {
    return Array.prototype.slice.call(document.querySelectorAll('[data-bulk-select]'));
  }

  function selectedFor(form) {
    return boxesFor(form).filter(function (box) { return box.checked; }).map(function (box) { return box.value; });
  }

  function nounFor(form) {
    return form.getAttribute('data-bulk-noun') || 'item';
  }

  function setChecked(box, checked) {
    box.checked = checked;
    var root = box.closest ? box.closest('[data-slot="checkbox"]') : null;
    if (root && root.setAttribute) root.setAttribute('data-state', checked ? 'checked' : 'unchecked');
  }

  function updateForm(form) {
    if (!form) return;
    var boxes = boxesFor(form);
    var selectAll = form.querySelector('[data-select-all]');
    var count = form.querySelector('[data-bulk-count]');
    var ids = selectedFor(form);
    var noun = nounFor(form);
    var plural = form.getAttribute('data-bulk-plural') || (noun + 's');
    if (count) {
      var nextText = ids.length === 0 ? '0 selected' : ids.length + ' ' + (ids.length === 1 ? noun : plural) + ' selected';
      if (count.textContent !== nextText) count.textContent = nextText;
    }
    if (selectAll) {
      setChecked(selectAll, ids.length > 0 && ids.length === boxes.length);
      selectAll.indeterminate = ids.length > 0 && ids.length < boxes.length;
    }
    if (form.classList.contains('has-selection') !== (ids.length > 0)) form.classList.toggle('has-selection', ids.length > 0);
  }

  function updateAll() {
    forms().forEach(updateForm);
  }

  document.addEventListener('change', function (ev) {
    var target = ev.target;
    if (!target || !target.matches) return;
    var form = target.closest ? target.closest('[data-bulk-form]') : null;
    if (!form && target.matches('[data-bulk-select]')) {
      // Checkboxes live in list rows outside the bulk <form>.
      form = document.querySelector('[data-bulk-form]');
    }
    if (!form) return;
    if (target.matches('[data-select-all]')) {
      boxesFor(form).forEach(function (box) { setChecked(box, target.checked); });
    } else if (!target.matches('[data-bulk-select]')) {
      return;
    }
    updateForm(form);
  });

  document.addEventListener('submit', function (ev) {
    var form = ev.target;
    if (!form || !form.matches || !form.matches('[data-bulk-form]')) return;
    var ids = selectedFor(form);
    if (ids.length === 0) {
      ev.preventDefault();
      var count = form.querySelector('[data-bulk-count]');
      if (count) count.textContent = 'Select at least one ' + nounFor(form);
      return;
    }
    var hidden = form.querySelector('[data-bulk-ids]');
    if (hidden) hidden.value = ids.join(',');
  }, true);

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', updateAll);
  } else {
    updateAll();
  }
  var observer = new MutationObserver(updateAll);
  observer.observe(document.documentElement || document, { childList: true, subtree: true });
})();
