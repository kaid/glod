/* Admin stories list: bulk selection toolbar. */
(function () {
  'use strict';
  var form = document.querySelector('[data-bulk-form]');
  if (!form) return;
  var boxes = Array.prototype.slice.call(document.querySelectorAll('[data-story-select]'));
  var selectAll = form.querySelector('[data-select-all]');
  var count = form.querySelector('[data-bulk-count]');
  var hidden = form.querySelector('[data-bulk-ids]');
  if (!boxes.length) return;

  function selected() {
    return boxes.filter(function (box) { return box.checked; }).map(function (box) { return box.value; });
  }

  function update() {
    var ids = selected();
    if (count) count.textContent = ids.length === 0 ? '0 selected' : ids.length + (ids.length === 1 ? ' story selected' : ' stories selected');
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
      if (count) count.textContent = 'Select at least one story';
      return;
    }
    if (hidden) hidden.value = ids.join(',');
  });
  update();
})();
