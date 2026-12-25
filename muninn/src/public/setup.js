/* First-run setup: show object-storage settings for S3 / QingStor backends. */
(function () {
  'use strict';
  function fieldValue(form) {
    var el = form.querySelector('input[name="storage_backend"], select[name="storage_backend"]');
    return el ? String(el.value || '') : '';
  }
  function sync(form) {
    var panel = form.querySelector('[data-setup-s3]');
    if (!panel) return;
    var backend = fieldValue(form).toLowerCase();
    panel.hidden = backend !== 's3' && backend !== 'qingstor';
  }
  function init() {
    document.querySelectorAll('.setup-form').forEach(function (form) {
      if (form.dataset.setupBound === '1') { sync(form); return; }
      form.dataset.setupBound = '1';
      sync(form);
      form.addEventListener('change', function (ev) {
        if (ev.target && ev.target.name === 'storage_backend') sync(form);
      });
    });
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();
})();
