/* Small progressive client interactions for public pages (claps). */
(function () {
  'use strict';

  var states = new WeakMap();

  function readInt(el, name, fallback) {
    var v = el.getAttribute(name);
    var n = parseInt(v == null ? '' : v, 10);
    return isFinite(n) ? n : fallback;
  }

  function findTotal(btn) {
    var root = btn && btn.closest ? btn.closest('.story-react') : null;
    if (root) return root.querySelector('[data-clap-total]');
    return btn && btn.parentNode ? btn.parentNode.querySelector('[data-clap-total]') : null;
  }

  function paint(btn, st) {
    var totalEl = findTotal(btn);
    if (totalEl) totalEl.textContent = String(st.total + st.pending);
    var mine = st.mine + st.pending;
    btn.setAttribute('data-clap-mine', String(mine));
    btn.classList.toggle('is-clapped', mine > 0);
    btn.classList.toggle('is-maxed', mine >= st.max);
    btn.setAttribute('aria-pressed', mine > 0 ? 'true' : 'false');
  }

  function flush(btn, st) {
    if (st.sending) { st.dirty = true; return; }
    if (st.pending <= 0) return;
    var count = st.pending;
    st.pending = 0;
    st.sending = true;
    st.dirty = false;
    var body = new URLSearchParams();
    body.set('story_id', btn.getAttribute('data-story-id') || '');
    body.set('count', String(count));
    var controls = btn.closest ? btn.closest('[data-clap-controls]') : null;
    fetch('/fragments/clap', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
        'X-Huginn-Fragment': '1',
      },
      credentials: 'same-origin',
      body: body.toString(),
    }).then(function (resp) {
      return resp.text().then(function (html) { return { ok: resp.ok, html: html }; });
    }).then(function (r) {
      if (r.ok && r.html && controls && window.Huginn && typeof window.Huginn.morphFragment === 'function') {
        window.Huginn.morphFragment(controls, r.html);
        var fresh = controls.querySelector('[data-clap-button]');
        if (fresh) {
          st.total = readInt(fresh, 'data-clap-count', st.total);
          st.mine = readInt(fresh, 'data-clap-mine', st.mine);
          st.max = readInt(fresh, 'data-clap-max', st.max);
        }
      }
      st.sending = false;
      paint(btn, st);
      if (st.pending > 0) flush(btn, st);
    }).catch(function () {
      st.sending = false;
      paint(btn, st);
    });
  }

  function initClap(btn) {
    if (states.has(btn)) return;
    var st = {
      total: readInt(btn, 'data-clap-count', 0),
      mine: readInt(btn, 'data-clap-mine', 0),
      max: readInt(btn, 'data-clap-max', 50),
      pending: 0,
      sending: false,
      dirty: false,
      timer: null,
    };
    states.set(btn, st);
    // Seed total display from the count span in case the button omitted it.
    var totalEl = findTotal(btn);
    if (totalEl) {
      var shown = parseInt(totalEl.textContent || '0', 10);
      if (isFinite(shown)) st.total = shown;
    }
    btn.addEventListener('click', function () {
      if (st.mine + st.pending >= st.max) return;
      st.pending += 1;
      btn.classList.add('is-clapping');
      paint(btn, st);
      if (st.timer) clearTimeout(st.timer);
      st.timer = setTimeout(function () {
        btn.classList.remove('is-clapping');
        flush(btn, st);
      }, 280);
    });
    paint(btn, st);
  }

  /* Avatar upload on the settings page: raw binary POST to /api/uploads. */
  function uploadImage(file) {
    return fetch('/api/uploads', {
      method: 'POST',
      headers: { 'Content-Type': file.type || 'application/octet-stream' },
      body: file,
    }).then(function (resp) {
      return resp.json().then(function (data) {
        if (!resp.ok || !data || !data.ok) throw new Error((data && data.error) || 'Upload failed');
        return data.url;
      });
    });
  }

  function paintAvatar(form, url) {
    var preview = form.querySelector('[data-avatar-preview]');
    if (!preview) return;
    if (url) {
      preview.innerHTML = '';
      var img = document.createElement('img');
      img.className = 'avatar-img';
      img.setAttribute('alt', 'Your avatar');
      img.src = url;
      preview.appendChild(img);
    } else {
      preview.innerHTML = '';
      var span = document.createElement('span');
      span.className = 'avatar-initial';
      var nameField = form.querySelector('input[name="display_name"]');
      var name = (nameField && nameField.value || '').trim();
      span.textContent = name ? Array.from(name)[0] : '?';
      preview.appendChild(span);
    }
  }

  function hasAvatarNode(node) {
    return !!(node && node.getAttribute && node.getAttribute('data-avatar-init') === '1');
  }

  function initAvatar(form) {
    if (hasAvatarNode(form)) return;
    form.setAttribute('data-avatar-init', '1');
    var hidden = form.querySelector('[data-avatar-value]');
    var input = form.querySelector('[data-avatar-input]');
    var pick = form.querySelector('[data-avatar-pick]');
    var remove = form.querySelector('[data-avatar-remove]');
    if (pick && input) {
      pick.addEventListener('click', function () { input.click(); });
    }
    if (input && hidden) {
      input.addEventListener('change', function () {
        var file = input.files && input.files[0];
        if (!file) return;
        pick.disabled = true;
        if (pick) pick.textContent = 'Uploading…';
        uploadImage(file).then(function (url) {
          hidden.value = url;
          paintAvatar(form, url);
        }).catch(function (err) {
          if (pick) pick.textContent = err.message || 'Upload failed';
          return;
        }).then(function () {
          if (pick) { pick.disabled = false; if (pick.textContent === 'Uploading…') pick.textContent = 'Upload photo'; }
          input.value = '';
        });
      });
    }
    if (remove && hidden) {
      remove.addEventListener('click', function () {
        hidden.value = '';
        paintAvatar(form, '');
      });
    }
    var nameField = form.querySelector('input[name="display_name"]');
    if (nameField) {
      nameField.addEventListener('input', function () {
        if (hidden && hidden.value) return;
        paintAvatar(form, '');
      });
    }
  }

  function scanAvatars(root) {
    var scope = root && root.querySelectorAll ? root : document;
    var forms = scope.querySelectorAll('form[action="/settings"]');
    for (var i = 0; i < forms.length; i++) initAvatar(forms[i]);
  }

  function initCopyInvite(btn) {
    if (btn.getAttribute('data-copy-ready') === '1') return;
    btn.setAttribute('data-copy-ready', '1');
    btn.addEventListener('click', function () {
      var row = btn.closest ? btn.closest('.invite-link-row') : null;
      var input = row ? row.querySelector('.invite-link') : null;
      if (!input) return;
      var text = input.value || '';
      var done = function () {
        var old = btn.textContent;
        btn.textContent = 'Copied';
        setTimeout(function () { btn.textContent = old || 'Copy link'; }, 1200);
      };
      var fallback = function () {
        input.focus();
        if (input.select) input.select();
        try { document.execCommand('copy'); done(); } catch (err) {}
      };
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(done).catch(fallback);
      } else {
        fallback();
      }
    });
  }

  function scan(root) {
    var scope = root && root.querySelectorAll ? root : document;
    var nodes = scope.querySelectorAll('[data-clap-button]');
    for (var i = 0; i < nodes.length; i++) initClap(nodes[i]);
    var copyBtns = scope.querySelectorAll('[data-copy-invite-link]');
    for (var j = 0; j < copyBtns.length; j++) initCopyInvite(copyBtns[j]);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', function () { scan(document); scanAvatars(document); });
  } else {
    scan(document); scanAvatars(document);
  }
  var observer = new MutationObserver(function () { scan(document); scanAvatars(document); });
  observer.observe(document.documentElement || document, { childList: true, subtree: true });
})();
