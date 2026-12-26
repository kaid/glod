  var ALLOWED_TAGS = new Set(['p', 'br', 'h2', 'h3', 'blockquote', 'pre', 'code', 'ul', 'ol', 'li', 'strong', 'b', 'em', 'i', 'a', 'hr', 'figure', 'figcaption', 'img']);

  function escapeHtml(s) {
    return String(s).replace(/[&<>"']/g, function (c) {
      return ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c];
    });
  }

  function safeUrl(url) {
    var u = String(url || '').trim();
    return /^(https?:\/\/|mailto:|\/|#)/i.test(u);
  }

  function sanitizeHtml(html) {
    var tpl = document.createElement('template');
    tpl.innerHTML = String(html || '');
    var out = document.createElement('div');

    function cleanChildren(node, target) {
      var child = node.firstChild;
      while (child) {
        var next = child.nextSibling;
        cleanNode(child, target);
        child = next;
      }
    }

    function isBlockTag(tag) {
      return tag === 'p' || tag === 'h2' || tag === 'h3' || tag === 'blockquote' || tag === 'pre' || tag === 'ul' || tag === 'ol' || tag === 'hr' || tag === 'figure';
    }

    function safeImageUrl(url) {
      return /^(\/uploads\/|https?:\/\/)/i.test(String(url || '').trim());
    }

    function appendClean(target, node, tag) {
      if (isBlockTag(tag) && target.nodeType === 1 && target.tagName === 'P' && target.parentNode) {
        target.parentNode.appendChild(node);
        return;
      }
      target.appendChild(node);
    }

    function cleanNode(node, target) {
      if (node.nodeType === 3) {
        target.appendChild(document.createTextNode(node.nodeValue || ''));
        return;
      }
      if (node.nodeType !== 1) return;
      var tag = node.tagName.toLowerCase();
      if (tag === 'b') tag = 'strong';
      if (tag === 'i') tag = 'em';
      if (tag === 'div' || tag === 'section' || tag === 'article') {
        var p = document.createElement('p');
        cleanChildren(node, p);
        appendClean(target, p, 'p');
        return;
      }
      if (!ALLOWED_TAGS.has(tag)) {
        cleanChildren(node, target);
        return;
      }
      if (tag === 'img') {
        var src = node.getAttribute('src') || '';
        if (!safeImageUrl(src)) return;
        var img = document.createElement('img');
        img.setAttribute('src', src.trim());
        img.setAttribute('alt', node.getAttribute('alt') || '');
        appendClean(target, img, 'img');
        return;
      }
      if (tag === 'br' || tag === 'hr') {
        appendClean(target, document.createElement(tag), tag);
        return;
      }
      var el = document.createElement(tag);
      if (tag === 'a') {
        var href = node.getAttribute('href') || '';
        if (safeUrl(href)) {
          el.setAttribute('href', href.trim());
          el.setAttribute('target', '_blank');
          el.setAttribute('rel', 'noopener noreferrer');
        }
      }
      cleanChildren(node, el);
      appendClean(target, el, tag);
    }

    cleanChildren(tpl.content, out);
    return out.innerHTML;
  }

  function makeBlockId() {
    var hex = '';
    try {
      if (window.crypto && window.crypto.getRandomValues) {
        var arr = new Uint8Array(6);
        window.crypto.getRandomValues(arr);
        for (var i = 0; i < arr.length; i++) hex += ('0' + arr[i].toString(16)).slice(-2);
      }
    } catch (e) {}
    if (!hex) hex = Math.floor(Math.random() * 0xffffffff).toString(16) + Date.now().toString(16);
    return 'b' + hex;
  }

  function ensureBlockId(el) {
    var id = el.getAttribute ? (el.getAttribute('data-content-block-id') || '') : '';
    if (!/^[A-Za-z0-9_.-]{1,64}$/.test(id)) {
      id = makeBlockId();
      if (el.setAttribute) el.setAttribute('data-content-block-id', id);
    }
    return id;
  }

  function safeBlockImageUrl(url) {
    return /^(\/uploads\/|https?:\/\/)/i.test(String(url || '').trim());
  }

  function serializeContentBlock(el) {
    var tag = el.tagName ? el.tagName.toLowerCase() : '';
    // Extension content block: keep the original canonical block untouched.
    if (el.hasAttribute && el.hasAttribute('data-content-extension-type')) {
      if (el.__extensionBlock) return JSON.parse(JSON.stringify(el.__extensionBlock));
      return { id: ensureBlockId(el), type: 'extension', block_type: el.getAttribute('data-content-extension-type') || '', data: {} };
    }
    // Extension content module placeholder: preserve the module reference.
    if (el.hasAttribute && (el.hasAttribute('data-content-module-id') || el.hasAttribute('data-content-module-type'))) {
      var moduleId = el.getAttribute('data-content-module-id') || '';
      var moduleType = el.getAttribute('data-content-module-type') || '';
      if (!moduleId && !moduleType) return null;
      return { id: ensureBlockId(el), type: 'module', module_id: moduleId, module_type: moduleType };
    }
    if (tag === 'hr') return { id: ensureBlockId(el), type: 'divider' };
    if (tag === 'figure' || tag === 'img') {
      var img = tag === 'img' ? el : el.querySelector('img');
      if (!img) return null;
      var src = String(img.getAttribute('src') || '').trim();
      if (!safeBlockImageUrl(src)) return null;
      var alt = img.getAttribute('alt') || '';
      var caption = '';
      var cap = tag === 'figure' ? el.querySelector('figcaption') : null;
      if (cap) caption = sanitizeHtml(cap.innerHTML || '');
      return { id: ensureBlockId(el), type: 'image', src: src, alt: alt, caption: caption };
    }
    if (tag === 'ul' || tag === 'ol') {
      var items = [];
      Array.prototype.forEach.call(el.children || [], function (li) {
        if (li.tagName && li.tagName.toLowerCase() === 'li') {
          var item = sanitizeHtml(li.innerHTML || '').trim();
          if (item && item !== '<br>') items.push(item);
        }
      });
      if (!items.length) return null;
      return { id: ensureBlockId(el), type: 'list', ordered: tag === 'ol', items: items };
    }
    if (tag === 'blockquote' || tag === 'pre') {
      var inner = sanitizeHtml(el.innerHTML || '');
      if (!inner.trim()) return null;
      return { id: ensureBlockId(el), type: tag === 'blockquote' ? 'quote' : 'code', html: inner };
    }
    if (tag === 'h2' || tag === 'h3') {
      var hhtml = sanitizeHtml(el.innerHTML || '');
      if (!hhtml.trim()) return null;
      return { id: ensureBlockId(el), type: 'heading', level: tag === 'h2' ? 2 : 3, html: hhtml };
    }
    // p / div / unknown block fallback
    var phtml = sanitizeHtml(el.innerHTML || '');
    var textOnly = String(el.textContent || '').replace(/\u200b/g, '').trim();
    if (!phtml.trim() || (!textOnly && !/<(hr|img|br)/i.test(phtml))) return null;
    if (phtml === '<br>') return null;
    return { id: ensureBlockId(el), type: 'paragraph', html: phtml };
  }

  // Serialize the contenteditable DOM directly into the canonical content model.
  // This is the editor's source of truth on autosave/submit; body HTML is only
  // a derived compatibility cache generated by the server.
  function serializeContent(content) {
    if (content && content.getAttribute && content.getAttribute('data-content-locked') === '1' && content.__lockedDoc) {
      return JSON.parse(JSON.stringify(content.__lockedDoc));
    }
    var blocks = [];
    var inline = '';
    function flushInline() {
      if (!inline) return;
      var html = sanitizeHtml(inline).trim();
      inline = '';
      if (!html || html === '<br>') return;
      blocks.push({ id: makeBlockId(), type: 'paragraph', html: html });
    }
    var child = content.firstChild;
    while (child) {
      var next = child.nextSibling;
      if (child.nodeType === 3) {
        if (String(child.nodeValue || '').trim()) inline += escapeHtml(child.nodeValue);
        child = next;
        continue;
      }
      if (child.nodeType !== 1) { child = next; continue; }
      var tag = child.tagName ? child.tagName.toLowerCase() : '';
      var isBlock = isBlockElement(child, tag);
      if (!isBlock) {
        inline += child.outerHTML || '';
        child = next;
        continue;
      }
      flushInline();
      var block = serializeContentBlock(child);
      if (block) blocks.push(block);
      child = next;
    }
    flushInline();
    return { version: 1, blocks: blocks };
  }

  function isBlockElement(el, tag) {
    if (el.hasAttribute && (el.hasAttribute('data-content-module-id') || el.hasAttribute('data-content-module-type'))) return true;
    return tag === 'p' || tag === 'h2' || tag === 'h3' || tag === 'blockquote' || tag === 'pre' || tag === 'ul' || tag === 'ol' || tag === 'hr' || tag === 'figure' || tag === 'img' || tag === 'div';
  }

  function renderContentDocument(content, doc, previewHtml) {
    var blocks = doc && Array.isArray(doc.blocks) ? doc.blocks : [];
    var locked = !!(doc && doc.locked === true);
    try { delete content.__extensionBlocks; } catch (e) { content.__extensionBlocks = null; }
    if (locked) {
      content.setAttribute('data-content-locked', '1');
      content.setAttribute('contenteditable', 'false');
      content.classList.add('is-readonly');
      content.__lockedDoc = doc;
    } else {
      content.removeAttribute('data-content-locked');
      content.setAttribute('contenteditable', 'true');
      content.classList.remove('is-readonly');
      try { delete content.__lockedDoc; } catch (e) { content.__lockedDoc = null; }
    }
    var frag = document.createDocumentFragment();
    if (locked) {
      var banner = document.createElement('div');
      banner.className = 'editor-readonly-banner';
      banner.setAttribute('contenteditable', 'false');
      banner.setAttribute('data-editor-readonly-banner', '1');
      banner.textContent = 'This content is locked and read-only and cannot be edited here.';
      frag.appendChild(banner);
      if (previewHtml && String(previewHtml).trim()) {
        var preview = document.createElement('div');
        preview.className = 'editor-locked-preview';
        preview.setAttribute('contenteditable', 'false');
        preview.setAttribute('data-editor-locked-preview-view', '1');
        preview.innerHTML = previewHtml;
        frag.appendChild(preview);
        content.innerHTML = '';
        content.appendChild(frag);
        return;
      }
    }
    blocks.forEach(function (b) {
      if (!b || typeof b !== 'object') return;
      var el = null;
      if (b.type === 'paragraph') {
        el = document.createElement('p');
        el.innerHTML = sanitizeHtml(b.html || '') || '<br>';
      } else if (b.type === 'heading') {
        el = document.createElement(b.level === 3 ? 'h3' : 'h2');
        el.innerHTML = sanitizeHtml(b.html || '');
      } else if (b.type === 'quote') {
        el = document.createElement('blockquote');
        el.innerHTML = sanitizeHtml(b.html || '');
      } else if (b.type === 'code') {
        el = document.createElement('pre');
        el.innerHTML = sanitizeHtml(b.html || '');
      } else if (b.type === 'list') {
        el = document.createElement(b.ordered ? 'ol' : 'ul');
        (Array.isArray(b.items) ? b.items : []).forEach(function (item) {
          var li = document.createElement('li');
          li.innerHTML = sanitizeHtml(item || '') || '<br>';
          el.appendChild(li);
        });
      } else if (b.type === 'image') {
        var src = String(b.src || '').trim();
        if (!safeBlockImageUrl(src)) return;
        el = document.createElement('figure');
        var img = document.createElement('img');
        img.setAttribute('src', src);
        img.setAttribute('alt', b.alt || '');
        el.appendChild(img);
        var cap = document.createElement('figcaption');
        cap.innerHTML = sanitizeHtml(b.caption || '');
        el.appendChild(cap);
      } else if (b.type === 'divider') {
        el = document.createElement('hr');
      } else if (b.type === 'module') {
        el = document.createElement('div');
        el.className = 'editor-module-block';
        el.setAttribute('contenteditable', 'false');
        el.setAttribute('data-content-module-id', b.module_id || '');
        el.setAttribute('data-content-module-type', b.module_type || '');
        el.textContent = 'Module: ' + (b.module_type || b.module_id || '');
        el.setAttribute('title', 'Extension module block');
      } else if (b.type === 'extension') {
        el = document.createElement('div');
        el.className = 'editor-extension-block' + (b.read_only ? ' is-readonly' : '');
        el.setAttribute('contenteditable', 'false');
        el.setAttribute('data-content-extension-type', b.block_type || '');
        el.textContent = 'Extension content: ' + (b.block_type || '');
        el.setAttribute('title', 'Extension content block');
        el.__extensionBlock = JSON.parse(JSON.stringify(b));
        if (typeof decorateExtensionBlock === 'function') decorateExtensionBlock(el, b);
      }
      if (!el) return;
      if (b.id) el.setAttribute('data-content-block-id', String(b.id));
      frag.appendChild(el);
    });
    content.innerHTML = '';
    content.appendChild(frag);
    if (!content.firstElementChild) content.innerHTML = '<p><br></p>';
  }

  function countWords(text) {
    var words = 0, inWord = false;
    for (var i = 0; i < text.length; i++) {
      var sp = /\s/.test(text[i]);
      if (!sp && !inWord) { words++; inWord = true; }
      else if (sp) inWord = false;
    }
    return words;
  }

  function updateMeta(form) {
    var content = form.querySelector('[data-editor-content]');
    var meta = form.querySelector('[data-word-count]');
    if (!content || !meta) return;
    var text = content.innerText || content.textContent || '';
    var words = countWords(text);
    var mins = Math.max(1, Math.ceil(words / 200));
    meta.textContent = words + ' words · ' + mins + ' min read';
  }

  function isEditorEmpty(content) {
    var text = (content.innerText || content.textContent || '').replace(/\u200b/g, '').trim();
    return text.length === 0 && !content.querySelector('hr, ul li, ol li, [data-content-module-id], [data-content-module-type], [data-content-extension-type], img');
  }

  function syncSource(form) {
    var source = form.querySelector('[data-editor-source]');
    var content = form.querySelector('[data-editor-content]');
    var contentJsonField = form.querySelector('[data-editor-content-json]');
    if (!source || !content) return;
    if (content.getAttribute('data-content-locked') === '1') {
      source.value = sanitizeHtml(content.innerHTML);
      if (contentJsonField) contentJsonField.value = JSON.stringify(serializeContent(content));
      updateMeta(form);
      return;
    }
    if (isEditorEmpty(content)) {
      source.value = '';
      if (contentJsonField) contentJsonField.value = JSON.stringify({ version: 1, blocks: [] });
    } else {
      source.value = sanitizeHtml(content.innerHTML);
      if (contentJsonField) contentJsonField.value = JSON.stringify(serializeContent(content));
    }
    updateMeta(form);
  }

  function setStatus(form, text) {
    var status = form.querySelector('[data-save-status]');
    if (status) status.textContent = text;
  }

  function placeCaret(node, offset) {
    var sel = window.getSelection && window.getSelection();
    if (!sel) return;
    var range = document.createRange();
    if (node.nodeType === 3) {
      range.setStart(node, Math.min(offset, node.nodeValue.length));
    } else if (node.childNodes.length > 0) {
      var target = node.childNodes[0];
      if (target.nodeType === 3) range.setStart(target, Math.min(offset, target.nodeValue.length));
      else range.setStart(node, 0);
    } else {
      range.selectNodeContents(node);
      range.collapse(true);
    }
    range.collapse(true);
    sel.removeAllRanges();
    sel.addRange(range);
  }

  function getCurrentBlock(content) {
    var sel = window.getSelection && window.getSelection();
    if (!sel || sel.rangeCount === 0) return null;
    var node = sel.anchorNode;
    if (!node) return null;
    if (node === content) {
      var i = sel.anchorOffset;
      return content.children[i] || content.firstElementChild;
    }
    while (node && node !== content) {
      if (node.nodeType === 1 && node.tagName === 'LI') return node;
      if (node.parentNode === content) return node.nodeType === 1 ? node : content.firstElementChild;
      node = node.parentNode;
    }
    return content.firstElementChild;
  }

  function placeCaretAtEnd(node) {
    var sel = window.getSelection && window.getSelection();
    if (!sel) return;
    var range = document.createRange();
    range.selectNodeContents(node);
    range.collapse(false);
    sel.removeAllRanges();
    sel.addRange(range);
  }

  function findAncestorWithin(node, content, tags) {
    var n = node;
    while (n && n !== content) {
      if (n.nodeType === 1 && tags.indexOf(n.tagName) >= 0) return n;
      n = n.parentNode;
    }
    return null;
  }

  function unwrapNode(el) {
    var parent = el && el.parentNode;
    if (!parent) return null;
    while (el.firstChild) parent.insertBefore(el.firstChild, el);
    parent.removeChild(el);
    if (parent.normalize) parent.normalize();
    return parent;
  }

