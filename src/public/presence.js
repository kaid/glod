/* Editor presence + soft editing lease awareness (Ghost-inspired). */
(function () {
  'use strict';
  var form = document.querySelector('[data-editor-form]');
  if (!form) return;
  var slot = document.querySelector('[data-editor-presence]');
  var storyField = form.querySelector('#story-id-field') || form.querySelector('input[name="id"]');
  if (!slot || !storyField) return;

  var tabId = 'tab-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 10);
  window.__huginnPresenceTabId = tabId;
  var currentStory = 0;
  var pollTimer = null;
  var checkTimer = null;
  var inFlight = false;
  var hidden = false;
  var takeoverPending = false;
  var lastActive = [];
  var pollDelay = 10000;
  var pauseUntil = 0;
  var channel = null;
  try {
    if (typeof BroadcastChannel === 'function') {
      channel = new BroadcastChannel('huginn-presence');
      channel.addEventListener('message', function (ev) {
        var msg = ev.data || {};
        if (msg.type === 'takeover' && storyId() > 0 && String(msg.story_id) === String(storyId()) && msg.tab_id !== tabId) {
          setTimeout(function () { poll(true); }, 50);
        }
      });
    }
  } catch (e) { channel = null; }

  function storyId() {
    var n = parseInt(storyField.value || '0', 10);
    return n > 0 ? n : 0;
  }

  function postFields(fields, keepalive) {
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

  function makeEl(tag, className, text) {
    var el = document.createElement(tag);
    if (className) el.className = className;
    if (text != null) el.textContent = text;
    return el;
  }

  function makeAvatar(person) {
    var wrap = document.createElement('span');
    wrap.className = 'presence-avatar';
    wrap.setAttribute('data-presence-user', person.username || String(person.id));
    if (person.avatar) {
      var img = document.createElement('img');
      img.src = person.avatar;
      img.alt = '';
      wrap.appendChild(img);
    } else {
      wrap.textContent = person.initial || (person.display_name || '?').slice(0, 1).toUpperCase();
    }
    var verb = person.editing ? 'is editing' : 'is viewing';
    wrap.title = (person.display_name || person.username || 'Someone') + ' ' + verb + ' this story';
    wrap.setAttribute('aria-label', wrap.title);
    return wrap;
  }

  function render(data) {
    slot.textContent = '';
    lastActive = Array.isArray(data.active) ? data.active : [];
    var lease = data.lease || null;
    if (lease && !lease.mine) {
      var warn = makeEl('div', 'presence-lease');
      warn.setAttribute('role', 'status');
      warn.appendChild(makeEl('span', '', (lease.display_name || lease.username || 'Someone') + ' is editing this story.'));
      var take = makeEl('button', 'presence-takeover', 'Take over');
      take.type = 'button';
      take.setAttribute('data-presence-takeover', '1');
      take.addEventListener('click', function () {
        takeoverPending = true;
        poll(true);
      });
      warn.appendChild(take);
      slot.appendChild(warn);
    } else if (lease && lease.mine && lease.tab_id && lease.tab_id !== tabId) {
      var otherTab = makeEl('div', 'presence-multi-tab');
      otherTab.setAttribute('role', 'status');
      otherTab.appendChild(makeEl('span', '', 'This story is being edited in another tab.'));
      var useTab = makeEl('button', 'presence-tab-takeover', 'Edit in this tab');
      useTab.type = 'button';
      useTab.setAttribute('data-presence-use-tab', '1');
      useTab.addEventListener('click', function () {
        takeoverPending = true;
        poll(true);
      });
      otherTab.appendChild(useTab);
      slot.appendChild(otherTab);
    } else if (lease && lease.mine && Number(data.own_editing_tabs || 0) > 1) {
      var tabs = Number(data.own_editing_tabs || 0);
      var openTabs = makeEl('div', 'presence-multi-tab');
      openTabs.setAttribute('role', 'status');
      openTabs.appendChild(makeEl('span', '', 'Also open in ' + (tabs - 1) + (tabs - 1 === 1 ? ' other tab.' : ' other tabs.')));
      slot.appendChild(openTabs);
    }
    if (lastActive.length > 0) {
      var group = makeEl('div', 'presence-group');
      var avatars = makeEl('div', 'presence-avatars');
      var shown = lastActive.slice(0, 4);
      shown.forEach(function (person) { avatars.appendChild(makeAvatar(person)); });
      if (lastActive.length > shown.length) {
        avatars.appendChild(makeEl('span', 'presence-avatar', '+' + (lastActive.length - shown.length)));
      }
      group.appendChild(avatars);
      var names = lastActive.map(function (p) { return p.display_name || p.username || 'Someone'; });
      var labelText = names.length === 1
        ? names[0] + (lastActive[0].editing ? ' is editing' : ' is viewing')
        : names.length + ' people here';
      var label = makeEl('span', 'presence-label', labelText);
      label.title = names.join(', ');
      group.appendChild(label);
      slot.appendChild(group);
    }
  }

  function poll(force) {
    var id = storyId();
    if (id <= 0) {
      slot.textContent = '';
      return;
    }
    if (!force && Date.now() < pauseUntil) return;
    if (inFlight && !force) return;
    if (hidden) return;
    inFlight = true;
    var fields = {
      story_id: String(id),
      tab_id: tabId,
      editing: '1',
      wants_lease: '1'
    };
    if (takeoverPending) fields.takeover = '1';
    postFields(fields, false).then(function (r) {
      if (r.status === 429) {
        var retry = parseInt(r.headers.get('Retry-After') || '10', 10);
        if (!isFinite(retry) || retry <= 0) retry = 10;
        if (retry > 60) retry = 60;
        pauseUntil = Date.now() + retry * 1000;
        pollDelay = Math.max(pollDelay, retry * 1000);
        return null;
      }
      if (!r.ok) return null;
      return r.json();
    }).then(function (data) {
      if (!data || !data.ok) return;
      pollDelay = 10000;
      if (takeoverPending && data.lease && data.lease.mine) {
        takeoverPending = false;
        document.dispatchEvent(new CustomEvent('huginn:presence-takeover'));
        if (channel) {
          try { channel.postMessage({ type: 'takeover', story_id: storyId(), tab_id: tabId }); } catch (e) {}
        }
      }
      render(data);
    }).catch(function () {
      pollDelay = Math.min(Math.max(pollDelay * 2, 10000), 60000);
    }).finally(function () {
      inFlight = false;
    });
  }

  function leave() {
    var id = storyId();
    if (id <= 0) return;
    postFields({ story_id: String(id), tab_id: tabId, leave: '1' }, true).catch(function () {});
  }

  function startPolling() {
    if (pollTimer) clearTimeout(pollTimer);
    pollTimer = setTimeout(function tick() {
      pollTimer = null;
      poll(false);
      if (!hidden) startPolling();
    }, pollDelay);
  }

  function stopPolling() {
    if (pollTimer) clearTimeout(pollTimer);
    pollTimer = null;
  }

  document.addEventListener('huginn:presence-conflict', function () {
    poll(true);
  });

  document.addEventListener('visibilitychange', function () {
    hidden = !!document.hidden;
    if (hidden) {
      leave();
      stopPolling();
    } else {
      poll(true);
      startPolling();
    }
  });

  window.addEventListener('pagehide', function () {
    leave();
    stopPolling();
  });

  checkTimer = setInterval(function () {
    var id = storyId();
    if (id !== currentStory) {
      currentStory = id;
      if (id > 0) poll(true);
      else slot.textContent = '';
    }
  }, 1000);

  currentStory = storyId();
  if (currentStory > 0) poll(true);
  startPolling();
})();
