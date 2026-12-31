// Workspace analytics viewer. Renders the JSON snapshot from
// /workspace/analytics/data into summary cards, a small bar chart and tables.
(function () {
	'use strict';
	var RANGES = [
		{ days: 1, label: '24h' },
		{ days: 7, label: '7 days' },
		{ days: 30, label: '30 days' }
	];

	function el(tag, cls, text) {
		var node = document.createElement(tag);
		if (cls) node.className = cls;
		if (text !== undefined && text !== null) node.textContent = String(text);
		return node;
	}

	function fmt(n) {
		n = Number(n) || 0;
		return n.toLocaleString('en-US');
	}

	function card(label, value, hint) {
		var c = el('div', 'stat-card analytics-card');
		c.appendChild(el('span', 'stat-label', label));
		c.appendChild(el('strong', 'stat-value', fmt(value)));
		if (hint) c.appendChild(el('span', 'analytics-card-hint', hint));
		return c;
	}

	function table(title, columns, rows, emptyText) {
		var section = el('section', 'analytics-panel');
		var head = el('div', 'analytics-panel-head');
		head.appendChild(el('h2', 'analytics-panel-title', title));
		head.appendChild(el('span', 'analytics-panel-count', rows.length ? String(rows.length) : '0'));
		section.appendChild(head);
		if (!rows.length) {
			section.appendChild(el('p', 'analytics-empty', emptyText || 'No data in this range.'));
			return section;
		}
		var tableEl = el('table', 'analytics-table');
		var thead = document.createElement('thead');
		var trh = document.createElement('tr');
		columns.forEach(function (col) {
			trh.appendChild(el('th', col.num ? 'num' : '', col.label));
		});
		thead.appendChild(trh);
		tableEl.appendChild(thead);
		var tbody = document.createElement('tbody');
		rows.forEach(function (row) {
			var tr = document.createElement('tr');
			columns.forEach(function (col) {
				var td = el('td', col.num ? 'num' : '', col.render ? col.render(row) : row[col.key]);
				if (col.title && !col.num) td.title = row[col.key] || '';
				tr.appendChild(td);
			});
			tbody.appendChild(tr);
		});
		tableEl.appendChild(tbody);
		section.appendChild(tableEl);
		return section;
	}

	function renderChart(series) {
		var panel = el('section', 'analytics-panel analytics-chart-panel');
		var head = el('div', 'analytics-panel-head');
		head.appendChild(el('h2', 'analytics-panel-title', 'Daily pageviews'));
		head.appendChild(el('span', 'analytics-panel-count', series.length ? String(series.length) + (series.length === 1 ? ' day' : ' days') : '0'));
		panel.appendChild(head);
		if (!series.length) {
			panel.appendChild(el('p', 'analytics-empty', 'No pageviews in this range.'));
			return panel;
		}
		var max = 1;
		series.forEach(function (row) { if (Number(row[1]) > max) max = Number(row[1]); });
		var chart = el('div', 'analytics-chart');
		series.forEach(function (row) {
			var barWrap = el('div', 'analytics-bar-wrap');
			var bar = el('div', 'analytics-bar');
			var h = Math.max(4, Math.round((Number(row[1]) || 0) / max * 100));
			bar.style.height = h + '%';
			bar.title = row[0] + ' — ' + fmt(row[1]) + ' pageviews, ' + fmt(row[2]) + ' visitors';
			barWrap.appendChild(bar);
			var label = el('span', 'analytics-bar-label', String(row[0] || '').slice(5));
			barWrap.appendChild(label);
			chart.appendChild(barWrap);
		});
		panel.appendChild(chart);
		return panel;
	}

	function renderInto(root, data, days, reload) {
		root.textContent = '';
		var toolbar = el('div', 'analytics-toolbar');
		var rangeWrap = el('div', 'analytics-ranges');
		RANGES.forEach(function (r) {
			var btn = el('button', 'analytics-range-btn' + (r.days === days ? ' is-active' : ''), r.label);
			btn.type = 'button';
			btn.setAttribute('data-ui-id', 'analytics.range.' + r.days);
			btn.addEventListener('click', function () { reload(r.days); });
			rangeWrap.appendChild(btn);
		});
		toolbar.appendChild(rangeWrap);
		var stamp = data && data.generated_at ? new Date(Number(data.generated_at) * 1000).toLocaleString() : '';
		toolbar.appendChild(el('span', 'analytics-stamp', stamp ? 'Updated ' + stamp : ''));
		root.appendChild(toolbar);

		var summary = (data && data.summary) || {};
		var cards = el('div', 'stat-grid analytics-cards');
		cards.appendChild(card('Pageviews', summary.pageviews, 'Theme pages rendered'));
		cards.appendChild(card('Visitors', summary.visitors, 'Unique first-party IDs'));
		cards.appendChild(card('Sessions', summary.sessions, '30 minute sessions'));
		cards.appendChild(card('Behavior events', summary.events, 'Dwell, scroll, clicks'));
		root.appendChild(cards);

		root.appendChild(renderChart((data && data.series) || []));

		var grid = el('div', 'analytics-grid');
		var pages = (data && data.pages) || [];
		var refs = (data && data.referrers) || [];
		var countries = (data && data.countries) || [];
		var devices = (data && data.devices) || [];
		var events = (data && data.events) || [];
		var clicks = (data && data.clicks) || [];

		grid.appendChild(table('Top pages', [
			{ key: 0, label: 'Path', title: true },
			{ key: 1, label: 'Views', num: true, render: function (r) { return fmt(r[1]); } },
			{ key: 2, label: 'Visitors', num: true, render: function (r) { return fmt(r[2]); } }
		], pages, 'No pageviews in this range.'));

		grid.appendChild(table('Behavior events', [
			{ key: 0, label: 'Event' },
			{ key: 1, label: 'Count', num: true, render: function (r) { return fmt(r[1]); } },
			{ key: 2, label: 'Avg value', num: true, render: function (r) { return fmt(r[2]); } }
		], events, 'No behavior events yet.'));

		grid.appendChild(table('Referrers', [
			{ key: 0, label: 'Host', title: true },
			{ key: 1, label: 'Views', num: true, render: function (r) { return fmt(r[1]); } }
		], refs, 'No external referrers.'));

		grid.appendChild(table('Countries', [
			{ key: 0, label: 'Country' },
			{ key: 1, label: 'Views', num: true, render: function (r) { return fmt(r[1]); } },
			{ key: 2, label: 'Visitors', num: true, render: function (r) { return fmt(r[2]); } }
		], countries, 'No country data.'));

		grid.appendChild(table('Devices', [
			{ key: 0, label: 'Device' },
			{ key: 1, label: 'Views', num: true, render: function (r) { return fmt(r[1]); } }
		], devices, 'No device data.'));

		grid.appendChild(table('Top clicks & outbound', [
			{ key: 0, label: 'Target', title: true },
			{ key: 1, label: 'Count', num: true, render: function (r) { return fmt(r[1]); } }
		], clicks, 'No clicks recorded yet.'));

		root.appendChild(grid);
	}

	function mount(root) {
		if (!root || root.getAttribute('data-analytics-mounted') === '1') return;
		root.setAttribute('data-analytics-mounted', '1');
		var page = root.closest('[data-analytics-ui]');
		var endpoint = (page && page.getAttribute('data-analytics-endpoint')) || '/workspace/analytics/data';
		var days = 7;
		var reqSeq = 0;

		function load(nextDays) {
			days = nextDays || days;
			var seq = ++reqSeq;
			root.setAttribute('aria-busy', 'true');
			fetch(endpoint + '?days=' + encodeURIComponent(String(days)), {
				headers: { Accept: 'application/json' },
				credentials: 'same-origin'
			}).then(function (res) {
				if (!res.ok) throw new Error('HTTP ' + res.status);
				return res.json();
			}).then(function (data) {
				if (seq !== reqSeq || !root.isConnected) return;
				root.removeAttribute('aria-busy');
				renderInto(root, data, days, load);
			}).catch(function (err) {
				if (seq !== reqSeq || !root.isConnected) return;
				root.removeAttribute('aria-busy');
				root.textContent = '';
				var msg = el('p', 'analytics-empty', 'Could not load analytics: ' + (err && err.message ? err.message : 'request failed'));
				root.appendChild(msg);
			});
		}
		load(days);
		var timer = setInterval(function () {
			if (!root.isConnected) { clearInterval(timer); return; }
			if (document.visibilityState === 'hidden') return;
			load(days);
		}, 60000);
	}

	function scan() {
		document.querySelectorAll('[data-analytics-viewer]').forEach(mount);
	}

	window.HuginnAnalyticsViewer = { mount: mount, scan: scan, refresh: scan };
	if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', scan);
	else scan();
	if (typeof MutationObserver === 'function') {
		new MutationObserver(function () { scan(); }).observe(document.documentElement || document, { childList: true, subtree: true });
	}
})();
