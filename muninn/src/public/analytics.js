// Privacy-friendly visitor analytics behavior script.
// Sends small form-encoded beacons (dwell, scroll milestones, clicks, outbound
// links) and never reads form inputs or page text.
(function () {
	if (window.__muninnAnalyticsLoaded) return;
	window.__muninnAnalyticsLoaded = true;
	if (navigator.globalPrivacyControl === true || navigator.doNotTrack === "1" || window.doNotTrack === "1") return;
	const ENDPOINT = "/api/analytics/beacon";
	let currentPath = location.pathname + location.search;
	let pageStart = Date.now();
	let scrollMarks = {};
	let lastClick = { key: "", ts: 0 };
	let dwellSent = false;

	function trackable(path) {
		return path === "/" || path.indexOf("/story/") === 0 || path.indexOf("/tag/") === 0 || path.indexOf("/u/") === 0 || path.indexOf("/p/") === 0;
	}

	function beacon(fields) {
		try {
			const params = new URLSearchParams();
			const path = fields && fields.path ? fields.path : location.pathname;
			if (!trackable(path)) return;
			params.set("path", path);
			for (const k in fields) {
				if (Object.prototype.hasOwnProperty.call(fields, k) && fields[k] !== undefined && fields[k] !== null) {
					params.set(k, String(fields[k]));
				}
			}
			const body = params.toString();
			if (navigator.sendBeacon) {
				const ok = navigator.sendBeacon(ENDPOINT, body);
				if (ok) return;
			}
			if (typeof fetch === "function") {
				fetch(ENDPOINT, {
					method: "POST",
					headers: { "Content-Type": "application/x-www-form-urlencoded" },
					body,
					keepalive: true,
					credentials: "same-origin",
				}).catch(function () {});
			}
		} catch (err) {}
	}

	function flushDwell() {
		if (dwellSent) return;
		const ms = Math.max(0, Math.min(3600000, Date.now() - pageStart));
		if (ms < 500) return;
		dwellSent = true;
		beacon({ event: "dwell", value: ms });
	}

	function resetPage(path) {
		currentPath = path;
		pageStart = Date.now();
		scrollMarks = {};
		dwellSent = false;
	}

	function scrollPercent() {
		const doc = document.documentElement;
		const scrollTop = window.scrollY || doc.scrollTop || 0;
		const max = Math.max(1, (doc.scrollHeight || 0) - window.innerHeight);
		return Math.max(0, Math.min(100, Math.round((scrollTop / max) * 100)));
	}

	let scrollScheduled = false;
	function onScroll() {
		if (scrollScheduled) return;
		scrollScheduled = true;
		requestAnimationFrame(function () {
			scrollScheduled = false;
			const pct = scrollPercent();
			for (const mark of [25, 50, 75, 100]) {
				if (pct >= mark && !scrollMarks[mark]) {
					scrollMarks[mark] = true;
					beacon({ event: "scroll", value: mark });
				}
			}
		});
	}

	function cleanTarget(v) {
		return String(v || "").replace(/[^A-Za-z0-9_.:/@\-=, +]/g, "").slice(0, 80);
	}

	function onClick(ev) {
		const target = ev.target;
		if (!target || typeof target.closest !== "function") return;
		const link = target.closest("a[href]");
		if (link) {
			try {
				const href = link.getAttribute("href") || "";
				if (/^https?:\/\//i.test(href)) {
					const u = new URL(href, location.href);
					if (u.host && u.host !== location.host) {
						beacon({ event: "outbound", target: cleanTarget(u.hostname) });
						return;
					}
				}
			} catch (err) {}
		}
		const el = target.closest("[data-ui-id], [data-ui-context], [data-analytics-click]");
		if (!el) return;
		let id = el.getAttribute("data-ui-id") || el.getAttribute("data-ui-context") || el.getAttribute("data-analytics-click") || "";
		if (!id) return;
		const key = id;
		const now = Date.now();
		if (lastClick.key === key && now - lastClick.ts < 1000) return;
		lastClick = { key: key, ts: now };
		beacon({ event: "click", target: cleanTarget(id) });
	}

	document.addEventListener("click", onClick, true);
	window.addEventListener("scroll", onScroll, { passive: true });
	window.addEventListener("pagehide", function () { flushDwell(); });
	window.addEventListener("beforeunload", function () { flushDwell(); });
	document.addEventListener("visibilitychange", function () {
		if (document.visibilityState === "hidden") flushDwell();
	});
	document.addEventListener("huginn:navigate", function (ev) {
		flushDwell();
		const next = ev && ev.detail && ev.detail.path ? ev.detail.path : location.pathname;
		resetPage(next);
		beacon({ event: "pageview", path: next });
		onScroll();
	});
	window.__muninnAnalyticsFlush = flushDwell;
	onScroll();
})();
