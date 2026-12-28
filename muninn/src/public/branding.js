/* Site branding settings: upload/inspect custom logo and icon fields. */
(function () {
  'use strict';
  function readJson(res) {
    return res.json().then(function (data) { return { ok: res.ok, data: data }; });
  }
  function bindField(form, kind) {
    var input = form.querySelector('[data-branding-input="' + kind + '"]');
    var preview = form.querySelector('[data-branding-preview="' + kind + '"]');
    var source = form.querySelector('[data-branding-source="' + kind + '"]');
    var upload = form.querySelector('[data-branding-upload="' + kind + '"]');
    var clear = form.querySelector('[data-branding-clear="' + kind + '"]');
    var status = form.querySelector('[data-branding-status="' + kind + '"]');
    var labelUploading = form.getAttribute('data-label-uploading') || 'Uploading…';
    var labelUploaded = form.getAttribute('data-label-uploaded') || 'Uploaded';
    var labelFailed = form.getAttribute('data-label-upload-failed') || 'Upload failed';
    if (!input || !preview) return;
    if (input.__brandingBound) return;
    input.__brandingBound = true;
    var fallback = preview.getAttribute('data-default-src') || '';
    var fallbackLabel = preview.getAttribute('data-default-label') || 'Default';
    var customLabel = preview.getAttribute('data-custom-label') || 'Custom';
    function draw() {
      var value = String(input.value || '').trim();
      preview.src = value || fallback;
      if (source) source.textContent = value ? customLabel : fallbackLabel;
    }
    input.addEventListener('input', draw);
    if (clear) {
      clear.addEventListener('click', function () {
        input.value = '';
        if (upload) upload.value = '';
        draw();
      });
    }
    if (upload) {
      upload.addEventListener('change', function () {
        var file = upload.files && upload.files[0];
        if (!file) return;
        if (status) status.textContent = labelUploading;
        fetch('/api/uploads', {
          method: 'POST',
          credentials: 'same-origin',
          headers: { 'Content-Type': file.type || 'application/octet-stream' },
          body: file
        }).then(readJson).then(function (r) {
          if (!r.ok || !r.data || !r.data.ok) throw new Error((r.data && r.data.error) || labelFailed);
          input.value = r.data.url || '';
          draw();
          if (status) status.textContent = labelUploaded;
        }).catch(function (err) {
          if (status) status.textContent = (err && err.message) || labelFailed;
          upload.value = '';
        });
      });
    }
    draw();
  }
  function init() {
    Array.prototype.forEach.call(document.querySelectorAll('[data-branding-form]'), function (form) {
      bindField(form, 'logo');
      bindField(form, 'icon');
    });
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();
  window.addEventListener('huginn:navigate', init);
  if (typeof MutationObserver === 'function') new MutationObserver(init).observe(document.documentElement || document, { childList: true, subtree: true });
})();
