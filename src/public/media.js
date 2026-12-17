/* Media library upload helper (raw binary POST to /api/uploads). */
(function () {
  'use strict';
  function initMediaUpload(input) {
    if (input.dataset.mediaBound === '1') return;
    input.dataset.mediaBound = '1';
    input.addEventListener('change', function () {
      var file = input.files && input.files[0];
      if (!file) return;
      var status = document.querySelector('[data-media-status]');
      if (status) status.textContent = 'Uploading…';
      fetch('/api/uploads', {
        method: 'POST',
        headers: { 'Content-Type': file.type || 'application/octet-stream' },
        body: file,
      }).then(function (resp) {
        return resp.json().then(function (data) { return { ok: resp.ok, data: data }; });
      }).then(function (r) {
        if (!r.ok || !r.data || !r.data.ok) throw new Error((r.data && r.data.error) || 'Upload failed');
        if (status) status.textContent = 'Uploaded. Reloading…';
        window.location.reload();
      }).catch(function (err) {
        if (status) status.textContent = (err && err.message) || 'Upload failed';
        input.value = '';
      });
    });
  }
  function scan() {
    var inputs = document.querySelectorAll('[data-media-input]');
    for (var i = 0; i < inputs.length; i++) initMediaUpload(inputs[i]);
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', scan);
  else scan();
})();
