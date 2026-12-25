  function closeOtherPickers(root) {
    document.querySelectorAll('[data-andvari-datetime-picker], [data-andvari-datetime-range]').forEach(function (other) {
      if (other === root) return;
      var p = other.querySelector('[data-dtp-panel], [data-dtr-panel]');
      var t = other.querySelector('[data-dtp-trigger], [data-dtr-trigger]');
      if (p) p.hidden = true;
      if (t) t.setAttribute('aria-expanded', 'false');
    });
  }

  function initDateTimeRangePicker(root) {
    if (!root || root.dataset.andvariDtrBound === '1') return;
    root.dataset.andvariDtrBound = '1';
    var startHidden = root.querySelector('[data-dtr-start]');
    var endHidden = root.querySelector('[data-dtr-end]');
    var trigger = root.querySelector('[data-dtr-trigger]');
    var label = root.querySelector('[data-dtr-label]');
    var panel = root.querySelector('[data-dtr-panel]');
    var monthEl = root.querySelector('[data-dtr-month]');
    var daysEl = root.querySelector('[data-dtr-days]');
    var summary = root.querySelector('[data-dtr-summary]');
    var startTimeInput = root.querySelector('[data-dtr-start-time]');
    var endTimeInput = root.querySelector('[data-dtr-end-time]');
    if (!startHidden || !trigger || !panel) return;
    var mode = root.getAttribute('data-mode') === 'single' ? 'single' : 'range';
    var placeholder = label ? label.textContent : '';
    var monthsShort = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    var monthsLong = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    function pad(n) { return (n < 10 ? '0' : '') + n; }
    function parseValue(v) {
      var m = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})/.exec(String(v || ''));
      if (!m) return null;
      var y = +m[1], mo = +m[2], d = +m[3], hh = +m[4], mi = +m[5];
      if (mo < 1 || mo > 12 || d < 1 || d > 31 || hh > 23 || mi > 59) return null;
      return { y: y, m: mo, d: d, hh: hh, mm: mi };
    }
    function formatValue(s) {
      return s.y + '-' + pad(s.m) + '-' + pad(s.d) + 'T' + pad(s.hh) + ':' + pad(s.mm);
    }
    function formatShort(s) {
      return monthsShort[s.m - 1] + ' ' + s.d + ', ' + s.y + ' · ' + pad(s.hh) + ':' + pad(s.mm);
    }
    function dateKey(s) { return s.y * 10000 + s.m * 100 + s.d; }
    function formatLabel() {
      if (mode === 'single') return start ? formatShort(start) : placeholder;
      if (!start && !end) return placeholder;
      if (start && !end) return formatShort(start) + ' – …';
      if (!start && end) return '… – ' + formatShort(end);
      if (dateKey(start) === dateKey(end)) return monthsShort[start.m - 1] + ' ' + start.d + ', ' + start.y + ' · ' + pad(start.hh) + ':' + pad(start.mm) + '–' + pad(end.hh) + ':' + pad(end.mm);
      return monthsShort[start.m - 1] + ' ' + start.d + ' ' + pad(start.hh) + ':' + pad(start.mm) + ' – ' + monthsShort[end.m - 1] + ' ' + end.d + ' ' + pad(end.hh) + ':' + pad(end.mm);
    }
    var start = parseValue(startHidden.value);
    var end = endHidden ? parseValue(endHidden.value) : null;
    if (mode === 'single') end = null;
    var startH = start ? start.hh : 0, startM = start ? start.mm : 0;
    var endH = end ? end.hh : 23, endM = end ? end.mm : 59;
    var now = new Date();
    var anchor = start || end;
    var view = anchor ? new Date(anchor.y, anchor.m - 1, 1) : new Date(now.getFullYear(), now.getMonth(), 1);
    function sync(dispatch) {
      startHidden.value = start ? formatValue(start) : '';
      if (endHidden) endHidden.value = (mode === 'range' && end) ? formatValue(end) : '';
      if (label) label.textContent = formatLabel();
      if (startTimeInput) startTimeInput.value = pad(startH) + ':' + pad(startM);
      if (endTimeInput) endTimeInput.value = pad(endH) + ':' + pad(endM);
      if (summary) {
        if (mode === 'single') summary.textContent = start ? 'Selected ' + formatShort(start) : 'Select a date';
        else if (!start) summary.textContent = 'Select a start date';
        else if (!end) summary.textContent = start ? 'Start ' + formatShort(start) + ' · select an end date' : 'Select an end date';
        else summary.textContent = formatShort(start) + ' → ' + formatShort(end);
      }
      if (dispatch) {
        startHidden.dispatchEvent(new Event('input', { bubbles: true }));
        startHidden.dispatchEvent(new Event('change', { bubbles: true }));
        if (endHidden && mode === 'range') {
          endHidden.dispatchEvent(new Event('input', { bubbles: true }));
          endHidden.dispatchEvent(new Event('change', { bubbles: true }));
        }
      }
    }
    function render() {
      if (monthEl) monthEl.textContent = monthsLong[view.getMonth()] + ' ' + view.getFullYear();
      if (!daysEl) return;
      daysEl.innerHTML = '';
      var dayClass = daysEl.getAttribute('data-day-class') || 'andvari-dtr-day';
      var first = new Date(view.getFullYear(), view.getMonth(), 1);
      var offset = (first.getDay() + 6) % 7;
      var daysInMonth = new Date(view.getFullYear(), view.getMonth() + 1, 0).getDate();
      var today = new Date();
      for (var i = 0; i < offset; i++) {
        var empty = document.createElement('button');
        empty.type = 'button';
        empty.className = dayClass + ' is-empty';
        empty.setAttribute('data-empty', '1');
        empty.tabIndex = -1;
        inheritAndvariScope(root, empty);
        daysEl.appendChild(empty);
      }
      for (var d = 1; d <= daysInMonth; d++) {
        var btn = document.createElement('button');
        btn.type = 'button';
        btn.className = dayClass;
        btn.setAttribute('data-dtr-day', String(d));
        btn.textContent = String(d);
        inheritAndvariScope(root, btn);
        var cell = { y: view.getFullYear(), m: view.getMonth() + 1, d: d };
        if (start && start.y === cell.y && start.m === cell.m && start.d === cell.d) { btn.classList.add('is-selected'); btn.setAttribute('data-selected', '1'); }
        if (mode === 'range' && end && end.y === cell.y && end.m === cell.m && end.d === cell.d) { btn.classList.add('is-selected'); btn.setAttribute('data-selected', '1'); }
        if (mode === 'range' && start && end && dateKey(cell) >= dateKey(start) && dateKey(cell) <= dateKey(end)) {
          if (!btn.classList.contains('is-selected')) { btn.classList.add('is-in-range'); btn.setAttribute('data-in-range', '1'); }
        }
        if (today.getFullYear() === view.getFullYear() && today.getMonth() === view.getMonth() && today.getDate() === d) { btn.classList.add('is-today'); btn.setAttribute('data-today', '1'); }
        btn.addEventListener('click', (function (day) {
          return function (ev) {
            ev.preventDefault();
            ev.stopPropagation();
            var picked = { y: view.getFullYear(), m: view.getMonth() + 1, d: day };
            if (mode === 'single') {
              start = { y: picked.y, m: picked.m, d: picked.d, hh: startH, mm: startM };
              end = null;
            } else if (!start || (start && end)) {
              start = { y: picked.y, m: picked.m, d: picked.d, hh: startH, mm: startM };
              end = null;
            } else if (dateKey(picked) < dateKey(start)) {
              start = { y: picked.y, m: picked.m, d: picked.d, hh: startH, mm: startM };
              end = null;
            } else {
              end = { y: picked.y, m: picked.m, d: picked.d, hh: endH, mm: endM };
            }
            render();
            sync(true);
          };
        })(d));
        daysEl.appendChild(btn);
      }
    }
    function setOpen(open) {
      panel.hidden = !open;
      root.setAttribute('data-state', open ? 'open' : 'closed');
      trigger.setAttribute('aria-expanded', open ? 'true' : 'false');
      if (open) {
        closeOtherPickers(root);
        var a = start || end;
        if (a) view = new Date(a.y, a.m - 1, 1);
        else { var t = new Date(); view = new Date(t.getFullYear(), t.getMonth(), 1); }
        render();
        sync(false);
        panel.classList.remove('is-up');
        panel.removeAttribute('data-up');
        var pr = panel.getBoundingClientRect();
        var tr = trigger.getBoundingClientRect();
        if (pr.bottom > window.innerHeight - 8 && tr.top > pr.height + 12) { panel.classList.add('is-up'); panel.setAttribute('data-up', '1'); }
      }
    }
    trigger.addEventListener('click', function (ev) {
      ev.preventDefault();
      ev.stopPropagation();
      setOpen(panel.hidden);
    });
    var prev = root.querySelector('[data-dtr-prev]');
    if (prev) prev.addEventListener('click', function (ev) { ev.preventDefault(); view.setMonth(view.getMonth() - 1); render(); });
    var next = root.querySelector('[data-dtr-next]');
    if (next) next.addEventListener('click', function (ev) { ev.preventDefault(); view.setMonth(view.getMonth() + 1); render(); });
    function parseTime(v) {
      var m = /^(\d{2}):(\d{2})/.exec(v || '');
      if (!m) return null;
      return { h: parseInt(m[1], 10) || 0, m: parseInt(m[2], 10) || 0 };
    }
    function bindTime(input, isEnd) {
      if (!input) return;
      function apply(dispatch) {
        var t = parseTime(input.value);
        if (!t) return;
        if (isEnd) {
          endH = t.h; endM = t.m;
          if (end) { end.hh = t.h; end.mm = t.m; }
        } else {
          startH = t.h; startM = t.m;
          if (start) { start.hh = t.h; start.mm = t.m; }
        }
        sync(dispatch);
      }
      input.addEventListener('input', function () { apply(false); });
      input.addEventListener('change', function () { apply(true); });
    }
    bindTime(startTimeInput, false);
    bindTime(endTimeInput, true);
    var clear = root.querySelector('[data-dtr-clear]');
    if (clear) clear.addEventListener('click', function (ev) { ev.preventDefault(); start = null; end = null; render(); sync(true); setOpen(false); });
    var todayBtn = root.querySelector('[data-dtr-today]');
    if (todayBtn) todayBtn.addEventListener('click', function (ev) {
      ev.preventDefault();
      var t = new Date();
      if (mode === 'single') {
        start = { y: t.getFullYear(), m: t.getMonth() + 1, d: t.getDate(), hh: t.getHours(), mm: t.getMinutes() };
        startH = start.hh; startM = start.mm;
        end = null;
      } else {
        start = { y: t.getFullYear(), m: t.getMonth() + 1, d: t.getDate(), hh: 0, mm: 0 };
        end = { y: t.getFullYear(), m: t.getMonth() + 1, d: t.getDate(), hh: 23, mm: 59 };
        startH = 0; startM = 0; endH = 23; endM = 59;
      }
      view = new Date(t.getFullYear(), t.getMonth(), 1);
      render(); sync(true); setOpen(false);
    });
    document.addEventListener('click', function (ev) {
      if (!root.contains(ev.target) && !panel.hidden) setOpen(false);
    });
    document.addEventListener('keydown', function (ev) {
      if (ev.key === 'Escape' && !panel.hidden) { setOpen(false); trigger.focus(); }
    });
    render();
    sync(false);
    root.setAttribute('data-state', panel.hidden ? 'closed' : 'open');
  }

  function initDateTimePicker(root) {
    if (!root || root.dataset.andvariDtpBound === '1') return;
    root.dataset.andvariDtpBound = '1';
    var hidden = root.querySelector('[data-dtp-value]');
    var trigger = root.querySelector('[data-dtp-trigger]');
    var label = root.querySelector('[data-dtp-label]');
    var panel = root.querySelector('[data-dtp-panel]');
    var monthEl = root.querySelector('[data-dtp-month]');
    var daysEl = root.querySelector('[data-dtp-days]');
    var timeInput = root.querySelector('[data-dtp-time]');
    if (!hidden || !trigger || !panel) return;
    var placeholder = label ? label.textContent : '';
    var monthsShort = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    var monthsLong = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    function pad(n) { return (n < 10 ? '0' : '') + n; }
    function parseValue(v) {
      var m = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})/.exec(String(v || ''));
      if (!m) return null;
      var y = +m[1], mo = +m[2], d = +m[3], hh = +m[4], mi = +m[5];
      if (mo < 1 || mo > 12 || d < 1 || d > 31 || hh > 23 || mi > 59) return null;
      return { y: y, m: mo, d: d, hh: hh, mm: mi };
    }
    var selected = parseValue(hidden.value);
    var now = new Date();
    var timeH = selected ? selected.hh : 9;
    var timeM = selected ? selected.mm : 0;
    var view = selected ? new Date(selected.y, selected.m - 1, 1) : new Date(now.getFullYear(), now.getMonth(), 1);
    function formatValue(s) {
      return s.y + '-' + pad(s.m) + '-' + pad(s.d) + 'T' + pad(s.hh) + ':' + pad(s.mm);
    }
    function formatLabel(s) {
      if (!s) return placeholder;
      return monthsShort[s.m - 1] + ' ' + s.d + ', ' + s.y + ' · ' + pad(s.hh) + ':' + pad(s.mm);
    }
    function sync(dispatch) {
      hidden.value = selected ? formatValue(selected) : '';
      if (label) label.textContent = formatLabel(selected);
      if (timeInput) timeInput.value = pad(timeH) + ':' + pad(timeM);
      if (dispatch) {
        hidden.dispatchEvent(new Event('input', { bubbles: true }));
        hidden.dispatchEvent(new Event('change', { bubbles: true }));
      }
    }
    function render() {
      if (monthEl) monthEl.textContent = monthsLong[view.getMonth()] + ' ' + view.getFullYear();
      if (!daysEl) return;
      daysEl.innerHTML = '';
      var dayClass = daysEl.getAttribute('data-day-class') || 'andvari-dtp-day';
      var first = new Date(view.getFullYear(), view.getMonth(), 1);
      var offset = (first.getDay() + 6) % 7;
      var daysInMonth = new Date(view.getFullYear(), view.getMonth() + 1, 0).getDate();
      var today = new Date();
      for (var i = 0; i < offset; i++) {
        var empty = document.createElement('button');
        empty.type = 'button';
        empty.className = dayClass + ' is-empty';
        empty.setAttribute('data-empty', '1');
        empty.tabIndex = -1;
        inheritAndvariScope(root, empty);
        daysEl.appendChild(empty);
      }
      for (var d = 1; d <= daysInMonth; d++) {
        var btn = document.createElement('button');
        btn.type = 'button';
        btn.className = dayClass;
        btn.setAttribute('data-dtp-day', String(d));
        btn.textContent = String(d);
        inheritAndvariScope(root, btn);
        if (selected && selected.y === view.getFullYear() && selected.m === view.getMonth() + 1 && selected.d === d) { btn.classList.add('is-selected'); btn.setAttribute('data-selected', '1'); }
        if (today.getFullYear() === view.getFullYear() && today.getMonth() === view.getMonth() && today.getDate() === d) { btn.classList.add('is-today'); btn.setAttribute('data-today', '1'); }
        btn.addEventListener('click', (function (day) {
          return function (ev) {
            ev.preventDefault();
            ev.stopPropagation();
            selected = { y: view.getFullYear(), m: view.getMonth() + 1, d: day, hh: timeH, mm: timeM };
            render();
            sync(true);
          };
        })(d));
        daysEl.appendChild(btn);
      }
      if (timeInput) timeInput.value = pad(timeH) + ':' + pad(timeM);
    }
    function setOpen(open) {
      panel.hidden = !open;
      root.setAttribute('data-state', open ? 'open' : 'closed');
      trigger.setAttribute('aria-expanded', open ? 'true' : 'false');
      if (open) {
        closeOtherPickers(root);
        if (selected) view = new Date(selected.y, selected.m - 1, 1);
        else { var t = new Date(); view = new Date(t.getFullYear(), t.getMonth(), 1); }
        render();
        panel.classList.remove('is-up');
        panel.removeAttribute('data-up');
        var pr = panel.getBoundingClientRect();
        var tr = trigger.getBoundingClientRect();
        if (pr.bottom > window.innerHeight - 8 && tr.top > pr.height + 12) { panel.classList.add('is-up'); panel.setAttribute('data-up', '1'); }
      }
    }
    trigger.addEventListener('click', function (ev) {
      ev.preventDefault();
      ev.stopPropagation();
      setOpen(panel.hidden);
    });
    var prev = root.querySelector('[data-dtp-prev]');
    if (prev) prev.addEventListener('click', function (ev) { ev.preventDefault(); view.setMonth(view.getMonth() - 1); render(); });
    var next = root.querySelector('[data-dtp-next]');
    if (next) next.addEventListener('click', function (ev) { ev.preventDefault(); view.setMonth(view.getMonth() + 1); render(); });
    if (timeInput) {
      timeInput.addEventListener('input', function () {
        var m = /^(\d{2}):(\d{2})/.exec(timeInput.value || '');
        if (!m) return;
        timeH = parseInt(m[1], 10) || 0;
        timeM = parseInt(m[2], 10) || 0;
        if (selected) { selected.hh = timeH; selected.mm = timeM; sync(false); }
      });
      timeInput.addEventListener('change', function () {
        var m = /^(\d{2}):(\d{2})/.exec(timeInput.value || '');
        if (!m) return;
        timeH = parseInt(m[1], 10) || 0;
        timeM = parseInt(m[2], 10) || 0;
        if (selected) { selected.hh = timeH; selected.mm = timeM; sync(true); }
      });
    }
    var clear = root.querySelector('[data-dtp-clear]');
    if (clear) clear.addEventListener('click', function (ev) { ev.preventDefault(); selected = null; render(); sync(true); setOpen(false); });
    var todayBtn = root.querySelector('[data-dtp-today]');
    if (todayBtn) todayBtn.addEventListener('click', function (ev) {
      ev.preventDefault();
      var t = new Date();
      selected = { y: t.getFullYear(), m: t.getMonth() + 1, d: t.getDate(), hh: t.getHours(), mm: t.getMinutes() };
      timeH = selected.hh; timeM = selected.mm;
      view = new Date(selected.y, selected.m - 1, 1);
      render(); sync(true); setOpen(false);
    });
    document.addEventListener('click', function (ev) {
      if (!root.contains(ev.target) && !panel.hidden) setOpen(false);
    });
    document.addEventListener('keydown', function (ev) {
      if (ev.key === 'Escape' && !panel.hidden) { setOpen(false); trigger.focus(); }
    });
    render();
    sync(false);
    root.setAttribute('data-state', panel.hidden ? 'closed' : 'open');
  }

