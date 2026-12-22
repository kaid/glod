/* In-process telemetry explorer: request table, trace flame/waterfall tree,
   span inspector and topology view (Huginn telemetry). */
(function () {
  'use strict';
  if (window.__telemetryUiLoaded) return;
  window.__telemetryUiLoaded = true;

  var STYLE_ID = 'telemetry-ui-style';
  var state = {
    root: null,
    endpoint: '',
    enabled: false,
    timer: null,
    paused: false,
    sort: 'slow',
    tab: 'traces',
    query: '',
    errorsOnly: false,
    snapshot: null,
    ops: {},
    selectedTrace: '',
    selectedSpan: '',
    selectedEdge: '',
    collapsed: {},
    detailTraceId: '',
    inspectorSpan: '',
    inspectorTraceId: '',
    error: '',
    loading: false,
  };

  function injectStyle() {
    if (document.getElementById(STYLE_ID)) return;
    var css = `
.telemetry-app { display:flex; flex-direction:column; gap:12px; color:var(--admin-ink,#0D0D0B); }
.telemetry-head { display:flex; align-items:center; justify-content:space-between; gap:12px; flex-wrap:wrap; }
.telemetry-title-row { display:flex; align-items:center; gap:10px; flex-wrap:wrap; }
.telemetry-title { margin:0; font-family:var(--admin-serif,var(--serif)); font-size:22px; letter-spacing:-.02em; }
.telemetry-kicker { font:700 10px var(--admin-mono,monospace); letter-spacing:.12em; text-transform:uppercase; color:var(--admin-ink-50,#6b665c); }
.telemetry-controls { display:flex; align-items:center; gap:8px; flex-wrap:wrap; }
.telemetry-btn { height:30px; padding:0 11px; border:1.5px solid var(--admin-ink,#0D0D0B); background:var(--admin-panel,#F8F6EF); color:var(--admin-ink,#0D0D0B); font:700 10px var(--admin-mono,monospace); letter-spacing:.06em; text-transform:uppercase; cursor:pointer; }
.telemetry-btn:hover { background:var(--admin-ochre,#F7C41A); }
.telemetry-btn.is-active { background:var(--admin-ink,#0D0D0B); color:var(--admin-panel,#F8F6EF); }
.telemetry-btn.is-danger.is-active { background:var(--admin-red,#E4402A); border-color:var(--admin-red,#E4402A); color:#fff; }
.telemetry-status { font:11px var(--admin-mono,monospace); color:var(--admin-ink-50,#6b665c); }
.telemetry-status.is-error { color:var(--admin-red,#E4402A); }
.telemetry-metrics { display:grid; grid-template-columns:repeat(5,minmax(0,1fr)); gap:8px; }
@media (max-width:860px){ .telemetry-metrics { grid-template-columns:repeat(2,minmax(0,1fr)); } }
.telemetry-metric { border:1.5px solid var(--admin-ink,#0D0D0B); background:var(--admin-panel,#F8F6EF); padding:8px 10px; min-width:0; }
.telemetry-metric-label { font:700 9px var(--admin-mono,monospace); letter-spacing:.12em; text-transform:uppercase; color:var(--admin-ink-50,#6b665c); }
.telemetry-metric-value { margin-top:3px; font:700 20px var(--admin-mono,monospace); line-height:1; overflow:hidden; text-overflow:ellipsis; }
.telemetry-tabs { display:flex; align-items:center; gap:0; border-bottom:1.5px solid var(--admin-ink,#0D0D0B); }
.telemetry-tab { height:32px; padding:0 14px; border:1.5px solid transparent; border-bottom:0; background:transparent; color:var(--admin-ink-50,#6b665c); font:700 10px var(--admin-mono,monospace); letter-spacing:.08em; text-transform:uppercase; cursor:pointer; margin-bottom:-1.5px; }
.telemetry-tab:hover { color:var(--admin-ink,#0D0D0B); }
.telemetry-tab.is-active { color:var(--admin-ink,#0D0D0B); border-color:var(--admin-ink,#0D0D0B); background:var(--admin-panel,#F8F6EF); }
.telemetry-tab .telemetry-tab-count { margin-left:6px; opacity:.65; }
.telemetry-view[hidden] { display:none !important; }
.telemetry-view { display:flex; flex-direction:column; gap:12px; }
.telemetry-panel { border:1.5px solid var(--admin-ink,#0D0D0B); background:var(--admin-panel,#F8F6EF); min-width:0; }
.telemetry-panel-head { display:flex; align-items:center; justify-content:space-between; gap:8px; padding:8px 12px; border-bottom:1.5px solid var(--admin-ink,#0D0D0B); background:var(--admin-panel-2,#F1EDE0); flex-wrap:wrap; }
.telemetry-panel-title { margin:0; font:700 10px var(--admin-mono,monospace); letter-spacing:.12em; text-transform:uppercase; }
.telemetry-panel-sub { font:10px var(--admin-mono,monospace); color:var(--admin-ink-50,#6b665c); }
.telemetry-list-tools { display:flex; align-items:center; gap:6px; flex-wrap:wrap; }
.telemetry-filter { height:28px; width:200px; max-width:100%; border:1.5px solid var(--admin-ink,#0D0D0B); background:var(--admin-panel,#F8F6EF); color:inherit; font:11px var(--admin-mono,monospace); padding:0 8px; outline:none; }
.telemetry-filter:focus { background:#fff; }
.telemetry-trace-list { max-height:250px; overflow:auto; }
.telemetry-trace-row { display:grid; grid-template-columns:82px minmax(0,1fr) 150px 56px 90px 96px 74px; gap:8px; align-items:center; padding:6px 10px; border-bottom:1px solid var(--admin-ink-15,rgba(13,13,11,.15)); cursor:pointer; background:transparent; color:inherit; font:inherit; text-align:left; width:100%; border-left:0; border-right:0; border-top:0; }
.telemetry-trace-origin { display:flex; align-items:center; gap:4px; min-width:0; overflow:hidden; }
@media (max-width:1000px){ .telemetry-trace-row { grid-template-columns:74px minmax(0,1fr) 56px 74px; } .telemetry-trace-row .tm-col-origin,.telemetry-trace-row .tm-col-spans,.telemetry-trace-row .tm-col-id { display:none; } }
.telemetry-trace-row:hover { background:var(--admin-panel-2,#F1EDE0); }
.telemetry-trace-row.is-selected { background:var(--admin-ochre,#F7C41A); }
.telemetry-trace-time { font:10px var(--admin-mono,monospace); color:var(--admin-ink-50,#6b665c); white-space:nowrap; }
.telemetry-trace-row.is-selected .telemetry-trace-time { color:var(--admin-ink,#0D0D0B); }
.telemetry-trace-op { font:700 11px var(--admin-mono,monospace); white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
.telemetry-trace-op .tm-method { display:inline-block; min-width:34px; margin-right:5px; padding:1px 4px; border:1px solid var(--admin-ink,#0D0D0B); font-size:9px; text-align:center; background:var(--admin-panel-2,#F1EDE0); }
.telemetry-trace-row.is-selected .telemetry-trace-op .tm-method { background:var(--admin-panel,#F8F6EF); }
.telemetry-status-chip { display:inline-flex; align-items:center; justify-content:center; min-width:38px; height:18px; padding:0 5px; border:1px solid var(--admin-ink,#0D0D0B); font:700 9px var(--admin-mono,monospace); }
.telemetry-status-chip.is-ok { background:#e8f3ec; }
.telemetry-status-chip.is-redirect { background:#eef0fb; }
.telemetry-status-chip.is-warn { background:var(--admin-ochre,#F7C41A); }
.telemetry-status-chip.is-error { background:var(--admin-red,#E4402A); color:#fff; border-color:var(--admin-red,#E4402A); }
.telemetry-trace-dur { display:flex; align-items:center; justify-content:flex-end; gap:6px; font:10px var(--admin-mono,monospace); white-space:nowrap; }
.tm-mini-bar { width:52px; height:6px; background:var(--admin-ink-15,rgba(13,13,11,.15)); position:relative; }
.tm-mini-bar > span { position:absolute; top:0; bottom:0; left:0; background:var(--admin-blue,#1E3AE0); min-width:1px; }
.telemetry-trace-row.is-selected .tm-mini-bar > span { background:var(--admin-ink,#0D0D0B); }
.telemetry-trace-row.is-error .tm-mini-bar > span { background:var(--admin-red,#E4402A); }
.telemetry-trace-row.is-selected.is-error .tm-mini-bar > span { background:var(--admin-red,#E4402A); }
.telemetry-trace-meta { font:10px var(--admin-mono,monospace); color:var(--admin-ink-50,#6b665c); text-align:right; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
.telemetry-trace-row.is-selected .telemetry-trace-meta { color:var(--admin-ink,#0D0D0B); }
.tm-origin-chip { display:inline-block; padding:1px 4px; border:1px solid var(--admin-ink,#0D0D0B); background:var(--admin-panel-2,#F1EDE0); color:var(--admin-ink-70,#4b4740); font:700 8.5px var(--admin-mono,monospace); max-width:100%; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.telemetry-trace-row.is-selected .tm-origin-chip { background:var(--admin-panel,#F8F6EF); color:var(--admin-ink,#0D0D0B); }
.telemetry-context { font:10px var(--admin-mono,monospace); color:var(--admin-ink-50,#6b665c); max-width:420px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.telemetry-detail-head { display:flex; align-items:center; justify-content:space-between; gap:10px; flex-wrap:wrap; padding:10px 12px; border-bottom:1.5px solid var(--admin-ink,#0D0D0B); background:var(--admin-panel-2,#F1EDE0); }
.telemetry-detail-title { display:flex; align-items:center; gap:8px; flex-wrap:wrap; min-width:0; font:700 12px var(--admin-mono,monospace); }
.telemetry-detail-sub { display:flex; align-items:center; gap:10px; flex-wrap:wrap; font:10px var(--admin-mono,monospace); color:var(--admin-ink-50,#6b665c); }
.telemetry-detail-body { display:grid; grid-template-columns:minmax(0,1fr) 270px; align-items:stretch; }
@media (max-width:1000px){ .telemetry-detail-body { grid-template-columns:minmax(0,1fr); } .telemetry-inspector { border-left:0 !important; border-top:1.5px solid var(--admin-ink,#0D0D0B); } }
.telemetry-wf-wrap { min-width:0; border-right:0; }
.telemetry-overview { padding:6px 10px; border-bottom:1px solid var(--admin-ink-15,rgba(13,13,11,.15)); background:var(--admin-panel,#F8F6EF); }
.telemetry-overview svg { display:block; width:100%; height:38px; }
.telemetry-axis { display:grid; grid-template-columns:minmax(190px,250px) minmax(0,1fr) 72px; align-items:center; padding:4px 10px 0; font:9px var(--admin-mono,monospace); color:var(--admin-ink-50,#6b665c); border-bottom:1px solid var(--admin-ink-15,rgba(13,13,11,.15)); }
.telemetry-axis-ticks { position:relative; height:16px; }
.telemetry-axis-ticks span { position:absolute; top:0; transform:translateX(-50%); white-space:nowrap; }
.telemetry-axis-ticks span:first-child { transform:none; }
.telemetry-axis-ticks span:last-child { transform:translateX(-100%); }
.telemetry-waterfall { padding:0 0 8px; max-height:440px; overflow:auto; }
.telemetry-wf-row { display:grid; grid-template-columns:minmax(190px,250px) minmax(0,1fr) 72px; gap:0; align-items:center; min-height:26px; border-bottom:1px solid var(--admin-ink-15,rgba(13,13,11,.15)); cursor:pointer; padding:0 10px; }
.telemetry-wf-row:hover { background:var(--admin-panel-2,#F1EDE0); }
.telemetry-wf-row.is-selected { background:var(--admin-ochre,#F7C41A); }
.telemetry-wf-label { display:flex; align-items:center; gap:4px; min-width:0; font:11px var(--admin-mono,monospace); padding:4px 8px 4px 0; }
.telemetry-wf-label .tm-name { white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
.telemetry-wf-toggle { width:14px; height:14px; flex:0 0 14px; display:inline-flex; align-items:center; justify-content:center; border:0; background:transparent; color:inherit; cursor:pointer; font:10px var(--admin-mono,monospace); padding:0; opacity:.65; }
.telemetry-wf-toggle.is-empty { visibility:hidden; }
.telemetry-op-dot { width:7px; height:7px; flex:0 0 7px; display:inline-block; background:var(--admin-blue,#1E3AE0); }
.telemetry-wf-track { position:relative; height:14px; background:linear-gradient(to right, transparent calc(25% - .5px), var(--admin-ink-15,rgba(13,13,11,.15)) 25%, transparent calc(25% + .5px), transparent calc(50% - .5px), var(--admin-ink-15,rgba(13,13,11,.15)) 50%, transparent calc(50% + .5px), transparent calc(75% - .5px), var(--admin-ink-15,rgba(13,13,11,.15)) 75%, transparent calc(75% + .5px)); }
.telemetry-wf-bar { position:absolute; top:2px; bottom:2px; min-width:2px; background:var(--bar-color,var(--admin-blue,#1E3AE0)); overflow:hidden; }
.telemetry-wf-row.is-error .telemetry-wf-bar { --bar-color:var(--admin-red,#E4402A); }
.telemetry-wf-row.is-selected .telemetry-wf-bar { --bar-color:var(--admin-ink,#0D0D0B); }
.telemetry-wf-bar.has-children { background:repeating-linear-gradient(135deg,var(--admin-ink-25,rgba(13,13,11,.28)) 0 2px,transparent 2px 5px); box-shadow:inset 0 0 0 1px var(--admin-ink-15,rgba(13,13,11,.18)); }
.telemetry-wf-bar .telemetry-wf-child { position:absolute; top:0; bottom:0; min-width:1.5px; background:var(--bar-color,var(--admin-blue,#1E3AE0)); }
.telemetry-wf-dur { font:10px var(--admin-mono,monospace); text-align:right; white-space:nowrap; }
.telemetry-inspector { border-left:1.5px solid var(--admin-ink,#0D0D0B); background:var(--admin-panel,#F8F6EF); min-width:0; display:flex; flex-direction:column; }
.telemetry-inspector-head { padding:8px 12px; border-bottom:1px solid var(--admin-ink-15,rgba(13,13,11,.15)); background:var(--admin-panel-2,#F1EDE0); display:flex; align-items:center; justify-content:space-between; gap:6px; }
.telemetry-inspector-title { margin:0; font:700 10px var(--admin-mono,monospace); letter-spacing:.10em; text-transform:uppercase; }
.telemetry-inspector-body { padding:12px; font:11px/1.55 var(--admin-mono,monospace); overflow:auto; overflow-wrap:anywhere; max-height:470px; }
.telemetry-kv { display:grid; grid-template-columns:max-content minmax(0,1fr); gap:5px 10px; margin:0 0 12px; }
.telemetry-kv dt { color:var(--admin-ink-50,#6b665c); }
.telemetry-kv dd { margin:0; }
.telemetry-kv dd strong { font-weight:700; }
.telemetry-inspector-name { font:700 13px/1.3 var(--admin-mono,monospace); margin:0 0 8px; }
.telemetry-inspector-section { margin:12px 0 6px; padding-top:8px; border-top:1px solid var(--admin-ink-15,rgba(13,13,11,.15)); font:700 9px var(--admin-mono,monospace); letter-spacing:.12em; text-transform:uppercase; color:var(--admin-ink-50,#6b665c); }
.telemetry-empty { padding:24px 14px; text-align:center; font:11px var(--admin-mono,monospace); color:var(--admin-ink-50,#6b665c); }
.telemetry-hist { display:flex; align-items:flex-end; gap:2px; height:42px; margin-top:6px; padding-top:4px; border-bottom:1.5px solid var(--admin-ink,#0D0D0B); }
.telemetry-hist-bar { flex:1; min-width:2px; background:var(--admin-ink,#0D0D0B); }
.telemetry-hist-bar.is-hot { background:var(--admin-red,#E4402A); }
.telemetry-badge { display:inline-block; padding:1px 5px; border:1px solid var(--admin-ink,#0D0D0B); font:700 9px var(--admin-mono,monospace); text-transform:uppercase; white-space:nowrap; }
.telemetry-badge.is-error { background:var(--admin-red,#E4402A); color:#fff; border-color:var(--admin-red,#E4402A); }
.telemetry-badge.is-ok { background:#e8f3ec; }
.telemetry-badge.is-redirect { background:#eef0fb; }
.telemetry-badge.is-warn { background:var(--admin-ochre,#F7C41A); }
.telemetry-topology-layout { display:grid; grid-template-columns:minmax(0,1fr) 270px; align-items:stretch; }
@media (max-width:1000px){ .telemetry-topology-layout { grid-template-columns:minmax(0,1fr); } .telemetry-topology-layout .telemetry-inspector { border-left:0; border-top:1.5px solid var(--admin-ink,#0D0D0B); } }
.telemetry-topology { overflow:auto; padding:8px; min-height:220px; }
.telemetry-topology svg { display:block; max-width:none; }
.telemetry-topology text { font-family:var(--admin-mono,ui-monospace,monospace); }
.telemetry-topology .tm-edge { fill:none; stroke:var(--admin-ink,#0D0D0B); opacity:.5; cursor:pointer; }
.telemetry-topology .tm-edge:hover { opacity:.9; }
.telemetry-topology .tm-edge.is-error { stroke:var(--admin-red,#E4402A); stroke-dasharray:4 3; opacity:.9; }
.telemetry-topology .tm-edge.is-selected { stroke:var(--admin-blue,#1E3AE0); opacity:1; stroke-width:3 !important; }
.telemetry-topology .tm-node rect { fill:var(--admin-panel,#F8F6EF); stroke:var(--admin-ink,#0D0D0B); stroke-width:1.5; cursor:pointer; }
.telemetry-topology .tm-node:hover rect { fill:var(--admin-panel-2,#F1EDE0); }
.telemetry-topology .tm-node.is-selected rect { fill:var(--admin-ochre,#F7C41A); }
.telemetry-topology .tm-node text { fill:var(--admin-ink,#0D0D0B); font-size:11px; font-weight:700; pointer-events:none; }
.telemetry-topology .tm-node text.tm-node-sub { font-size:9px; font-weight:500; fill:var(--admin-ink-50,#6b665c); }
.telemetry-edge-list { border-top:1.5px solid var(--admin-ink,#0D0D0B); }
.telemetry-edge-row { display:grid; grid-template-columns:minmax(0,1.4fr) 54px 54px 72px 72px; gap:8px; align-items:center; padding:6px 12px; border-bottom:1px solid var(--admin-ink-15,rgba(13,13,11,.15)); font:10px var(--admin-mono,monospace); cursor:pointer; }
.telemetry-edge-row:hover { background:var(--admin-panel-2,#F1EDE0); }
.telemetry-edge-row.is-selected { background:var(--admin-ochre,#F7C41A); }
.telemetry-edge-row.head { background:var(--admin-panel-2,#F1EDE0); color:var(--admin-ink-50,#6b665c); font-weight:700; cursors:default; cursor:default; }
.telemetry-edge-op { white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
.telemetry-edge-num { text-align:right; }
.telemetry-edge-row .is-error { color:var(--admin-red,#E4402A); font-weight:700; }
.telemetry-query { width:100%; }
`;
    var el = document.createElement('style');
    el.id = STYLE_ID;
    el.textContent = css;
    document.head.appendChild(el);
  }

  function esc(v) {
    return String(v == null ? '' : v).replace(/[&<>"']/g, function (c) {
      return ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c];
    });
  }
  function fmtMs(ns) {
    var ms = Number(ns || 0) / 1e6;
    if (ms >= 1000) return (ms / 1000).toFixed(2) + 's';
    if (ms >= 100) return ms.toFixed(0) + 'ms';
    if (ms >= 10) return ms.toFixed(1) + 'ms';
    if (ms >= 1) return ms.toFixed(2) + 'ms';
    if (ms >= 0.1) return (ms * 1000).toFixed(0) + 'µs';
    return (ms * 1000).toFixed(1) + 'µs';
  }
  function fmtMsNum(ns) {
    var ms = Number(ns || 0) / 1e6;
    if (ms >= 1000) return (ms / 1000).toFixed(2) + 's';
    if (ms >= 100) return ms.toFixed(0) + 'ms';
    if (ms >= 10) return ms.toFixed(1) + 'ms';
    return ms.toFixed(2) + 'ms';
  }
  function fmtUptime(ms) {
    var s = Math.max(0, Math.floor((ms || 0) / 1000));
    if (s < 60) return s + 's';
    if (s < 3600) return Math.floor(s / 60) + 'm ' + (s % 60) + 's';
    return Math.floor(s / 3600) + 'h ' + Math.floor((s % 3600) / 60) + 'm';
  }
  function opLabel(ops, id) {
    if (!id) return '(root)';
    return ops[id] || ('op#' + id);
  }
  function shorten(s, n) {
    s = String(s || '');
    return s.length > n ? s.slice(0, n - 1) + '…' : s;
  }
  function parseRoute(op) {
    var s = String(op || '');
    var i = s.indexOf(' ');
    if (i > 0) return { method: s.slice(0, i), path: s.slice(i + 1), raw: s };
    return { method: '', path: s, raw: s };
  }
  function statusClass(code) {
    var c = Number(code || 0);
    if (c >= 500 || c === 0 && false) return 'is-error';
    if (c >= 400) return 'is-warn';
    if (c >= 300) return 'is-redirect';
    return 'is-ok';
  }
  function traceError(t) {
    if (t.error) return true;
    return t.status >= 500;
  }
  function depthColor(depth) {
    var colors = ['var(--admin-ink,#0D0D0B)', 'var(--admin-blue,#1E3AE0)', '#7a5c00', 'var(--admin-red,#E4402A)', '#2b6b4f', '#7a2f88'];
    return colors[depth % colors.length];
  }
  function stampMs(ms) {
    var d = new Date(ms);
    function p(n, w) { return String(n).padStart(w, '0'); }
    return p(d.getHours(), 2) + ':' + p(d.getMinutes(), 2) + ':' + p(d.getSeconds(), 2) + '.' + p(d.getMilliseconds(), 3);
  }
  function wallMsFor(snapshot, trace) {
    if (!snapshot || !snapshot.start_wall_ms) return 0;
    return Number(snapshot.start_wall_ms) + Number(trace.start || 0) / 1e6;
  }

  function rootEl() { return state.root; }
  function q(name) { return state.root ? state.root.querySelector('[data-tm="' + name + '"]') : null; }
  function qa(name) { return state.root ? Array.from(state.root.querySelectorAll('[data-tm="' + name + '"]')) : []; }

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
