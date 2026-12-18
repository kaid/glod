/* List-row presence chips (Ghost-inspired): poll visible story ids. */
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
    return fetch('/api/presence', {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: body.toString(),
      keepalive: !!keepalive,
      credentials: 'same-origin'
    });
  }

  function el(tag, className, text) {
    var e = document.createElement(tag);
    if (className) e.className = className;
    if (text != null) e.textContent = text;
    return e;
  }

  function avatarFor(person) {
    var wrap = el('span', 'presence-avatar');
    wrap.setAttribute('data-presence-user', person.username || String(person.id));
    if (person.avatar) {
      var img = document.createElement('img');
      img.src = person.avatar;
      img.alt = '';
      wrap.appendChild(img);
    } else {
      wrap.textContent = person.initial || (person.display_name || '?').slice(0, 1).toUpperCase();
    }
    wrap.title = person.display_name || person.username || 'Someone';
    wrap.setAttribute('aria-label', wrap.title);
    return wrap;
  }

  function render(byStory) {
    slots.forEach(function (slot) {
      var id = slot.getAttribute('data-presence-story');
      var people = byStory && byStory[id];
      slot.textContent = '';
      if (!Array.isArray(people) || people.length === 0) return;
      var group = el('div', 'presence-group');
      var avatars = el('div', 'presence-avatars');
      people.slice(0, 3).forEach(function (p) { avatars.appendChild(avatarFor(p)); });
      if (people.length > 3) avatars.appendChild(el('span', 'presence-avatar', '+' + (people.length - 3)));
      group.appendChild(avatars);
      var names = people.map(function (p) { return p.display_name || p.username || 'Someone'; });
      var editing = people.some(function (p) { return p.editing; });
      var label = el('span', 'presence-label', people.length === 1 ? (names[0] + (editing ? ' is editing' : ' is viewing')) : (people.length + ' here'));
      label.title = names.join(', ');
      group.appendChild(label);
      slot.appendChild(group);
    });
  }

  function poll() {
    if (document.hidden) return;
    var ids = visibleIds();
    if (!ids.length) { render({}); lastIds = []; return; }
    if (inFlight) return;
    inFlight = true;
    lastIds = ids;
    post({ resources: ids.join(','), tab_id: tabId }, false).then(function (r) {
      if (!r.ok) return null;
      return r.json();
    }).then(function (data) {
      if (data && data.ok) render(data.by_story || {});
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
