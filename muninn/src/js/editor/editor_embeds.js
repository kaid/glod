  // -------------------------------------------------------------------------
  // Extension content blocks (video embeds) in the rich editor
  // -------------------------------------------------------------------------
  var extensionBlockDefs = {};

  function parseVideoEmbedPreview(raw) {
    var v = String(raw || '').trim();
    if (!v) return null;
    if (v.indexOf('//') === 0) v = 'https:' + v;
    if (!/^https?:\/\//i.test(v)) {
      if (v.indexOf('.') > 0) v = 'https://' + v;
      else return null;
    }
    var u;
    try { u = new URL(v); } catch (e) { return null; }
    var host = u.hostname.toLowerCase().replace(/^www\./, '');
    var path = u.pathname || '/';
    var last = function (p) { var parts = String(p || '').replace(/\/+$/, '').split('/'); var s = parts[parts.length - 1] || ''; return s.replace(/\.[a-z0-9]+$/i, ''); };
    if ((host === 'player.bilibili.com' && path.indexOf('player.html') >= 0) ||
        ((host === 'bilibili.com' || host === 'm.bilibili.com') && /^\/video\/(BV|bv|av|AV)/.test(path))) {
      var src = '';
      if (host === 'player.bilibili.com') {
        if (!u.search) return null;
        src = 'https://player.bilibili.com/player.html' + u.search;
      } else if (/^\/video\/(BV|bv)/.test(path)) {
        var bv = last(path);
        if (bv.length < 10) return null;
        src = 'https://player.bilibili.com/player.html?bvid=' + encodeURIComponent(bv) + '&page=' + encodeURIComponent(u.searchParams.get('p') || '1') + '&high_quality=1&danmaku=0';
      } else {
        var av = last(path).replace(/^av/i, '');
        if (!/^\d+$/.test(av)) return null;
        src = 'https://player.bilibili.com/player.html?aid=' + av + '&page=' + encodeURIComponent(u.searchParams.get('p') || '1') + '&high_quality=1&danmaku=0';
      }
      return { provider: 'bilibili', label: '哔哩哔哩', src: src, music: false };
    }
    if (host === 'ixigua.com' || host === 'm.ixigua.com') {
      var xid = last(path);
      if (xid.length < 6) return null;
      return { provider: 'xigua', label: '西瓜视频', src: 'https://www.ixigua.com/iframe/' + encodeURIComponent(xid) + '?autoplay=0', music: false };
    }
    if (host === 'v.qq.com') {
      var vid = u.searchParams.get('vid') || '';
      if (!vid && path.indexOf('/x/page/') >= 0) vid = last(path);
      if (!vid && path.indexOf('/page/') >= 0) vid = last(path);
      if (vid.length < 6) return null;
      return { provider: 'tencent', label: '腾讯视频', src: 'https://v.qq.com/txp/iframe/player.html?vid=' + encodeURIComponent(vid), music: false };
    }
    if (host === 'player.youku.com' && path.indexOf('/embed/') === 0) {
      var yid = last(path);
      if (yid.length < 6) return null;
      return { provider: 'youku', label: '优酷', src: 'https://player.youku.com/embed/' + encodeURIComponent(yid), music: false };
    }
    if (host === 'youku.com' || host === 'm.youku.com') {
      var yi = path.indexOf('id_');
      if (yi >= 0) {
        var yid2 = path.slice(yi + 3).split('.')[0];
        if (yid2.length >= 6) return { provider: 'youku', label: '优酷', src: 'https://player.youku.com/embed/' + encodeURIComponent(yid2), music: false };
      }
    }
    if (host === 'tudou.com' || host === 'm.tudou.com') {
      var code = u.searchParams.get('code') || '';
      if (!code && path.indexOf('/programs/view/') >= 0) code = last(path);
      if (code.length < 4) return null;
      return { provider: 'tudou', label: '土豆', src: 'https://www.tudou.com/programs/view/html5embed.action?code=' + encodeURIComponent(code), music: false };
    }
    if (host === 'music.163.com') {
      if (path.indexOf('outchain/player') >= 0) {
        if (!u.search) return null;
        return { provider: 'netease_music', label: '网易云音乐', src: 'https://music.163.com/outchain/player' + u.search, music: true };
      }
      var nid = u.searchParams.get('id') || '';
      if (nid.length >= 2) return { provider: 'netease_music', label: '网易云音乐', src: 'https://music.163.com/outchain/player?type=2&id=' + encodeURIComponent(nid) + '&auto=0&height=66', music: true };
    }
    if (host === 'w.soundcloud.com' && path.indexOf('player') >= 0) {
      if (!u.search) return null;
      return { provider: 'soundcloud', label: 'SoundCloud', src: 'https://w.soundcloud.com/player/' + u.search, music: true };
    }
    if (host === 'soundcloud.com' || host === 'm.soundcloud.com') {
      if (path.length > 1) return { provider: 'soundcloud', label: 'SoundCloud', src: 'https://w.soundcloud.com/player/?url=' + encodeURIComponent('https://soundcloud.com' + path), music: true };
    }
    if (host === 'youtube.com' || host === 'm.youtube.com' || host === 'youtube-nocookie.com' || host === 'youtu.be') {
      var ytid = host === 'youtu.be' ? last(path) : (u.searchParams.get('v') || ((path.indexOf('/embed/') === 0 || path.indexOf('/shorts/') === 0) ? last(path) : ''));
      if (ytid.length >= 6) return { provider: 'youtube', label: 'YouTube', src: 'https://www.youtube.com/embed/' + encodeURIComponent(ytid), music: false };
    }
    if (host === 'player.vimeo.com' && path.indexOf('/video/') === 0) {
      var vid3 = last(path);
      if (vid3.length >= 3) return { provider: 'vimeo', label: 'Vimeo', src: 'https://player.vimeo.com/video/' + encodeURIComponent(vid3), music: false };
    }
    if (host === 'vimeo.com') {
      var vid4 = last(path);
      if (vid4.length >= 3) return { provider: 'vimeo', label: 'Vimeo', src: 'https://player.vimeo.com/video/' + encodeURIComponent(vid4), music: false };
    }
    return null;
  }

  function decorateExtensionBlock(el, b) {
    if (!el || !b || !extensionBlockDefs[b.block_type]) return false;
    var def = extensionBlockDefs[b.block_type];
    el.__extensionBlock = JSON.parse(JSON.stringify(b));
    var data = el.__extensionBlock.data || {};
    el.innerHTML = '';
    el.className = 'editor-extension-block editor-embed-block' + (b.read_only ? ' is-readonly' : '');
    el.setAttribute('contenteditable', 'false');
    el.setAttribute('data-content-extension-type', b.block_type);
    var bar = document.createElement('div');
    bar.className = 'editor-embed-bar';
    var label = document.createElement('strong');
    label.className = 'editor-embed-label';
    label.textContent = def.label || b.block_type;
    bar.appendChild(label);
    var meta = document.createElement('span');
    meta.className = 'editor-embed-meta';
    bar.appendChild(meta);
    var edit = document.createElement('button');
    edit.type = 'button';
    edit.className = 'editor-embed-btn';
    edit.setAttribute('data-embed-edit', '1');
    edit.textContent = el.getAttribute('data-label-edit') || '编辑链接';
    bar.appendChild(edit);
    var rm = document.createElement('button');
    rm.type = 'button';
    rm.className = 'editor-embed-btn editor-embed-remove';
    rm.setAttribute('data-embed-remove', '1');
    rm.textContent = el.getAttribute('data-label-remove') || '移除';
    bar.appendChild(rm);
    el.appendChild(bar);
    var preview = parseVideoEmbedPreview(data.url || '');
    var box = document.createElement('div');
    box.className = 'editor-embed-preview' + (preview && preview.music ? ' is-music' : '');
    if (preview) {
      meta.textContent = preview.label;
      var frame = document.createElement('iframe');
      frame.src = preview.src;
      frame.title = data.title || preview.label;
      frame.loading = 'lazy';
      frame.setAttribute('allowfullscreen', '');
      box.appendChild(frame);
    } else {
      meta.textContent = '';
      box.textContent = data.url ? ('无法识别的视频链接：' + data.url) : '尚未设置视频链接';
      box.classList.add('is-invalid');
    }
    el.appendChild(box);
    if (!el.__embedActionsBound) {
      el.__embedActionsBound = true;
      el.addEventListener('click', function (ev) {
        var t = ev.target;
        if (!t || !t.closest) return;
        if (t.closest('[data-embed-edit]')) {
          ev.preventDefault();
          var cur = el.__extensionBlock || b;
          var old = (cur.data && cur.data.url) || '';
          var next = window.prompt('请输入视频页面链接（哔哩哔哩、西瓜视频、腾讯视频、优酷、网易云音乐等）：', old || 'https://');
          if (next === null) return;
          next = String(next).trim();
          if (!next) return;
          cur.data = cur.data || {};
          cur.data.url = next;
          decorateExtensionBlock(el, cur);
          var form = el.closest('form[data-editor-form]');
          if (form) {
            if (typeof syncSource === 'function') syncSource(form);
            if (typeof setStatus === 'function') setStatus(form, 'Unsaved changes');
            if (typeof pushHistory === 'function') pushHistory(form);
            if (typeof scheduleAutosave === 'function') scheduleAutosave(form);
          }
          return;
        }
        if (t.closest('[data-embed-remove]')) {
          ev.preventDefault();
          var pform = el.closest('form[data-editor-form]');
          var content = pform ? pform.querySelector('[data-editor-content]') : null;
          var parent = el.parentNode;
          if (parent) parent.removeChild(el);
          if (content) {
            if (!content.firstElementChild) content.innerHTML = '<p><br></p>';
            if (typeof placeCaret === 'function') placeCaret(content.lastElementChild, 0);
          }
          if (pform) {
            if (typeof syncSource === 'function') syncSource(pform);
            if (typeof setStatus === 'function') setStatus(pform, 'Unsaved changes');
            if (typeof pushHistory === 'function') pushHistory(pform);
            if (typeof scheduleAutosave === 'function') scheduleAutosave(pform);
          }
        }
      });
    }
    return true;
  }

  function insertExtensionBlock(form, blockType) {
    var def = extensionBlockDefs[blockType];
    if (!def) return;
    var data = {};
    var fields = def.fields || [];
    for (var i = 0; i < fields.length; i++) {
      var f = fields[i];
      var promptText = f.label || f.name;
      if (blockType === 'exound.video_embed') promptText = '请输入视频页面链接（哔哩哔哩、西瓜视频、腾讯视频、优酷、网易云音乐等）：';
      var val = window.prompt(promptText, f.name === 'url' ? 'https://' : '');
      if (val === null) return;
      val = String(val).trim();
      if (f.required && !val) return;
      if (val) data[f.name] = val;
    }
    var content = form.querySelector('[data-editor-content]');
    if (!content) return;
    var block = getCurrentBlock(content);
    var doc = {
      id: (typeof makeBlockId === 'function' ? makeBlockId() : 'b' + Date.now().toString(16)),
      type: 'extension',
      block_type: blockType,
      data: data
    };
    var el = document.createElement('div');
    el.className = 'editor-extension-block editor-embed-block';
    el.setAttribute('contenteditable', 'false');
    el.setAttribute('data-content-extension-type', blockType);
    el.setAttribute('data-content-block-id', doc.id);
    el.setAttribute('data-label-edit', def.label ? '编辑链接' : 'Edit link');
    decorateExtensionBlock(el, doc);
    if (block && block.parentNode === content) {
      content.insertBefore(el, block.nextSibling);
    } else {
      content.appendChild(el);
    }
    var after = document.createElement('p');
    after.innerHTML = '<br>';
    content.insertBefore(after, el.nextSibling);
    placeCaret(after, 0);
    if (typeof syncSource === 'function') syncSource(form);
    if (typeof setStatus === 'function') setStatus(form, 'Unsaved changes');
    if (typeof pushHistory === 'function') pushHistory(form);
    if (typeof scheduleAutosave === 'function') scheduleAutosave(form);
  }

  function initEditorEmbeds() {
    fetch('/api/content-blocks', { credentials: 'same-origin' })
      .then(function (r) { return r.json(); })
      .then(function (data) {
        if (!data || !data.ok) return;
        (data.blocks || []).forEach(function (def) {
          extensionBlockDefs[def.id] = def;
          document.querySelectorAll('[data-slash-menu]').forEach(function (menu) {
            if (menu.querySelector('[data-slash="ext:' + def.id + '"]')) return;
            var btn = document.createElement('button');
            btn.className = 'slash-item';
            btn.type = 'button';
            btn.setAttribute('data-slash', 'ext:' + def.id);
            btn.textContent = def.label || def.id;
            menu.appendChild(btn);
          });
        });
        document.querySelectorAll('[data-content-extension-type]').forEach(function (el) {
          var b = el.__extensionBlock;
          if (!b) return;
          if (!extensionBlockDefs[b.block_type] && !b.read_only) {
            b = { id: el.getAttribute('data-content-block-id') || '', type: 'extension', block_type: el.getAttribute('data-content-extension-type') || '', data: {} };
          }
          var def = extensionBlockDefs[b.block_type];
          if (def) {
            el.setAttribute('data-label-edit', '编辑链接');
            decorateExtensionBlock(el, b);
          }
        });
      }).catch(function () {});
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', initEditorEmbeds);
  else initEditorEmbeds();
