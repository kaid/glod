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

