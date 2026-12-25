  function renderShell() {
    var root = rootEl();
    if (!root) return;
    root.className = 'telemetry-app';
    root.innerHTML = '' +
      '<div class="telemetry-head">' +
        '<div class="telemetry-title-row"><h2 class="telemetry-title">Live snapshot</h2><span class="telemetry-kicker">Huginn process telemetry</span></div>' +
        '<div class="telemetry-controls">' +
          '<button class="telemetry-btn" data-tm="toggle-pause" type="button">Pause</button>' +
          '<button class="telemetry-btn" data-tm="refresh" type="button">Refresh</button>' +
          '<span class="telemetry-status" data-tm="status"></span>' +
        '</div>' +
      '</div>' +
      '<div class="telemetry-metrics" data-tm="metrics"></div>' +
      '<div class="telemetry-tabs" role="tablist" aria-label="Telemetry views">' +
        '<button class="telemetry-tab is-active" data-tm="tab-traces" role="tab" type="button">Traces<span class="telemetry-tab-count" data-tm="tab-trace-count"></span></button>' +
        '<button class="telemetry-tab" data-tm="tab-topology" role="tab" type="button">Topology<span class="telemetry-tab-count" data-tm="tab-edge-count"></span></button>' +
      '</div>' +
      '<div class="telemetry-view" data-tm="view-traces" role="tabpanel">' +
        '<section class="telemetry-panel">' +
          '<div class="telemetry-panel-head"><h3 class="telemetry-panel-title">Requests</h3>' +
            '<div class="telemetry-list-tools">' +
              '<input class="telemetry-filter" data-tm="filter" type="search" placeholder="Filter route / origin / context / trace…" aria-label="Filter traces">' +
              '<button class="telemetry-btn is-danger" data-tm="toggle-errors" type="button">Errors only</button>' +
              '<button class="telemetry-btn" data-tm="toggle-sort" type="button">Slowest</button>' +
            '</div>' +
          '</div>' +
          '<div class="telemetry-trace-list" data-tm="traces"></div>' +
        '</section>' +
        '<section class="telemetry-panel" data-tm="detail-panel">' +
          '<div class="telemetry-detail-head" data-tm="detail-head"></div>' +
          '<div class="telemetry-detail-body">' +
            '<div class="telemetry-wf-wrap">' +
              '<div class="telemetry-overview" data-tm="overview"></div>' +
              '<div data-tm="waterfall-wrap"></div>' +
            '</div>' +
            '<aside class="telemetry-inspector">' +
              '<div class="telemetry-inspector-head"><h3 class="telemetry-inspector-title">Span details</h3></div>' +
              '<div class="telemetry-inspector-body" data-tm="inspector"></div>' +
            '</aside>' +
          '</div>' +
        '</section>' +
      '</div>' +
      '<div class="telemetry-view" data-tm="view-topology" role="tabpanel" hidden>' +
        '<section class="telemetry-panel">' +
          '<div class="telemetry-panel-head"><h3 class="telemetry-panel-title">Request topology</h3><span class="telemetry-panel-sub">click edge or node to inspect latency</span></div>' +
          '<div class="telemetry-topology-layout">' +
            '<div class="telemetry-topology" data-tm="topology"></div>' +
            '<aside class="telemetry-inspector">' +
              '<div class="telemetry-inspector-head"><h3 class="telemetry-inspector-title">Edge details</h3></div>' +
              '<div class="telemetry-inspector-body" data-tm="topology-inspector"></div>' +
            '</aside>' +
          '</div>' +
        '</section>' +
        '<section class="telemetry-panel">' +
          '<div class="telemetry-panel-head"><h3 class="telemetry-panel-title">Edges</h3><span class="telemetry-panel-sub">aggregated by (caller → callee)</span></div>' +
          '<div class="telemetry-edge-list" data-tm="edge-list"></div>' +
        '</section>' +
      '</div>';

    q('toggle-pause').addEventListener('click', function () { state.paused = !state.paused; render(); });
    q('refresh').addEventListener('click', function () { fetchSnapshot(); });
    q('filter').addEventListener('input', function (e) { state.query = e.target.value || ''; renderTraceListAndDetail(); });
    q('toggle-errors').addEventListener('click', function () { state.errorsOnly = !state.errorsOnly; render(); });
    q('toggle-sort').addEventListener('click', function () { state.sort = state.sort === 'slow' ? 'recent' : 'slow'; render(); });
    q('tab-traces').addEventListener('click', function () { state.tab = 'traces'; render(); });
    q('tab-topology').addEventListener('click', function () { state.tab = 'topology'; render(); });
  }

  function renderStatus() {
    var el = q('status');
    if (!el) return;
    el.className = 'telemetry-status' + (state.error ? ' is-error' : '');
    if (state.error) { el.textContent = 'error: ' + state.error; return; }
    if (state.paused) { el.textContent = 'paused'; return; }
    if (!state.snapshot) { el.textContent = state.loading ? 'loading…' : 'waiting for data'; return; }
    el.textContent = 'live · uptime ' + fmtUptime(state.snapshot.uptime_ms);
  }

  function buildTraces(spans) {
    var by = {};
    spans.forEach(function (sp) {
      var id = sp.trace || '';
      if (!id) return;
      var t = by[id];
      if (!t) {
        t = by[id] = { id: id, spans: [], start: sp.start_ns, end: sp.start_ns + sp.dur_ns, error: false, rootOp: null, status: 0, origin: '', context: '', hasRoot: false };
      }
      t.spans.push(sp);
      if (sp.start_ns < t.start) t.start = sp.start_ns;
      var e = sp.start_ns + sp.dur_ns;
      if (e > t.end) t.end = e;
      if (sp.error) t.error = true;
      if (!sp.parent) { t.hasRoot = true; t.rootOp = sp.op; t.status = sp.status || 0; t.origin = sp.origin || ''; t.context = sp.context || ''; }
    });
    var out = Object.keys(by).map(function (k) {
      var t = by[k];
      t.dur = Math.max(0, t.end - t.start);
      t.orphan = !t.hasRoot;
      if (t.orphan) {
        for (var oi = 0; oi < t.spans.length; oi++) {
          if (t.spans[oi].parent && t.spans[oi].parent_op) { t.rootOp = t.spans[oi].parent_op; break; }
        }
      }
      if (!t.rootOp) t.rootOp = t.spans[0] ? t.spans[0].op : 0;
      t.error = traceError(t);
      return t;
    });
    out.sort(function (a, b) {
      if (state.sort === 'recent') return b.end - a.end || (b.id < a.id ? -1 : 1);
      return b.dur - a.dur || b.end - a.end;
    });
    return out;
  }

  function filteredTraces(traces) {
    var qv = String(state.query || '').trim().toLowerCase();
    return traces.filter(function (t) {
      if (state.errorsOnly && !traceError(t)) return false;
      if (!qv) return true;
      var op = opLabel(state.ops, t.rootOp).toLowerCase();
      return op.indexOf(qv) >= 0 || t.id.toLowerCase().indexOf(qv) >= 0 || String(t.status).indexOf(qv) >= 0 ||
        String(t.origin || '').toLowerCase().indexOf(qv) >= 0 || String(t.context || '').toLowerCase().indexOf(qv) >= 0;
    });
  }

  function ensureSelected(traces) {
    for (var i = 0; i < traces.length; i++) if (traces[i].id === state.selectedTrace) return traces[i];
    if (traces.length > 0) { state.selectedTrace = traces[0].id; state.selectedSpan = ''; return traces[0]; }
    state.selectedTrace = ''; state.selectedSpan = '';
    return null;
  }

  function renderMetrics(traces) {
    var host = q('metrics');
    if (!host) return;
    var s = state.snapshot || {};
    var metrics = [
      ['Requests', String(traces.length)],
      ['Spans', String(s.total_spans || 0)],
      ['Dropped', String(s.dropped_spans || 0)],
      ['Edges', String((s.edges || []).length)],
      ['Uptime', fmtUptime(s.uptime_ms || 0)],
    ];
    host.innerHTML = metrics.map(function (m) {
      return '<div class="telemetry-metric"><div class="telemetry-metric-label">' + esc(m[0]) + '</div><div class="telemetry-metric-value" title="' + esc(m[1]) + '">' + esc(m[1]) + '</div></div>';
    }).join('');
  }

  function renderTraceList(traces, selected) {
    var host = q('traces');
    var countEl = q('tab-trace-count');
    if (countEl) countEl.textContent = traces.length ? ' ' + traces.length : '';
    if (!host) return;
    if (!traces.length) {
      host.innerHTML = '<div class="telemetry-empty">' + (state.errorsOnly || state.query ? 'No traces match these filters.' : 'No traces captured yet. Enable telemetry with MUNINN_TELEMETRY=1 and generate requests.') + '</div>';
      return;
    }
    var maxDur = 1;
    traces.forEach(function (t) { if (t.dur > maxDur) maxDur = t.dur; });
    var ops = state.ops || {};
    var s = state.snapshot || {};
    var scrollPos = readScroll(host);
    host.innerHTML = traces.slice(0, 80).map(function (t) {
      var op = opLabel(ops, t.rootOp);
      var r = parseRoute(op);
      var cls = 'telemetry-trace-row' + (selected && selected.id === t.id ? ' is-selected' : '') + (traceError(t) ? ' is-error' : '');
      var wall = wallMsFor(s, t);
      var timeText = wall ? stampMs(wall) : '+' + fmtMsNum(t.start);
      var errCount = 0;
      t.spans.forEach(function (sp) { if (sp.error || (sp.status && sp.status >= 500)) errCount++; });
      var w = Math.max(3, (t.dur / maxDur) * 100);
      return '<button class="' + cls + '" data-trace="' + esc(t.id) + '" type="button">' +
        '<span class="telemetry-trace-time" title="' + esc('process +' + fmtMs(t.start)) + '">' + esc(timeText) + '</span>' +
        '<span class="telemetry-trace-op" title="' + esc(op + (t.origin ? ' · ' + t.origin : '') + (t.context ? ' · ' + t.context : '')) + '">' + (r.method ? '<span class="tm-method">' + esc(r.method) + '</span>' : '') + esc(r.path) + '</span>' +
        '<span class="telemetry-trace-origin tm-col-origin">' +
          (t.origin ? '<span class="tm-origin-chip" title="' + esc('Triggered by ' + t.origin + (t.context ? ' · ' + t.context : '')) + '">' + esc(t.origin) + '</span>' : '') +
          (t.orphan ? '<span class="telemetry-badge is-warn" title="Root span not recorded yet (in-flight or evicted)">incomplete</span>' : '') +
        '</span>' +
        '<span><span class="telemetry-status-chip ' + statusClass(t.status) + '">' + esc(t.status || '—') + '</span></span>' +
        '<span class="telemetry-trace-dur"><span class="tm-mini-bar"><span style="width:' + w.toFixed(1) + '%"></span></span>' + esc(fmtMs(t.dur)) + '</span>' +
        '<span class="telemetry-trace-meta tm-col-spans">' + t.spans.length + ' spans' + (errCount ? ' · ' + errCount + ' err' : '') + '</span>' +
        '<span class="telemetry-trace-meta tm-col-id" title="' + esc(t.id) + '">' + esc(t.id.slice(-8)) + '</span>' +
        '</button>';
    }).join('');
    host.querySelectorAll('[data-trace]').forEach(function (el) {
      el.addEventListener('click', function () {
        state.selectedTrace = el.getAttribute('data-trace');
        state.selectedSpan = '';
        state.detailTraceId = '';
        render();
      });
    });
    restoreScroll(host, scrollPos);
  }

  function traceTree(trace) {
    var byId = {};
    trace.spans.forEach(function (sp) { byId[sp.span] = sp; });
    var children = {};
    var roots = [];
    trace.spans.forEach(function (sp) {
      var par = sp.parent && byId[sp.parent] ? sp.parent : 0;
      if (!par) roots.push(sp); else (children[par] = children[par] || []).push(sp);
    });
    function sortSpans(arr) {
      arr.sort(function (a, b) { return a.start_ns - b.start_ns || b.dur_ns - a.dur_ns || a.span - b.span; });
    }
    sortSpans(roots);
    Object.keys(children).forEach(function (k) { sortSpans(children[k]); });
    function depth(sp) {
      var d = 0, cur = sp, guard = 0;
      while (cur && cur.parent && byId[cur.parent] && guard++ < 32) { d++; cur = byId[cur.parent]; }
      return d;
    }
    var rows = [];
    function visit(sp) {
      var kids = children[sp.span] || [];
      var key = trace.id + ':' + sp.span;
      var collapsed = !!state.collapsed[key];
      rows.push({ span: sp, depth: depth(sp), hasChildren: kids.length > 0, collapsed: collapsed, childCount: kids.length });
      if (!collapsed) kids.forEach(visit);
    }
    roots.forEach(visit);
    return rows;
  }

  function coverageFor(trace, sp) {
    var kids = [];
    trace.spans.forEach(function (s) {
      if (s.parent === sp.span && s.span !== sp.span) kids.push(s);
    });
    var start = sp.start_ns;
    var end = sp.start_ns + Math.max(0, Number(sp.dur_ns || 0));
    var covered = 0;
    var intervals = [];
    kids.forEach(function (k) {
      var a = Math.max(start, k.start_ns);
      var b = Math.min(end, k.start_ns + Math.max(0, Number(k.dur_ns || 0)));
      if (b > a) intervals.push([a, b]);
    });
    intervals.sort(function (a, b) { return a[0] - b[0] || a[1] - b[1]; });
    var cur = null;
    intervals.forEach(function (iv) {
      if (!cur) { cur = [iv[0], iv[1]]; return; }
      if (iv[0] <= cur[1]) { if (iv[1] > cur[1]) cur[1] = iv[1]; }
      else { covered += cur[1] - cur[0]; cur = [iv[0], iv[1]]; }
    });
    if (cur) covered += cur[1] - cur[0];
    var dur = Math.max(0, Number(sp.dur_ns || 0));
    var self = Math.max(0, dur - covered);
    return {
      children: kids,
      childCount: kids.length,
      covered_ns: covered,
      self_ns: self,
      self_pct: dur > 0 ? (self / dur) * 100 : 100,
      child_pct: dur > 0 ? (covered / dur) * 100 : 0,
    };
  }

  function readScroll(el) {
    return el ? { top: el.scrollTop || 0, left: el.scrollLeft || 0 } : null;
  }
  function restoreScroll(el, pos) {
    if (!el || !pos) return;
    el.scrollTop = pos.top || 0;
    el.scrollLeft = pos.left || 0;
  }

  function renderAxis() {
    return '<div class="telemetry-axis"><span>Service &amp; operation</span><div class="telemetry-axis-ticks">' +
      [0, 25, 50, 75, 100].map(function (p) { return '<span style="left:' + p + '%">' + p + '%</span>'; }).join('') +
      '</div><span style="text-align:right">Duration</span></div>';
  }

  function renderOverview(trace) {
    var host = q('overview');
    if (!host) return;
    if (!trace) { host.innerHTML = ''; return; }
    var total = Math.max(1, trace.dur);
    var bars = trace.spans.map(function (sp) {
      var left = Math.max(0, Math.min(100, ((sp.start_ns - trace.start) / total) * 100));
      var right = Math.max(left + 0.4, Math.min(100, ((sp.start_ns + Math.max(sp.dur_ns, 1) - trace.start) / total) * 100));
      var y = 4 + (sp.parent ? 12 : 2);
      var color = sp.error ? 'var(--admin-red,#E4402A)' : 'var(--admin-blue,#1E3AE0)';
      return '<rect x="' + left.toFixed(2) + '%" y="' + y + '" width="' + Math.max(0.4, right - left).toFixed(2) + '%" height="' + (sp.parent ? 7 : 11) + '" fill="' + color + '" opacity="' + (sp.error ? '.9' : '.75') + '"></rect>';
    }).join('');
    host.innerHTML = '<svg viewBox="0 0 1000 38" preserveAspectRatio="none" aria-hidden="true">' +
      '<line x1="0" y1="1" x2="1000" y2="1" stroke="var(--admin-ink-15,rgba(13,13,11,.15))"></line>' +
      '<line x1="0" y1="20" x2="1000" y2="20" stroke="var(--admin-ink-15,rgba(13,13,11,.15))"></line>' +
      '<line x1="0" y1="37" x2="1000" y2="37" stroke="var(--admin-ink-15,rgba(13,13,11,.15))"></line>' +
      '<g>' + bars + '</g></svg>';
  }

  function renderDetail(trace) {
    var head = q('detail-head');
    var wfWrap = q('waterfall-wrap');
    if (!head || !wfWrap) return;
    if (!trace) {
      head.innerHTML = '<div class="telemetry-detail-title">No trace selected</div>';
      wfWrap.innerHTML = renderAxis() + '<div class="telemetry-waterfall"><div class="telemetry-empty">Select a request above to inspect its trace.</div></div>';
      q('overview').innerHTML = '';
      return;
    }
    var op = opLabel(state.ops, trace.rootOp);
    var r = parseRoute(op);
    var wall = wallMsFor(state.snapshot || {}, trace);
    var errCount = 0;
    var rootSpan = null;
    trace.spans.forEach(function (sp) {
      if (sp.error || (sp.status && sp.status >= 500)) errCount++;
      if (!sp.parent) rootSpan = sp;
    });
    var rootCov = rootSpan ? coverageFor(trace, rootSpan) : null;
    var detailScrollEl = wfWrap.querySelector('.telemetry-waterfall');
    var detailScroll = state.detailTraceId === trace.id ? readScroll(detailScrollEl) : null;
    var detailTraceChanged = state.detailTraceId !== trace.id;
    state.detailTraceId = trace.id;
    head.innerHTML = '<div class="telemetry-detail-title">' +
        '<span class="telemetry-status-chip ' + statusClass(trace.status) + '">' + esc(trace.status || '—') + '</span>' +
        (r.method ? '<span class="tm-method telemetry-badge">' + esc(r.method) + '</span>' : '') +
        '<span title="' + esc(op) + '">' + esc(r.path) + '</span>' +
        '<span class="telemetry-badge ' + (traceError(trace) ? 'is-error' : 'is-ok') + '">' + esc(fmtMs(trace.dur)) + '</span>' +
        (errCount ? '<span class="telemetry-badge is-error">' + errCount + ' error' + (errCount === 1 ? '' : 's') + '</span>' : '') +
        (trace.origin ? '<span class="telemetry-badge telemetry-origin-badge" title="' + esc('Interaction source' + (trace.context ? ' · ' + trace.context : '')) + '">from ' + esc(trace.origin) + '</span>' : '') +
        (trace.orphan ? '<span class="telemetry-badge is-warn" title="Root span not recorded yet (in-flight or evicted)">incomplete trace</span>' : '') +
      '</div>' +
      '<div class="telemetry-detail-sub"><span>' + esc(trace.spans.length) + ' spans</span>' +
        (trace.orphan ? '<span>root span pending</span>' : '') +
        (trace.context ? '<span class="telemetry-context" title="' + esc(trace.context) + '">context: ' + esc(trace.context) + '</span>' : '') +
        (rootCov ? '<span title="Time in the root span not covered by direct child spans (self work, I/O or event-loop wait)">unaccounted ' + esc(fmtMs(rootCov.self_ns)) + ' · ' + rootCov.self_pct.toFixed(1) + '%</span>' : '') +
        (wall ? '<span>' + esc(stampMs(wall)) + '</span>' : '') +
        '<span title="' + esc(trace.id) + '">trace ' + esc(trace.id) + '</span>' +
      '</div>';
    renderOverview(trace);
    var rows = traceTree(trace);
    var total = Math.max(1, trace.dur);
    var html = renderAxis() + '<div class="telemetry-waterfall" data-tm="waterfall">';
    rows.forEach(function (row) {
      var sp = row.span;
      var name = opLabel(state.ops, sp.op);
      var off = Math.max(0, sp.start_ns - trace.start);
      var left = Math.min(100, (off / total) * 100);
      var width = Math.max(1.2, Math.min(100 - left, (Math.max(1, sp.dur_ns) / total) * 100));
      var isErr = !!sp.error || (sp.status && sp.status >= 500);
      var cls = 'telemetry-wf-row' + (isErr ? ' is-error' : '') + (String(state.selectedSpan) === String(sp.span) ? ' is-selected' : '');
      var key = trace.id + ':' + sp.span;
      var cov = coverageFor(trace, sp);
      var color = isErr ? 'var(--admin-red,#E4402A)' : depthColor(row.depth);
      var inner = '';
      if (cov.childCount > 0 && cov.covered_ns > 0 && sp.dur_ns > 0) {
        cov.children.forEach(function (kid) {
          var a = Math.max(sp.start_ns, kid.start_ns);
          var b = Math.min(sp.start_ns + sp.dur_ns, kid.start_ns + Math.max(0, kid.dur_ns));
          if (b <= a) return;
          var kl = ((a - sp.start_ns) / sp.dur_ns) * 100;
          var kw = ((b - a) / sp.dur_ns) * 100;
          inner += '<span class="telemetry-wf-child" style="left:' + kl.toFixed(2) + '%;width:' + Math.max(0.6, kw).toFixed(2) + '%"></span>';
        });
      }
      html += '<div class="' + cls + '" data-span="' + sp.span + '" data-depth="' + row.depth + '">' +
        '<div class="telemetry-wf-label" style="padding-left:' + (row.depth * 12) + 'px">' +
          '<button class="telemetry-wf-toggle' + (row.hasChildren ? '' : ' is-empty') + '" type="button" data-toggle="' + esc(key) + '" aria-label="' + (row.collapsed ? 'Expand' : 'Collapse') + '">' + (row.collapsed ? '▸' : '▾') + '</button>' +
          '<span class="telemetry-op-dot" style="background:' + depthColor(row.depth) + '"></span>' +
          '<span class="tm-name" title="' + esc(name) + ' · self ' + esc(fmtMs(cov.self_ns)) + ' (' + cov.self_pct.toFixed(1) + '%)">' + esc(name) + '</span>' +
        '</div>' +
        '<div class="telemetry-wf-track"><span class="telemetry-wf-bar' + (inner ? ' has-children' : '') + '" style="left:' + left.toFixed(2) + '%;width:' + width.toFixed(2) + '%;--bar-color:' + color + '">' + inner + '</span></div>' +
        '<span class="telemetry-wf-dur" title="self ' + esc(fmtMs(cov.self_ns)) + '">' + esc(fmtMs(sp.dur_ns)) + '</span>' +
        '</div>';
    });
    html += '</div>';
    wfWrap.innerHTML = html;
    restoreScroll(wfWrap.querySelector('.telemetry-waterfall'), detailTraceChanged ? { top: 0, left: 0 } : detailScroll);
    wfWrap.querySelectorAll('[data-toggle]').forEach(function (el) {
      el.addEventListener('click', function (ev) {
        ev.stopPropagation();
        var k = el.getAttribute('data-toggle');
        if (state.collapsed[k]) delete state.collapsed[k]; else state.collapsed[k] = true;
        renderDetail(trace);
        renderInspector(trace);
      });
    });
    wfWrap.querySelectorAll('[data-span]').forEach(function (el) {
      el.addEventListener('click', function () {
        state.selectedSpan = el.getAttribute('data-span');
        renderDetail(trace);
        renderInspector(trace);
      });
    });
  }

  function edgeForSpan(sp) {
    var edges = (state.snapshot && state.snapshot.edges) || [];
    for (var i = 0; i < edges.length; i++) {
      if (edges[i].op === sp.op && edges[i].parent_op === sp.parent_op) return edges[i];
    }
    return null;
  }

  function renderHist(edge) {
    if (!edge) return '';
    var hist = edge.hist || [];
    var maxH = Math.max.apply(null, hist.concat([1]));
    return hist.map(function (v, i) {
      return '<span class="telemetry-hist-bar' + (i >= 28 && v > 0 ? ' is-hot' : '') + '" style="height:' + Math.max(1, (v / maxH) * 100) + '%" title="bucket ' + i + ': ' + v + '"></span>';
    }).join('');
  }

