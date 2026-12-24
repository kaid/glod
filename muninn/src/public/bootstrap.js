/* Load page-specific scripts only where their DOM hooks are present.
   Initial pages receive exact <script> tags from the server; this also loads
   the right script after Huginn soft navigations swap the route island. */
(function () {
  'use strict';
  var entries = [
    { src: '/editor.js', selector: '[data-editor-form]' },
    { src: '/interactions.js', selector: '[data-clap-button], [data-avatar-input], [data-copy-invite-link]' },
    { src: '/media.js', selector: '[data-media-input], [data-media-replace]' },
    { src: '/presence.js', selector: '[data-editor-presence]' },
    { src: '/presence-list.js', selector: '[data-presence-story]' },
    { src: '/admin-stories.js', selector: '[data-bulk-form]' },
    { src: '/setup.js', selector: '.setup-form' },
    { src: '/telemetry-ui.js', selector: '[data-telemetry-ui]' },
    { src: '/analytics-ui.js', selector: '[data-analytics-ui]' },
    { src: '/theme.js', selector: '[data-theme-home], [data-theme-toggle]' }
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
