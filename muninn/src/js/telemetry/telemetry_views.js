  function renderInspector(trace) {
    var host = q('inspector');
    if (!host) return;
    var ops = state.ops || {};
    var inspKey = trace ? (trace.id + ':' + String(state.selectedSpan || '')) : '';
    var inspScroll = (state.inspectorTraceId === inspKey) ? readScroll(host) : null;
    var inspChanged = state.inspectorTraceId !== inspKey;
    state.inspectorTraceId = inspKey;
    if (trace && state.selectedSpan) {
      var sp = null;
      trace.spans.forEach(function (s) { if (String(s.span) === String(state.selectedSpan)) sp = s; });
      if (sp) {
        var edge = edgeForSpan(sp);
        var total = Math.max(1, trace.dur);
        var pct = (Math.max(0, sp.dur_ns) / total) * 100;
        var cov = coverageFor(trace, sp);
        var html = '<div class="telemetry-inspector-name">' + esc(opLabel(ops, sp.op)) + '</div>';
        html += '<dl class="telemetry-kv">' +
          '<dt>span</dt><dd>#' + esc(sp.span) + (sp.parent ? ' · parent #' + esc(sp.parent) : ' · root') + '</dd>' +
          '<dt>status</dt><dd><span class="telemetry-badge ' + statusClass(sp.status || (sp.error ? 500 : 200)) + '">' + esc(sp.status || (sp.error ? 'ERROR' : 'OK')) + '</span></dd>' +
          (sp.origin ? '<dt>origin</dt><dd><span class="telemetry-badge">' + esc(sp.origin) + '</span></dd>' : '') +
          (sp.context ? '<dt>context</dt><dd>' + esc(sp.context) + '</dd>' : '') +
          '<dt>duration</dt><dd>' + esc(fmtMs(sp.dur_ns)) + ' · ' + pct.toFixed(1) + '% of trace</dd>' +
          '<dt>self</dt><dd title="Span time not covered by direct child spans (own work, I/O or event-loop wait)">' + esc(fmtMs(cov.self_ns)) + ' · ' + cov.self_pct.toFixed(1) + '% of span</dd>' +
          '<dt>children</dt><dd>' + esc(cov.childCount) + ' direct · ' + esc(fmtMs(cov.covered_ns)) + ' · ' + cov.child_pct.toFixed(1) + '% covered</dd>' +
          '<dt>start</dt><dd>+' + esc(fmtMs(sp.start_ns - trace.start)) + '</dd>' +
          (sp.wait_ns ? '<dt>wait</dt><dd>' + esc(fmtMs(sp.wait_ns)) + '</dd>' : '') +
          '<dt>trace</dt><dd>' + esc(trace.id) + '</dd>' +
          '</dl>';
        if (edge) {
          html += '<div class="telemetry-inspector-section">Aggregated edge</div>';
          html += '<dl class="telemetry-kv">' +
            '<dt>path</dt><dd>' + esc(opLabel(ops, edge.parent_op)) + ' → ' + esc(opLabel(ops, edge.op)) + '</dd>' +
            '<dt>count</dt><dd>' + esc(edge.count) + (edge.errors ? ' · <span class="telemetry-badge is-error">' + esc(edge.errors) + ' errors</span>' : '') + '</dd>' +
            '<dt>p50</dt><dd>' + esc(fmtMs(edge.p50_ns)) + '</dd>' +
            '<dt>p95</dt><dd>' + esc(fmtMs(edge.p95_ns)) + '</dd>' +
            '<dt>p99</dt><dd>' + esc(fmtMs(edge.p99_ns)) + '</dd>' +
            '<dt>max</dt><dd>' + esc(fmtMs(edge.max_ns)) + '</dd>' +
            '<dt>avg</dt><dd>' + esc(fmtMs(edge.count ? edge.total_ns / edge.count : 0)) + '</dd>' +
            '</dl><div class="telemetry-hist">' + renderHist(edge) + '</div>';
        }
        host.innerHTML = html;
        restoreScroll(host, inspChanged ? { top: 0, left: 0 } : inspScroll);
        return;
      }
    }
    host.innerHTML = '<div class="telemetry-empty">' + (trace ? 'Click a span row to inspect its timing and edge stats.' : 'Select a trace to inspect spans.') + '</div>';
  }

  function renderTopology() {
    var host = q('topology');
    var listHost = q('edge-list');
    var inspect = q('topology-inspector');
    var s = state.snapshot || {};
    var edges = s.edges || [];
    var ops = s.ops || {};
    if (!edges.length) {
      host.innerHTML = '<div class="telemetry-empty">No edges yet. Enable telemetry with <code>MUNINN_TELEMETRY=1</code> and generate a request.</div>';
      listHost.innerHTML = '';
      inspect.innerHTML = '<div class="telemetry-empty">No topology data yet.</div>';
      return;
    }
    var topoScroll = readScroll(host);
    var edgeScroll = readScroll(listHost);
    var ids = {}, counts = {}, depths = {}, edgeMap = {};
    function add(id) { ids[id] = true; counts[id] = (counts[id] || 0) + 1; }
    edges.forEach(function (e) {
      add(e.parent_op); add(e.op);
      counts[e.op] = (counts[e.op] || 0) + (e.count || 0);
      edgeMap[e.parent_op + ':' + e.op] = e;
    });
    function depthOf(id, seen) {
      if (depths[id] != null) return depths[id];
      if (seen && seen[id]) return 0;
      var seen2 = seen || {}; seen2[id] = true;
      var d = id === 0 ? 0 : 1;
      edges.forEach(function (e) {
        if (parseInt(e.op, 10) === id) {
          var pd = depthOf(e.parent_op, seen2);
          if (pd + 1 > d) d = pd + 1;
        }
      });
      depths[id] = d;
      return d;
    }
    Object.keys(ids).forEach(function (k) { depthOf(parseInt(k, 10)); });
    var byDepth = {};
    Object.keys(ids).forEach(function (k) {
      var d = depths[k] || 0;
      (byDepth[d] = byDepth[d] || []).push(parseInt(k, 10));
    });
    Object.keys(byDepth).forEach(function (d) {
      byDepth[d].sort(function (a, b) { return (counts[b] || 0) - (counts[a] || 0); });
    });
    var maxDepth = 0, maxRows = 0;
    Object.keys(byDepth).forEach(function (d) {
      maxDepth = Math.max(maxDepth, parseInt(d, 10));
      maxRows = Math.max(maxRows, byDepth[d].length);
    });
    var colW = 200, rowH = 42, padX = 20, padY = 20;
    var W = padX * 2 + (maxDepth + 1) * colW, H = padY * 2 + maxRows * rowH + 20;
    var pos = {};
    Object.keys(byDepth).forEach(function (d) {
      var di = parseInt(d, 10);
      byDepth[d].forEach(function (id, row) {
        pos[id] = { x: padX + di * colW, y: padY + row * rowH, w: 150, h: 28 };
      });
    });
    function edgeSvg(e) {
      var p = pos[e.parent_op], c = pos[e.op];
      if (!p || !c) return '';
      var x1 = p.x + p.w, y1 = p.y + p.h / 2, x2 = c.x, y2 = c.y + c.h / 2;
      var mx = (x1 + x2) / 2;
      var err = (e.errors || 0) > 0;
      var sel = state.selectedEdge === (e.parent_op + ':' + e.op);
      var width = 1 + Math.min(4, Math.log((e.count || 1) + 1) * .6);
      var title = opLabel(ops, e.parent_op) + ' → ' + opLabel(ops, e.op) + ' · ' + (e.count || 0) + '× · p99 ' + fmtMs(e.p99_ns);
      return '<path class="tm-edge' + (err ? ' is-error' : '') + (sel ? ' is-selected' : '') + '" data-edge="' + e.parent_op + ':' + e.op + '" d="M ' + x1 + ' ' + y1 + ' C ' + mx + ' ' + y1 + ', ' + mx + ' ' + y2 + ', ' + x2 + ' ' + y2 + '" stroke-width="' + width + '"><title>' + esc(title) + '</title></path>';
    }
    var svg = '<svg width="' + W + '" height="' + H + '" viewBox="0 0 ' + W + ' ' + H + '" role="img" aria-label="Request topology">';
    svg += edges.map(edgeSvg).join('');
    Object.keys(ids).forEach(function (k) {
      var id = parseInt(k, 10), p = pos[id];
      if (!p) return;
      var label = opLabel(ops, id);
      var count = counts[id] || 0;
      var sel = state.selectedEdge && state.selectedEdge.split(':')[1] === String(id);
      svg += '<g class="tm-node' + (sel ? ' is-selected' : '') + '" data-node="' + id + '" transform="translate(' + p.x + ',' + p.y + ')">' +
        '<rect width="' + p.w + '" height="' + p.h + '"></rect>' +
        '<text x="8" y="12">' + esc(shorten(label, 23)) + '</text>' +
        '<text class="tm-node-sub" x="8" y="23">' + esc(count + (count === 1 ? ' hit' : ' hits')) + '</text>' +
        '<title>' + esc(label + ' · ' + count) + '</title></g>';
    });
    svg += '</svg>';
    host.innerHTML = svg;
    restoreScroll(host, topoScroll);
    host.querySelectorAll('[data-edge]').forEach(function (el) {
      el.addEventListener('click', function () {
        state.selectedEdge = el.getAttribute('data-edge');
        renderTopology();
      });
    });
    host.querySelectorAll('[data-node]').forEach(function (el) {
      el.addEventListener('click', function () {
        var id = parseInt(el.getAttribute('data-node'), 10);
        var edge = edges.slice().sort(function (a, b) { return (b.count || 0) - (a.count || 0); }).filter(function (e) { return parseInt(e.op, 10) === id; })[0];
        if (edge) state.selectedEdge = edge.parent_op + ':' + edge.op;
        renderTopology();
      });
    });
    var sorted = edges.slice().sort(function (a, b) { return (b.p99_ns || 0) - (a.p99_ns || 0) || (b.count || 0) - (a.count || 0); });
    listHost.innerHTML = '<div class="telemetry-edge-row head"><span>path</span><span class="telemetry-edge-num">count</span><span class="telemetry-edge-num">errors</span><span class="telemetry-edge-num">p99</span><span class="telemetry-edge-num">max</span></div>' +
      sorted.slice(0, 50).map(function (e) {
        var key = e.parent_op + ':' + e.op;
        var cls = 'telemetry-edge-row' + (state.selectedEdge === key ? ' is-selected' : '');
        return '<div class="' + cls + '" data-edge-row="' + key + '"><span class="telemetry-edge-op" title="' + esc(opLabel(ops, e.parent_op) + ' → ' + opLabel(ops, e.op)) + '">' + esc(shorten(opLabel(ops, e.parent_op), 22)) + ' → ' + esc(shorten(opLabel(ops, e.op), 28)) + '</span>' +
          '<span class="telemetry-edge-num">' + esc(e.count) + '</span>' +
          '<span class="telemetry-edge-num' + (e.errors ? ' is-error' : '') + '">' + esc(e.errors) + '</span>' +
          '<span class="telemetry-edge-num">' + esc(fmtMs(e.p99_ns)) + '</span>' +
          '<span class="telemetry-edge-num">' + esc(fmtMs(e.max_ns)) + '</span></div>';
      }).join('');
    listHost.querySelectorAll('[data-edge-row]').forEach(function (el) {
      el.addEventListener('click', function () {
        state.selectedEdge = el.getAttribute('data-edge-row');
        renderTopology();
      });
    });
    restoreScroll(listHost, edgeScroll);
    // Edge inspector
    var edge = state.selectedEdge ? edgeMap[state.selectedEdge] : null;
    if (!edge && sorted.length) edge = sorted[0];
    if (!edge) {
      inspect.innerHTML = '<div class="telemetry-empty">Click an edge to inspect.</div>';
    } else {
      var hist = edge.hist || [];
      var maxH = Math.max.apply(null, hist.concat([1]));
      var bars = hist.map(function (v, i) {
        return '<span class="telemetry-hist-bar' + (i >= 28 && v > 0 ? ' is-hot' : '') + '" style="height:' + Math.max(1, (v / maxH) * 100) + '%" title="' + esc(i + ': ' + v) + '"></span>';
      }).join('');
      inspect.innerHTML = '<div class="telemetry-inspector-name">' + esc(opLabel(ops, edge.parent_op)) + '<br>→ ' + esc(opLabel(ops, edge.op)) + '</div>' +
        '<dl class="telemetry-kv">' +
          '<dt>count</dt><dd>' + esc(edge.count) + (edge.errors ? ' · <span class="telemetry-badge is-error">' + esc(edge.errors) + ' errors</span>' : '') + '</dd>' +
          '<dt>p50</dt><dd>' + esc(fmtMs(edge.p50_ns)) + '</dd>' +
          '<dt>p95</dt><dd>' + esc(fmtMs(edge.p95_ns)) + '</dd>' +
          '<dt>p99</dt><dd>' + esc(fmtMs(edge.p99_ns)) + '</dd>' +
          '<dt>max</dt><dd>' + esc(fmtMs(edge.max_ns)) + '</dd>' +
          '<dt>avg</dt><dd>' + esc(fmtMs(edge.count ? edge.total_ns / edge.count : 0)) + '</dd>' +
          (edge.wait_ns ? '<dt>wait</dt><dd>' + esc(fmtMs(edge.wait_ns)) + '</dd>' : '') +
        '</dl><div class="telemetry-hist">' + bars + '</div>';
    }
  }

  function renderTraceViews(traces) {
    var filtered = filteredTraces(traces);
    var selected = ensureSelected(filtered.length ? filtered : traces);
    renderTraceList(filtered, selected);
    renderDetail(selected);
    renderInspector(selected);
  }

  function render() {
    var root = rootEl();
    if (!root) return;
    if (!q('metrics')) renderShell();
    var sortBtn = q('toggle-sort');
    if (sortBtn) {
      sortBtn.textContent = state.sort === 'slow' ? 'Slowest' : 'Recent';
      sortBtn.classList.toggle('is-active', state.sort === 'slow');
    }
    var errBtn = q('toggle-errors');
    if (errBtn) errBtn.classList.toggle('is-active', state.errorsOnly);
    var pauseBtn = q('toggle-pause');
    if (pauseBtn) {
      pauseBtn.textContent = state.paused ? 'Resume' : 'Pause';
      pauseBtn.classList.toggle('is-active', state.paused);
    }
    q('tab-traces').classList.toggle('is-active', state.tab === 'traces');
    q('tab-topology').classList.toggle('is-active', state.tab === 'topology');
    q('view-traces').hidden = state.tab !== 'traces';
    q('view-topology').hidden = state.tab !== 'topology';
    renderStatus();
    var spans = (state.snapshot && state.snapshot.spans) || [];
    var traces = buildTraces(spans);
    renderMetrics(traces);
    renderTraceViews(traces);
    renderTopology();
  }

  function fetchSnapshot() {
    if (!state.enabled || state.paused || !state.endpoint || state.loading) return;
    state.loading = true;
    fetch(state.endpoint, { headers: { 'Accept': 'application/json' }, cache: 'no-store', credentials: 'same-origin' })
      .then(function (r) {
        if (!r.ok) throw new Error('HTTP ' + r.status);
        return r.json();
      })
      .then(function (data) {
        state.snapshot = data;
        state.ops = data.ops || {};
        state.error = '';
      })
      .catch(function (err) {
        state.error = err && err.message ? err.message : String(err);
      })
      .finally(function () {
        state.loading = false;
        if (!state.root || !state.root.isConnected) return;
        render();
      });
  }

  function mount() {
    var el = document.getElementById('telemetry-app');
    if (!el || el === state.root) return;
    state.root = el;
    el.__telemetryMounted = true;
    state.endpoint = el.getAttribute('data-endpoint') || '/workspace/settings/telemetry/data';
    state.enabled = el.getAttribute('data-enabled') === '1';
    state.snapshot = null;
    state.selectedTrace = '';
    state.selectedSpan = '';
    state.selectedEdge = '';
    state.collapsed = {};
    state.error = '';
    state.paused = false;
    state.sort = 'slow';
    state.tab = 'traces';
    state.query = '';
    state.errorsOnly = false;
    if (state.timer) { clearInterval(state.timer); state.timer = null; }
    injectStyle();
    if (!state.enabled) {
      el.className = 'telemetry-app';
      el.innerHTML = '<div class="telemetry-panel"><div class="telemetry-panel-head"><h3 class="telemetry-panel-title">Telemetry is disabled</h3></div><div class="telemetry-empty" style="padding:24px 14px;text-align:left;font-size:12px;line-height:1.6">Set <code>MUNINN_TELEMETRY=1</code> and restart Muninn to collect in-process request telemetry.<br>Then reload this page.</div></div>';
      return;
    }
    renderShell();
    render();
    fetchSnapshot();
    state.timer = setInterval(function () {
      if (!state.root || !state.root.isConnected) { clearInterval(state.timer); state.timer = null; state.root = null; return; }
      fetchSnapshot();
    }, 1500);
  }

  function scan() { mount(); }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', scan);
  else scan();
  if (typeof MutationObserver === 'function') {
    new MutationObserver(function () { scan(); }).observe(document.documentElement || document, { childList: true, subtree: true });
  }
})();
