/* Editor presence + soft editing lease awareness (fragment-driven UI). */
(function () {
  'use strict';
  var form = document.querySelector('[data-editor-form]');
  if (!form) return;
  var slot = document.querySelector('[data-editor-presence]');
  var storyField = form.querySelector('#story-id-field') || form.querySelector('input[name="id"]');
  if (!slot || !storyField) return;

  var tabId = '';
  try { tabId = window.sessionStorage.getItem('huginn-presence-tab') || ''; } catch (e) {}
  if (!tabId) {
    tabId = 'tab-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 10);
    try { window.sessionStorage.setItem('huginn-presence-tab', tabId); } catch (e) {}
  }
  window.__huginnPresenceTabId = tabId;
  var currentStory = 0;
  var pollTimer = null;
  var checkTimer = null;
  var inFlight = false;
  var hidden = false;
  var takeoverPending = false;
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
    return fetch('/fragments/presence', {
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

  function clearSlot() {
    slot.textContent = '';
    if (slot.setAttribute) slot.setAttribute('data-lease-mine', '0');
  }

  function applyFragment(html) {
    if (!html) return;
    if (window.Huginn && typeof window.Huginn.morphFragment === 'function') {
      window.Huginn.morphFragment(slot, html);
    } else {
      slot.innerHTML = html;
    }
  }

  function poll(force) {
    var id = storyId();
    if (id <= 0) {
      clearSlot();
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
      return r.text();
    }).then(function (html) {
      if (!html) return;
      pollDelay = 10000;
      applyFragment(html);
      var mine = slot.getAttribute && slot.getAttribute('data-lease-mine') === '1';
      if (takeoverPending && mine) {
        takeoverPending = false;
        document.dispatchEvent(new CustomEvent('huginn:presence-takeover'));
        if (channel) {
          try { channel.postMessage({ type: 'takeover', story_id: storyId(), tab_id: tabId }); } catch (e) {}
        }
      }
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

  slot.addEventListener('click', function (ev) {
    var target = ev.target && ev.target.closest
      ? ev.target.closest('[data-presence-takeover], [data-presence-use-tab]')
      : null;
    if (!target) return;
    takeoverPending = true;
    poll(true);
  });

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
      else clearSlot();
    }
  }, 1000);

  currentStory = storyId();
  if (currentStory > 0) poll(true);
  startPolling();
})();
