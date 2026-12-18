/* Admin lists: bulk selection toolbars (stories, comments). */
(function () {
  'use strict';

  function initBulkForm(form) {
    if (!form || form.dataset.bulkBound === '1') return;
    var boxes = Array.prototype.slice.call(document.querySelectorAll('[data-bulk-select]'));
    if (!boxes.length) return;
    form.dataset.bulkBound = '1';
    var selectAll = form.querySelector('[data-select-all]');
    var count = form.querySelector('[data-bulk-count]');
    var hidden = form.querySelector('[data-bulk-ids]');
    var noun = form.getAttribute('data-bulk-noun') || 'item';
    var plural = form.getAttribute('data-bulk-plural') || (noun + 's');

    function selected() {
      return boxes.filter(function (box) { return box.checked; }).map(function (box) { return box.value; });
    }

    function update() {
      var ids = selected();
      if (count) count.textContent = ids.length === 0 ? '0 selected' : ids.length + ' ' + (ids.length === 1 ? noun : plural) + ' selected';
      if (selectAll) {
        selectAll.checked = ids.length > 0 && ids.length === boxes.length;
        selectAll.indeterminate = ids.length > 0 && ids.length < boxes.length;
      }
      form.classList.toggle('has-selection', ids.length > 0);
    }

    boxes.forEach(function (box) { box.addEventListener('change', update); });
    if (selectAll) {
      selectAll.addEventListener('change', function () {
        boxes.forEach(function (box) { box.checked = selectAll.checked; });
        update();
      });
    }
    form.addEventListener('submit', function (ev) {
      var ids = selected();
      if (ids.length === 0) {
        ev.preventDefault();
        if (count) count.textContent = 'Select at least one ' + noun;
        return;
      }
      if (hidden) hidden.value = ids.join(',');
    });
    update();
  }

  function initAll() {
    document.querySelectorAll('[data-bulk-form]').forEach(initBulkForm);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', initAll);
  } else {
    initAll();
  }
  var observer = new MutationObserver(initAll);
  observer.observe(document.documentElement || document, { childList: true, subtree: true });
})();
