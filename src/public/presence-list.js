/* List-row presence chips (fragment-driven UI). */
(function () {
  'use strict';
  var slots = document.querySelectorAll('[data-presence-story]');
  if (!slots.length) return;
  var tabId = 'list-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 10);
  var timer = null;
  var inFlight = false;
  var lastIds = [];

  function visibleIds() {
    var out = [];
    var seen = {};
    var h = window.innerHeight || document.documentElement.clientHeight;
    slots.forEach(function (el) {
      var id = el.getAttribute('data-presence-story');
      if (!id || seen[id]) return;
      seen[id] = true;
      var row = el.closest ? (el.closest('.my-story, .story-row, .media-card') || el) : el;
      var rect = row.getBoundingClientRect();
      if (rect.bottom > -120 && rect.top < h + 120) {
        out.push(id);
        if (out.length >= 50) return;
      }
    });
    return out;
  }

  function post(fields, keepalive) {
    var body = new URLSearchParams();
    Object.keys(fields).forEach(function (k) { body.set(k, fields[k]); });
    return fetch('/fragments/presence_list', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
        'X-Huginn-Fragment': '1'
      },
      body: body.toString(),
      keepalive: !!keepalive,
      credentials: 'same-origin'
    });
  }

  function clearAll() {
    slots.forEach(function (slot) { slot.textContent = ''; });
  }

  function applyFragment(html) {
    var byId = {};
    var root = window.Huginn && typeof window.Huginn.parseFragment === 'function'
      ? window.Huginn.parseFragment(html)
      : null;
    if (root && root.querySelectorAll) {
      root.querySelectorAll('[data-presence-for]').forEach(function (node) {
        byId[node.getAttribute('data-presence-for')] = node.innerHTML;
      });
    }
    slots.forEach(function (slot) {
      var id = slot.getAttribute('data-presence-story');
      slot.innerHTML = byId[id] || '';
    });
  }

  function poll() {
    if (document.hidden) return;
    var ids = visibleIds();
    if (!ids.length) { clearAll(); lastIds = []; return; }
    if (inFlight) return;
    inFlight = true;
    lastIds = ids;
    post({ resources: ids.join(','), tab_id: tabId }, false).then(function (r) {
      if (!r.ok) return null;
      return r.text();
    }).then(function (html) {
      if (typeof html === 'string') applyFragment(html);
    }).catch(function () {}).finally(function () { inFlight = false; });
  }

  function leave() {
    if (!lastIds.length) return;
    post({ resources: lastIds.join(','), tab_id: tabId, leave: '1' }, true).catch(function () {});
  }

  function start() {
    if (timer) return;
    timer = setInterval(poll, 10000);
  }

  function stop() {
    if (timer) clearInterval(timer);
    timer = null;
  }

  document.addEventListener('visibilitychange', function () {
    if (document.hidden) {
      leave();
      stop();
    } else {
      poll();
      start();
    }
  });

  window.addEventListener('pagehide', function () {
    leave();
    stop();
  });

  poll();
  start();
})();
