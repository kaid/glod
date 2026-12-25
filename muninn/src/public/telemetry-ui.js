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

// @include "../js/telemetry/telemetry_style.js"
// @include "../js/telemetry/telemetry_render.js"
// @include "../js/telemetry/telemetry_views.js"
