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
    fetch('/api/claps', {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: body.toString(),
    }).then(function (resp) {
      return resp.json().then(function (data) { return { ok: resp.ok, data: data }; });
    }).then(function (r) {
      if (r.ok && r.data && r.data.ok) {
        st.total = r.data.total | 0;
        st.mine = r.data.mine | 0;
        if (r.data.max) st.max = r.data.max | 0;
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

  function scan(root) {
    var scope = root && root.querySelectorAll ? root : document;
    var nodes = scope.querySelectorAll('[data-clap-button]');
    for (var i = 0; i < nodes.length; i++) initClap(nodes[i]);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', function () { scan(document); });
  } else {
    scan(document);
  }
  var observer = new MutationObserver(function () { scan(document); });
  observer.observe(document.documentElement || document, { childList: true, subtree: true });
})();
