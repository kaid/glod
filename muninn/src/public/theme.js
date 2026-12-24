/* Public theme runtime: paper/ink toggle, editorial homepage motion, ticker,
   multi-select tag filter, story TOC, scroll progress and page-transition
   curtain. Loaded lazily by bootstrap.js. Every per-page binding is cleaned up
   when Huginn soft nav reuses/morphs DOM nodes, so delayed work (fonts, resize,
   observers) can never mutate the next page. */
(function () {
  'use strict';

  var doc = document;
  var root = doc.documentElement;
  var reducedMotion = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  var WIDE = 860;
  var EASE_IO = 'cubic-bezier(0.76, 0, 0.24, 1)';
  var $ = function (sel, scope) { return (scope || doc).querySelector(sel); };
  var $$ = function (sel, scope) { return Array.from((scope || doc).querySelectorAll(sel)); };
  var escHtml = function (value) {
    return String(value == null ? '' : value).replace(/[&<>"']/g, function (c) {
      return ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c];
    });
  };
  var pad = function (n) { return String(n).padStart(2, '0'); };

  /* ---- Theme mode (paper / ink) ----------------------------------------- */
  var THEME_KEY = 'muninn-theme-mode';

  function syncThemeUI() {
    var isInk = root.dataset.theme === 'ink';
    var toggle = $('[data-theme-toggle]');
    var meta = doc.querySelector('meta[name="theme-color"]');
    if (toggle) {
      var label = isInk ? 'Switch to paper theme' : 'Switch to ink theme';
      toggle.setAttribute('aria-label', label);
      toggle.setAttribute('title', label);
      toggle.setAttribute('aria-pressed', isInk ? 'true' : 'false');
    }
    if (meta) meta.setAttribute('content', isInk ? '#11110F' : '#F3F0E7');
  }

  function applyTheme(mode) {
    root.dataset.theme = mode === 'ink' ? 'ink' : 'paper';
    syncThemeUI();
  }

  try {
    var savedTheme = localStorage.getItem(THEME_KEY);
    if (savedTheme === 'ink' || savedTheme === 'paper') applyTheme(savedTheme);
  } catch (e) {}
  doc.addEventListener('click', function (event) {
    var toggle = event.target && event.target.closest ? event.target.closest('[data-theme-toggle]') : null;
    if (!toggle) return;
    var next = root.dataset.theme === 'ink' ? 'paper' : 'ink';
    applyTheme(next);
    try { localStorage.setItem(THEME_KEY, next); } catch (e) {}
  });
  syncThemeUI();

  /* ---- Scroll progress + sticky topbar state ---------------------------- */
  var progress = null;
  var topbar = null;
  var scrollTicking = false;

  function refreshChromeRefs() {
    progress = $('[data-scroll-progress]');
    topbar = $('[data-topbar]') || $('.site-header');
  }

  function updateScrollUI() {
    scrollTicking = false;
    var y = window.scrollY || window.pageYOffset || 0;
    var max = Math.max(1, root.scrollHeight - window.innerHeight);
    if (progress && progress.isConnected) progress.style.transform = 'scaleX(' + Math.min(1, Math.max(0, y / max)).toFixed(4) + ')';
    if (topbar && topbar.isConnected) topbar.classList.toggle('is-scrolled', y > 8);
  }

  function requestScrollUI() {
    if (scrollTicking) return;
    scrollTicking = true;
    window.requestAnimationFrame(updateScrollUI);
  }

  window.addEventListener('scroll', requestScrollUI, { passive: true });
  window.addEventListener('resize', requestScrollUI);

  /* ---- Home page: panels, ticker, tag filter, reveal -------------------- */
  function initHome(home) {
    root.classList.add('js');
    refreshChromeRefs();

    var cleanups = [];
    function listen(target, type, fn, opts) {
      if (!target || !target.addEventListener) return;
      target.addEventListener(type, fn, opts);
      cleanups.push(function () { target.removeEventListener(type, fn, opts); });
    }
    function alive() {
      return !!home && home.isConnected !== false && typeof home.hasAttribute === 'function' && home.hasAttribute('data-theme-home');
    }

    var rows = $$('.row[data-tags]', home);
    var totalBadge = $('[data-total-count]', home);
    var latestNote = $('[data-latest-note]', home);
    var tagFilterEl = $('[data-tag-filter]', home);
    var rowsEmpty = $('[data-rows-empty]', home);
    var rowsEmptyText = $('[data-rows-empty-text]', home);
    var defaultLatestNote = latestNote ? latestNote.textContent : '';
    var TOP_TAGS = 5;
    var selectedTags = new Set();
    var matchMode = 'or';
    var tagStats = [];
    var tagPanelOpen = false;
    var tagSearchValue = '';
    var rowObserver = null;
    var revealObserver = null;
    var tickerTimer = null;

    function normalizeTags(raw) {
      return String(raw || '').split(/[,，]/).map(function (t) { return t.trim(); }).filter(Boolean);
    }
    function rowTags(row) {
      return normalizeTags(row.getAttribute('data-tags'));
    }
    function collectTags() {
      var counts = new Map();
      var order = 0;
      rows.forEach(function (row) {
        rowTags(row).forEach(function (tag) {
          if (!counts.has(tag)) counts.set(tag, { name: tag, count: 0, order: order++ });
          counts.get(tag).count++;
        });
      });
      return Array.from(counts.values()).sort(function (a, b) {
        return b.count - a.count || a.order - b.order;
      });
    }

    /* Featured panel stage */
    var sel = $('[data-sel]', home);
    if (sel) {
      var panels = $$('.panel', sel);
      var active = Math.max(0, panels.findIndex(function (p) { return p.classList.contains('is-on'); }));
      var setActive = function (next) {
        if (!panels.length || !alive()) return;
        active = ((next % panels.length) + panels.length) % panels.length;
        panels.forEach(function (panel, i) {
          var on = i === active;
          panel.classList.toggle('is-on', on);
          panel.setAttribute('aria-selected', on ? 'true' : 'false');
        });
      };
      panels.forEach(function (panel, i) {
        listen(panel, 'pointerenter', function (event) {
          if (!alive()) return;
          if (event.pointerType === 'mouse' && window.innerWidth >= WIDE && i !== active) setActive(i);
        });
        listen(panel, 'click', function (event) {
          if (!alive()) return;
          if (i !== active) {
            event.preventDefault();
            setActive(i);
          }
        });
      });
      setActive(active);
      listen(doc, 'keydown', function (event) {
        if (!alive() || !sel.isConnected) return;
        if (event.metaKey || event.ctrlKey || event.altKey) return;
        var target = event.target;
        var tag = (target && target.tagName || '').toLowerCase();
        if (tag === 'input' || tag === 'textarea' || tag === 'select' || (target && target.isContentEditable)) return;
        if (event.key === 'ArrowLeft') setActive(active - 1);
        else if (event.key === 'ArrowRight') setActive(active + 1);
      });
    }

    /* Ticker: site tagline + hottest tags; seamless two-group loop */
    var tickerEl = $('.ticker', home);
    var tickerTrack = $('[data-ticker-track]', home);

    function tickerAlive() {
      return alive()
        && tickerEl && tickerEl.isConnected && tickerEl.classList && tickerEl.classList.contains('ticker')
        && tickerTrack && tickerTrack.isConnected && tickerTrack.classList && tickerTrack.classList.contains('ticker-track')
        && home.contains(tickerEl);
    }
    function tickerItems() {
      var items = [];
      var tagline = String(tickerEl && tickerEl.getAttribute('data-tagline') || '').trim();
      var siteName = String(tickerEl && tickerEl.getAttribute('data-site-name') || '').trim();
      if (tagline) items.push(tagline);
      collectTags().slice(0, 5).forEach(function (tag) { items.push('# ' + tag.name); });
      if (siteName) items.push(siteName);
      if (!items.length) items.push('MUNINN');
      return items;
    }
    function appendTickerItems(group, items) {
      items.forEach(function (text) {
        var span = doc.createElement('span');
        span.textContent = text;
        var star = doc.createElement('i');
        star.setAttribute('aria-hidden', 'true');
        star.textContent = '✳';
        group.appendChild(span);
        group.appendChild(star);
      });
    }
    function buildTicker() {
      tickerTimer = null;
      if (!tickerAlive()) return;
      var items = tickerItems();
      var group = doc.createElement('div');
      group.className = 'ticker-group';
      appendTickerItems(group, items);
      var target = Math.max(window.innerWidth + 240, 1200);
      var guard = 0;
      while (group.offsetWidth < target && guard < 12) {
        appendTickerItems(group, items);
        guard++;
      }
      var clone = group.cloneNode(true);
      tickerTrack.innerHTML = '';
      tickerTrack.appendChild(group);
      tickerTrack.appendChild(clone);
      var width = group.offsetWidth || 1200;
      var duration = Math.max(18, width / 78);
      tickerTrack.style.setProperty('--ticker-duration', duration.toFixed(1) + 's');
      tickerTrack.style.animation = 'none';
      void tickerTrack.offsetWidth;
      tickerTrack.style.animation = '';
    }
    if (tickerEl) {
      buildTicker();
      listen(window, 'resize', function () {
        if (!tickerAlive()) return;
        clearTimeout(tickerTimer);
        tickerTimer = setTimeout(buildTicker, 160);
      });
      if (doc.fonts && doc.fonts.ready) {
        doc.fonts.ready.then(function () { if (tickerAlive()) buildTicker(); });
      }
    }

    /* Multi-select tag filter (OR / AND) */
    function replayRow(row, index) {
      row.style.setProperty('--i', String(index));
      row.classList.remove('is-in');
      void row.offsetWidth;
      row.classList.add('is-in');
    }
    function tagButtonHtml(tag, extra) {
      var on = selectedTags.has(tag.name);
      return '<button class="tag-btn' + (extra ? ' is-extra' : '') + (on ? ' is-active' : '') + '" type="button" data-tag="' + escHtml(tag.name) + '" aria-pressed="' + (on ? 'true' : 'false') + '">' + escHtml(tag.name) + ' <span class="n">' + pad(tag.count) + '</span></button>';
    }
    function renderTagBar() {
      if (!tagFilterEl || !alive()) return;
      tagStats = collectTags();
      var bar = $('[data-tag-bar]', tagFilterEl);
      if (!bar) return;
      var top = tagStats.slice(0, TOP_TAGS);
      var topNames = new Set(top.map(function (t) { return t.name; }));
      var extras = tagStats.filter(function (t) { return selectedTags.has(t.name) && !topNames.has(t.name); });
      var html = '<button class="tag-btn tag-all' + (selectedTags.size === 0 ? ' is-active' : '') + '" type="button" data-tag-all aria-pressed="' + (selectedTags.size === 0 ? 'true' : 'false') + '">全部 <span class="n">' + pad(rows.length) + '</span></button>';
      top.forEach(function (tag) { html += tagButtonHtml(tag, false); });
      extras.forEach(function (tag) { html += tagButtonHtml(tag, true); });
      if (selectedTags.size >= 2) {
        html += '<button class="tag-btn tag-mode" type="button" data-tag-mode-toggle aria-label="Toggle tag match mode" title="' + (matchMode === 'and' ? '全部匹配 (AND)' : '任一匹配 (OR)') + '">' + (matchMode === 'and' ? 'AND' : 'OR') + '</button>';
      }
      html += '<button class="tag-btn tag-more' + (tagPanelOpen ? ' is-open' : '') + '" type="button" data-tag-more aria-expanded="' + (tagPanelOpen ? 'true' : 'false') + '" aria-controls="all-tags-panel">所有标签 <span class="n">' + pad(tagStats.length) + '</span> <span class="caret" aria-hidden="true">▾</span></button>';
      bar.innerHTML = html;
    }
    function renderTagPanelList() {
      if (!tagFilterEl || !alive()) return;
      var list = $('[data-tag-panel-list]', tagFilterEl);
      if (!list) return;
      var q = tagSearchValue.trim().toLowerCase();
      var filtered = tagStats.filter(function (t) { return !q || t.name.toLowerCase().indexOf(q) >= 0; });
      if (!filtered.length) {
        list.innerHTML = '<div class="tag-empty">没有匹配的标签</div>';
      } else {
        list.innerHTML = filtered.map(function (tag) {
          var on = selectedTags.has(tag.name);
          return '<button class="tag-choice" type="button" data-tag="' + escHtml(tag.name) + '" aria-pressed="' + (on ? 'true' : 'false') + '"><span class="tag-choice-name"><span class="tag-tick" aria-hidden="true">✓</span>' + escHtml(tag.name) + '</span><span class="tag-choice-count">' + pad(tag.count) + '</span></button>';
        }).join('');
      }
      var selInfo = $('[data-tag-selected]', tagFilterEl);
      if (selInfo) selInfo.textContent = selectedTags.size ? '已选 ' + selectedTags.size + ' 个' : '未选标签';
      var searchClear = $('[data-tag-search-clear]', tagFilterEl);
      if (searchClear) searchClear.hidden = tagSearchValue.length === 0;
      $$('[data-tag-mode]', tagFilterEl).forEach(function (btn) {
        btn.setAttribute('aria-pressed', btn.getAttribute('data-tag-mode') === matchMode ? 'true' : 'false');
      });
    }
    function renderTagPanelVisibility() {
      if (!tagFilterEl || !alive()) return;
      var panel = $('[data-tag-panel]', tagFilterEl);
      if (panel) panel.hidden = !tagPanelOpen;
      var search = $('[data-tag-search]', tagFilterEl);
      if (search && search.value !== tagSearchValue) search.value = tagSearchValue;
    }
    function updateLatestNote(matched) {
      if (!latestNote || !alive()) return;
      if (selectedTags.size === 0) {
        latestNote.textContent = defaultLatestNote || ('本期共 ' + pad(rows.length) + ' 篇 · 慢慢读完');
      } else {
        var modeLabel = selectedTags.size >= 2 ? (matchMode === 'and' ? ' AND · ' : ' OR · ') : ' · ';
        latestNote.textContent = '已选 ' + Array.from(selectedTags).join(' + ') + modeLabel + matched + ' 篇';
      }
    }
    function applyTagFilter() {
      if (!alive()) return;
      var any = selectedTags.size > 0;
      var visibleIndex = 0;
      rows.forEach(function (row) {
        var tags = rowTags(row);
        var match = true;
        if (any) {
          if (matchMode === 'and') {
            selectedTags.forEach(function (tag) { if (tags.indexOf(tag) < 0) match = false; });
          } else {
            match = tags.some(function (tag) { return selectedTags.has(tag); });
          }
        }
        if (match) {
          var wasHidden = row.hidden;
          row.hidden = false;
          row.style.setProperty('--i', String(visibleIndex));
          visibleIndex++;
          if (wasHidden) {
            if (reducedMotion) row.classList.add('is-in');
            else replayRow(row, visibleIndex - 1);
          }
        } else {
          row.hidden = true;
          row.classList.remove('is-in');
        }
      });
      if (totalBadge) totalBadge.textContent = pad(visibleIndex);
      updateLatestNote(visibleIndex);
      if (rowsEmpty) rowsEmpty.hidden = visibleIndex > 0;
      if (rowsEmptyText && visibleIndex === 0) {
        rowsEmptyText.textContent = matchMode === 'and' && selectedTags.size > 1
          ? '没有同时包含这些标签的文章。'
          : '没有匹配所选标签的文章。';
      }
      renderTagBar();
      renderTagPanelList();
    }
    function setPanelOpen(open) {
      tagPanelOpen = open;
      renderTagBar();
      renderTagPanelVisibility();
      if (open) renderTagPanelList();
    }
    function initTagFilter() {
      if (!tagFilterEl) return;
      tagStats = collectTags();
      tagFilterEl.innerHTML =
        '<div class="tag-bar" data-tag-bar role="group" aria-label="按标签筛选"></div>' +
        '<div class="tag-panel" id="all-tags-panel" data-tag-panel hidden role="dialog" aria-label="所有标签">' +
          '<div class="tag-panel-head">' +
            '<div class="tag-search-wrap">' +
              '<input class="tag-search" data-tag-search type="search" placeholder="搜索标签…" aria-label="搜索标签" autocomplete="off">' +
              '<button class="tag-search-clear" type="button" data-tag-search-clear aria-label="清空搜索" hidden>×</button>' +
            '</div>' +
            '<button class="tag-clear" type="button" data-tag-clear>清空</button>' +
          '</div>' +
          '<div class="tag-panel-list" data-tag-panel-list></div>' +
          '<div class="tag-panel-foot">' +
            '<div class="tag-mode-group" role="group" aria-label="标签匹配逻辑">' +
              '<span class="tag-foot-label">匹配</span>' +
              '<button class="tag-mode-opt" type="button" data-tag-mode="or" aria-pressed="true">任一 OR</button>' +
              '<button class="tag-mode-opt" type="button" data-tag-mode="and" aria-pressed="false">全部 AND</button>' +
            '</div>' +
            '<span data-tag-selected>未选标签</span>' +
          '</div>' +
        '</div>';
      listen(tagFilterEl, 'click', function (event) {
        if (!alive()) return;
        var btn = event.target && event.target.closest ? event.target.closest('button') : null;
        if (!btn || !tagFilterEl.contains(btn)) return;
        if (btn.hasAttribute('data-tag-search-clear')) {
          tagSearchValue = '';
          var searchInput = $('[data-tag-search]', tagFilterEl);
          if (searchInput) { searchInput.value = ''; searchInput.focus(); }
          renderTagPanelList();
          return;
        }
        if (btn.hasAttribute('data-tag-all') || btn.hasAttribute('data-tag-clear')) {
          selectedTags.clear();
          applyTagFilter();
          return;
        }
        if (btn.hasAttribute('data-tag-more')) { setPanelOpen(!tagPanelOpen); return; }
        if (btn.hasAttribute('data-tag-mode-toggle')) {
          matchMode = matchMode === 'and' ? 'or' : 'and';
          applyTagFilter();
          return;
        }
        var mode = btn.getAttribute('data-tag-mode');
        if (mode === 'or' || mode === 'and') {
          matchMode = mode;
          applyTagFilter();
          return;
        }
        var tag = btn.getAttribute('data-tag');
        if (tag === null) return;
        if (selectedTags.has(tag)) selectedTags.delete(tag); else selectedTags.add(tag);
        applyTagFilter();
      });
      listen(tagFilterEl, 'input', function (event) {
        if (!alive()) return;
        if (!event.target || !event.target.hasAttribute('data-tag-search')) return;
        tagSearchValue = event.target.value || '';
        renderTagPanelList();
      });
      listen(doc, 'click', function (event) {
        if (!alive() || !tagFilterEl.isConnected || !tagPanelOpen) return;
        var path = event.composedPath ? event.composedPath() : [];
        if (tagFilterEl.contains(event.target) || path.indexOf(tagFilterEl) >= 0) return;
        setPanelOpen(false);
      });
      listen(doc, 'keydown', function (event) {
        if (!alive() || !tagFilterEl.isConnected) return;
        if (event.key === 'Escape' && tagPanelOpen) setPanelOpen(false);
      });
      if (rowsEmpty) {
        listen(rowsEmpty, 'click', function (event) {
          if (!alive()) return;
          var btn = event.target && event.target.closest ? event.target.closest('button') : null;
          if (btn && btn.hasAttribute('data-tag-all')) {
            selectedTags.clear();
            applyTagFilter();
          }
        });
      }
      renderTagBar();
      renderTagPanelVisibility();
      renderTagPanelList();
      applyTagFilter();
    }
    initTagFilter();

    /* Reveal rows / manifesto on scroll */
    if ('IntersectionObserver' in window && !reducedMotion) {
      rowObserver = new IntersectionObserver(function (entries) {
        if (!alive()) return;
        entries.forEach(function (entry) {
          if (!entry.isIntersecting) return;
          var row = entry.target;
          if (row.hidden || row.classList.contains('is-in')) return;
          row.classList.add('is-in');
          if (rowObserver) rowObserver.unobserve(row);
        });
      }, { threshold: 0.12, rootMargin: '0px 0px -8% 0px' });
      rows.forEach(function (row) { if (rowObserver) rowObserver.observe(row); });
      revealObserver = new IntersectionObserver(function (entries) {
        if (!alive()) return;
        entries.forEach(function (entry) {
          if (!entry.isIntersecting) return;
          entry.target.classList.add('is-revealed');
          if (revealObserver) revealObserver.unobserve(entry.target);
        });
      }, { threshold: 0.18, rootMargin: '0px 0px -6% 0px' });
      $$('[data-reveal]', home).forEach(function (el) { if (revealObserver) revealObserver.observe(el); });
    } else {
      rows.forEach(function (row) { row.classList.add('is-in'); });
      $$('[data-reveal]', home).forEach(function (el) { el.classList.add('is-revealed'); });
    }

    return function cleanupHome() {
      cleanups.forEach(function (fn) { try { fn(); } catch (e) {} });
      cleanups = [];
      clearTimeout(tickerTimer);
      tickerTimer = null;
      if (rowObserver) { try { rowObserver.disconnect(); } catch (e) {} rowObserver = null; }
      if (revealObserver) { try { revealObserver.disconnect(); } catch (e) {} revealObserver = null; }
    };
  }

  /* ---- Story page: reveal + sticky TOC active section ------------------- */
  function initStory(storyRoot) {
    var cleanups = [];
    function listen(target, type, fn, opts) {
      if (!target || !target.addEventListener) return;
      target.addEventListener(type, fn, opts);
      cleanups.push(function () { target.removeEventListener(type, fn, opts); });
    }
    function alive() {
      return !!storyRoot && storyRoot.isConnected !== false && storyRoot.classList && storyRoot.classList.contains('story-page');
    }

    var revealObserver = null;
    var reveals = $$('[data-reveal]', storyRoot);
    if ('IntersectionObserver' in window && !reducedMotion) {
      revealObserver = new IntersectionObserver(function (entries) {
        if (!alive()) return;
        entries.forEach(function (entry) {
          if (!entry.isIntersecting) return;
          entry.target.classList.add('is-revealed');
          if (revealObserver) revealObserver.unobserve(entry.target);
        });
      }, { threshold: 0.16, rootMargin: '0px 0px -6% 0px' });
      reveals.forEach(function (el) { if (revealObserver) revealObserver.observe(el); });
    } else {
      reveals.forEach(function (el) { el.classList.add('is-revealed'); });
    }

    var toc = $('[data-story-toc]', storyRoot);
    var links = toc ? $$('[data-toc-link]', toc) : [];
    var headings = links.map(function (a) { return doc.getElementById(a.getAttribute('data-toc-link') || ''); }).filter(Boolean);
    var tocTicking = false;
    var header = null;

    function tocAlive() {
      return alive() && toc && toc.isConnected && toc.classList && toc.classList.contains('story-toc');
    }
    function setTocActive(id) {
      links.forEach(function (a) {
        var on = a.getAttribute('data-toc-link') === id;
        a.classList.toggle('is-on', on);
        if (on) a.setAttribute('aria-current', 'true');
        else a.removeAttribute('aria-current');
      });
    }
    function updateTocActive() {
      tocTicking = false;
      if (!tocAlive() || !headings.length) return;
      header = $('.site-header') || $('[data-topbar]');
      var offset = (header ? header.offsetHeight : 0) + 120;
      var current = headings[0].id;
      headings.forEach(function (h) {
        if (h.getBoundingClientRect().top <= offset) current = h.id;
      });
      if (window.innerHeight + (window.scrollY || 0) >= doc.documentElement.scrollHeight - 4) {
        current = headings[headings.length - 1].id;
      }
      setTocActive(current);
    }
    function requestTocActive() {
      if (tocTicking) return;
      tocTicking = true;
      window.requestAnimationFrame(updateTocActive);
    }
    if (toc && links.length && headings.length) {
      listen(window, 'scroll', requestTocActive, { passive: true });
      listen(window, 'resize', requestTocActive);
      links.forEach(function (a) {
        listen(a, 'click', function () {
          if (!tocAlive()) return;
          var id = a.getAttribute('data-toc-link') || '';
          if (!id || !doc.getElementById(id)) return;
          setTocActive(id);
          var details = a.closest ? a.closest('details') : null;
          if (details && details.open) details.open = false;
        });
      });
      updateTocActive();
    }

    return function cleanupStory() {
      cleanups.forEach(function (fn) { try { fn(); } catch (e) {} });
      cleanups = [];
      if (revealObserver) { try { revealObserver.disconnect(); } catch (e) {} revealObserver = null; }
    };
  }

  /* ---- Page transition curtain (index <-> story) ------------------------ */
  var curtainBusy = false;
  var curtainNavPath = null;
  var curtainCovered = false;
  var curtainNavigated = false;
  var curtainSkipping = false;
  var curtainWatchdog = null;
  var CURTAIN_COVER_MS = 430;
  var CURTAIN_REVEAL_MS = 460;

  function curtainRefs() {
    return { el: $('[data-curtain]'), label: $('[data-curtain-label]') };
  }
  function curtainSet(clip, animate) {
    var refs = curtainRefs();
    if (!refs.el) return;
    refs.el.style.transition = animate ? 'clip-path 0.42s ' + EASE_IO : 'none';
    refs.el.style.clipPath = clip;
  }
  function curtainCover(label) {
    var refs = curtainRefs();
    if (!refs.el) return Promise.resolve();
    if (refs.label) refs.label.textContent = String(label || 'MUNINN').slice(0, 24);
    refs.el.setAttribute('aria-hidden', 'false');
    if (reducedMotion) {
      curtainSet('inset(0 0 0 0)', false);
      return Promise.resolve();
    }
    curtainSet('inset(100% 0 0 0)', false);
    void refs.el.offsetHeight;
    curtainSet('inset(0 0 0 0)', true);
    return new Promise(function (resolve) { setTimeout(resolve, CURTAIN_COVER_MS); });
  }
  function resetCurtainState() {
    clearTimeout(curtainWatchdog);
    curtainWatchdog = null;
    curtainBusy = false;
    curtainNavPath = null;
    curtainCovered = false;
    curtainNavigated = false;
  }
  function curtainReveal() {
    var refs = curtainRefs();
    try { sessionStorage.removeItem('muninn-curtain'); } catch (e) {}
    if (!refs.el) { resetCurtainState(); return; }
    if (reducedMotion) {
      curtainSet('inset(100% 0 0 0)', false);
      refs.el.setAttribute('aria-hidden', 'true');
      resetCurtainState();
      return;
    }
    curtainSet('inset(0 0 100% 0)', true);
    setTimeout(function () {
      var now = curtainRefs();
      if (now.el) {
        curtainSet('inset(100% 0 0 0)', false);
        now.el.setAttribute('aria-hidden', 'true');
      }
      resetCurtainState();
    }, CURTAIN_REVEAL_MS);
  }
  function curtainEnabled(fromPath, toPath) {
    if (reducedMotion || !fromPath || !toPath || fromPath === toPath) return false;
    var fromStory = fromPath.indexOf('/story/') === 0;
    var toStory = toPath.indexOf('/story/') === 0;
    var fromHome = fromPath === '/';
    var toHome = toPath === '/';
    return (fromStory && (toHome || toStory)) || (fromHome && toStory);
  }
  function curtainPathLabel(toPath) {
    if (toPath === '/') return '返回 / INDEX';
    if (toPath.indexOf('/story/') === 0) return 'READING';
    return 'MUNINN';
  }
  function curtainLabelFor(el, toPath) {
    if (toPath.indexOf('/story/') === 0 && el) {
      var titleEl = el.querySelector ? el.querySelector('.panel-title, .story-title, .story-related-name') : null;
      var text = titleEl ? String(titleEl.textContent || '').trim() : '';
      if (!text) text = String(el.getAttribute('aria-label') || '').trim();
      if (text) return text;
      return 'READING';
    }
    return curtainPathLabel(toPath);
  }
  function startCurtainNav(label, fromPath, navigateFn) {
    if (curtainBusy) return false;
    curtainBusy = true;
    curtainNavPath = fromPath;
    curtainCovered = false;
    curtainNavigated = false;
    try { sessionStorage.setItem('muninn-curtain', String(label || 'MUNINN').slice(0, 24)); } catch (e) {}
    clearTimeout(curtainWatchdog);
    curtainWatchdog = setTimeout(function () {
      // Never leave the curtain covering the page if navigation was cancelled or stalled.
      if (curtainNavPath !== null) curtainReveal();
    }, CURTAIN_COVER_MS + 2500);
    curtainCover(label).then(function () {
      curtainCovered = true;
      if (curtainNavigated) { curtainReveal(); return; }
      try {
        if (typeof navigateFn === 'function') navigateFn();
      } catch (e) {
        curtainReveal();
      }
    });
    return true;
  }
  function maybeRevealCurtain(currentPath) {
    if (!curtainNavPath || currentPath === curtainNavPath) return;
    curtainNavigated = true;
    if (curtainCovered) curtainReveal();
  }
  function restoreCurtainOnLoad() {
    var label = '';
    try { label = sessionStorage.getItem('muninn-curtain') || ''; } catch (e) {}
    if (!label) return;
    try { sessionStorage.removeItem('muninn-curtain'); } catch (e) {}
    var refs = curtainRefs();
    if (!refs.el || reducedMotion) return;
    if (refs.label) refs.label.textContent = label;
    refs.el.setAttribute('aria-hidden', 'false');
    curtainSet('inset(0 0 0 0)', false);
    void refs.el.offsetHeight;
    window.requestAnimationFrame(function () {
      curtainSet('inset(0 0 100% 0)', true);
      setTimeout(function () {
        var now = curtainRefs();
        if (now.el) {
          curtainSet('inset(100% 0 0 0)', false);
          now.el.setAttribute('aria-hidden', 'true');
        }
      }, CURTAIN_REVEAL_MS);
    });
  }

  doc.addEventListener('click', function (event) {
    if (curtainSkipping) return;
    if (event.defaultPrevented) return;
    if (event.button !== undefined && event.button !== 0) return;
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    var el = event.target && event.target.closest ? event.target.closest('a[href]') : null;
    if (!el) return;
    if (el.target && el.target !== '_self') return;
    if (el.hasAttribute('download') || el.hasAttribute('data-huginn-native')) return;
    if (el.classList && el.classList.contains('panel') && !el.classList.contains('is-on')) return;
    var href = el.getAttribute('href') || '';
    if (!href || href.charAt(0) !== '/' || href.indexOf('//') === 0) return;
    var url;
    try { url = new URL(href, location.href); } catch (e) { return; }
    if (url.origin !== location.origin) return;
    if (!curtainEnabled(location.pathname, url.pathname)) return;
    event.preventDefault();
    event.stopPropagation();
    var label = curtainLabelFor(el, url.pathname);
    startCurtainNav(label, location.pathname, function () {
      curtainSkipping = true;
      try { el.click(); } finally { curtainSkipping = false; }
    });
  }, true);

  /* ---- Page lifecycle sync across soft navigation ----------------------- */
  var activeHome = null;
  var activeHomeCleanup = null;
  var activeStory = null;
  var activeStoryCleanup = null;
  var currentPath = location.pathname;

  function syncThemePages() {
    refreshChromeRefs();
    var nextHome = $('[data-theme-home]');
    if (nextHome !== activeHome) {
      if (activeHomeCleanup) { try { activeHomeCleanup(); } catch (e) {} activeHomeCleanup = null; }
      activeHome = nextHome;
      if (nextHome) activeHomeCleanup = initHome(nextHome);
    }
    var nextStory = $('[data-story-body]');
    if (nextStory !== activeStory) {
      if (activeStoryCleanup) { try { activeStoryCleanup(); } catch (e) {} activeStoryCleanup = null; }
      activeStory = nextStory;
      if (nextStory) {
        var rootEl = nextStory.closest ? (nextStory.closest('.story-page') || nextStory.parentNode) : nextStory.parentNode;
        activeStoryCleanup = initStory(rootEl);
      }
    }
    updateScrollUI();
    syncThemeUI();
    maybeRevealCurtain(location.pathname);
    currentPath = location.pathname;
  }

  window.addEventListener('popstate', function () {
    var nextPath = location.pathname;
    if (curtainEnabled(currentPath, nextPath)) {
      startCurtainNav(curtainPathLabel(nextPath), currentPath, function () {});
    }
    currentPath = nextPath;
  });
  window.addEventListener('pageshow', function (event) {
    if (!event.persisted) return;
    var refs = curtainRefs();
    if (refs.el) {
      refs.el.setAttribute('aria-hidden', 'true');
      refs.el.style.transition = 'none';
      refs.el.style.clipPath = 'inset(100% 0 0 0)';
    }
    try { sessionStorage.removeItem('muninn-curtain'); } catch (e) {}
    resetCurtainState();
  });

  restoreCurtainOnLoad();
  syncThemePages();
  if (typeof MutationObserver === 'function') {
    var themeObserver = new MutationObserver(function () { syncThemePages(); });
    themeObserver.observe(doc.documentElement || doc, { childList: true, subtree: true, attributes: true, attributeFilter: ['data-theme-home', 'data-theme-fragments'] });
  }
})();
