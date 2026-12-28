/* Load page-specific scripts only where their DOM hooks are present.
   Initial pages receive exact <script> tags from the server; this also loads
   the right script after Huginn soft navigations swap the route island. */
(function () {
  'use strict';
  var entries = [
    { src: '/editor.js', selector: '[data-editor-form]' },
    { src: '/interactions.js', selector: '[data-clap-button], [data-avatar-input], [data-copy-invite-link]' },
    { src: '/media.js', selector: '[data-media-input], [data-media-replace]' },
    { src: '/branding.js', selector: '[data-branding-form]' },
    { src: '/presence.js', selector: '[data-editor-presence]' },
    { src: '/presence-list.js', selector: '[data-presence-story]' },
    { src: '/admin-stories.js', selector: '[data-bulk-form]' },
    { src: '/setup.js', selector: '.setup-form' },
    { src: '/telemetry-ui.js', selector: '[data-telemetry-ui]' },
    { src: '/analytics-ui.js', selector: '[data-analytics-ui]' }
  ];
  var loaded = {};
  function markExisting() {
    document.querySelectorAll('script[src]').forEach(function (el) {
      var src = el.getAttribute('src') || '';
      try { loaded[new URL(src, location.href).pathname] = true; } catch (err) { loaded[src] = true; }
    });
  }
  function load(path) {
    if (loaded[path]) return;
    loaded[path] = true;
    var map = window.__HUGINN_ASSETS || {};
    var el = document.createElement('script');
    el.src = map[path] || path;
    el.async = false;
    el.setAttribute('data-muninn-lazy', path);
    el.addEventListener('load', function () { el.setAttribute('data-muninn-loaded', '1'); });
    (document.body || document.documentElement).appendChild(el);
  }
  function scan() {
    for (var i = 0; i < entries.length; i++) {
      if (!loaded[entries[i].src] && document.querySelector(entries[i].selector)) load(entries[i].src);
    }
  }
  markExisting();
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', scan);
  else scan();
  var scheduled = false;
  function schedule() {
    if (scheduled) return;
    scheduled = true;
    var flush = function () { scheduled = false; scan(); };
    if (typeof window.requestAnimationFrame === 'function') window.requestAnimationFrame(flush);
    else setTimeout(flush, 0);
  }
  if (typeof MutationObserver === 'function') {
    var observer = new MutationObserver(schedule);
    observer.observe(document.documentElement || document, { childList: true, subtree: true });
  }
})();

/* Preserve the workspace sidebar scroll position across full and soft navigations. */
(function () {
  'use strict';
  var KEY = 'huginn-admin-nav-scroll';
  var storedTop = 0;
  try {
    var initial = window.sessionStorage.getItem(KEY);
    if (initial !== null) storedTop = parseInt(initial, 10) || 0;
  } catch (err) {}
  var currentNav = null;
  var restoring = false;
  function nav() { return document.querySelector('.admin-nav'); }
  function persist() {
    try { window.sessionStorage.setItem(KEY, String(storedTop)); } catch (err) {}
  }
  function bindNav() {
    var n = nav();
    if (!n || n === currentNav) return;
    currentNav = n;
    if (storedTop <= 0) return;
    restoring = true;
    var apply = function () {
      if (currentNav !== n) return;
      var max = Math.max(0, n.scrollHeight - n.clientHeight);
      n.scrollTop = Math.min(storedTop, max);
    };
    apply();
    requestAnimationFrame(apply);
    setTimeout(apply, 80);
    setTimeout(function () { apply(); restoring = false; }, 260);
  }
  document.addEventListener('scroll', function (ev) {
    var t = ev.target;
    if (!t || !t.classList || !t.classList.contains('admin-nav')) return;
    if (t !== currentNav || restoring) return;
    storedTop = t.scrollTop || 0;
    persist();
  }, true);
  window.addEventListener('pagehide', function () {
    var n = nav();
    if (n && !restoring) {
      storedTop = n.scrollTop || 0;
      persist();
    }
  });
  if (typeof MutationObserver === 'function') {
    new MutationObserver(bindNav).observe(document.documentElement || document, { childList: true, subtree: true });
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', bindNav);
  else bindNav();
  window.addEventListener('huginn:navigate', function () {
    setTimeout(bindNav, 0);
    setTimeout(bindNav, 100);
  });
})();

/* Shared HTML5 drag-sort engine for workspace lists.
   Bind a container with item/handle selectors; onDrop receives the reordered
   item elements only when the order actually changed. */
(function () {
  'use strict';
  if (window.HuginnSortable) return;
  var DRAG_CLASS = 'is-dragging';
  function bind(container, options) {
    if (!container) return null;
    if (container.__huginnSortable) return container.__huginnSortable;
    var opts = options || {};
    var itemSelector = opts.itemSelector || '[data-sortable-item]';
    var handleSelector = opts.handleSelector || '';
    var dragClass = opts.draggingClass || DRAG_CLASS;
    var horizontal = !!opts.horizontal;
    var dragging = null;
    var startOrder = [];
    function items() {
      return Array.prototype.slice.call(container.querySelectorAll(itemSelector));
    }
    function targetItem(ev) {
      var t = ev.target;
      if (!t || !t.closest) return null;
      if (handleSelector) {
        var handle = t.closest(handleSelector);
        if (!handle || !container.contains(handle)) return null;
        t = handle;
      }
      var item = t.closest(itemSelector);
      if (!item || !container.contains(item)) return null;
      return item;
    }
    function onStart(ev) {
      if (dragging) return;
      var item = targetItem(ev);
      if (!item) return;
      dragging = item;
      startOrder = items();
      item.classList.add(dragClass);
      if (ev.dataTransfer) {
        ev.dataTransfer.effectAllowed = 'move';
        try {
          var id = item.getAttribute('data-sort-id') || item.getAttribute('data-tag-id') || item.getAttribute('data-partner-id') || item.getAttribute('data-row-index') || '';
          ev.dataTransfer.setData('text/plain', id);
        } catch (e) {}
        try { ev.dataTransfer.setDragImage(item, 16, 16); } catch (e) {}
      }
    }
    function onOver(ev) {
      if (!dragging) return;
      var target = ev.target && ev.target.closest ? ev.target.closest(itemSelector) : null;
      if (!target || target === dragging || !container.contains(target)) return;
      ev.preventDefault();
      if (ev.dataTransfer) ev.dataTransfer.dropEffect = 'move';
      var rect = target.getBoundingClientRect();
      var before = horizontal
        ? ev.clientX < rect.left + rect.width / 2
        : ev.clientY < rect.top + rect.height / 2;
      if (before) container.insertBefore(dragging, target);
      else container.insertBefore(dragging, target.nextSibling);
    }
    function finish() {
      if (!dragging) return;
      var item = dragging;
      dragging = null;
      item.classList.remove(dragClass);
      var next = items();
      var changed = false;
      if (next.length === startOrder.length) {
        for (var i = 0; i < next.length; i++) {
          if (next[i] !== startOrder[i]) { changed = true; break; }
        }
      }
      if (changed && typeof opts.onDrop === 'function') opts.onDrop(next, startOrder, container);
    }
    function onDrop(ev) {
      if (!dragging) return;
      ev.preventDefault();
      finish();
    }
    container.addEventListener('dragstart', onStart);
    container.addEventListener('dragover', onOver);
    container.addEventListener('drop', onDrop);
    container.addEventListener('dragend', finish);
    var api = {
      destroy: function () {
        container.removeEventListener('dragstart', onStart);
        container.removeEventListener('dragover', onOver);
        container.removeEventListener('drop', onDrop);
        container.removeEventListener('dragend', finish);
        try { delete container.__huginnSortable; } catch (e) { container.__huginnSortable = null; }
      }
    };
    container.__huginnSortable = api;
    return api;
  }
  window.HuginnSortable = { bind: bind };
})();
