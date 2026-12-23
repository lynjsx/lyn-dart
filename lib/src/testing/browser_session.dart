/// Headless Browser E2E Test Runner (`BrowserSession`) executing compiled `.lynd` HTML +
/// real `runtime/dist/*.js` bundles inside a Node.js DOM runtime (for click, input, DnD,
/// RPC, live(), call(), RBAC permissions, and zero-console-error assertions).
library;

import 'dart:convert';
import 'dart:io';
import '../runtime/browser_runtime.dart';

class BrowserEvalResult {
  final bool ok;
  final Map<String, dynamic> data;
  final List<String> consoleErrors;
  final String stdoutText;
  final String stderrText;

  const BrowserEvalResult({
    required this.ok,
    required this.data,
    required this.consoleErrors,
    this.stdoutText = '',
    this.stderrText = '',
  });
}

class BrowserSession {
  /// The folder of the browser scripts. By default those of the package.
  final String runtimeDistDir;

  BrowserSession({String? runtimeDistDir})
      : runtimeDistDir = runtimeDistDir ??
            BrowserRuntime.resolveDistDir() ??
            (throw StateError('The folder runtime/dist of lyn-dart was not found: set LYN_DART_HOME to your copy of lyn-dart'));

  /// Runs [scriptBody] against a hydrated HTML document using Node.js + fake DOM shim,
  /// verifying zero `lyn:error` / `console.error` events.
  Future<BrowserEvalResult> runScript({
    required String html,
    required String scriptBody,
    String url = 'http://127.0.0.1:8080/',
  }) async =>
      (await runPages(htmls: [html], scriptBody: scriptBody, url: url)).single;

  /// The same for several documents, each in a window of its own.
  Future<List<BrowserEvalResult>> runPages({
    required List<String> htmls,
    required String scriptBody,
    String url = 'http://127.0.0.1:8080/',
  }) async {
    final tmpDir = Directory.systemTemp.createTempSync('lyn_dart_browser_');
    try {
      final scriptFile = File('${tmpDir.path}/run.mjs');
      final htmlFile = File('${tmpDir.path}/pages.json');
      htmlFile.writeAsStringSync(jsonEncode(htmls), flush: true);

      final runner = '''
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import vm from 'node:vm';

const distDir = ${jsonEncode(runtimeDistDir)};
const htmls = JSON.parse(readFileSync(${jsonEncode(htmlFile.path)}, 'utf8'));

/** As in a browser: a textarea shows its text until its value is set (also to the same), and from then on that one. */
function textareaValue(el) {
  let value = '';
  el.dirty = false;
  Object.defineProperty(el, 'value', {
    get: () => (el.dirty ? value : el.textContent),
    set: (v) => { el.dirty = true; value = String(v).replace(/\\r\\n?/g, '\\n'); },
  });
  Object.defineProperty(el, 'defaultValue', { get: () => el.textContent, set: (v) => { el.textContent = v; } });
}

/**
 * As in a browser: an input shows its value attribute, and is checked when it has that attribute, until its value or
 * checked is set. (What a type makes of a value, as a number or a date, is left out.)
 */
function inputState(el) {
  let value = '';
  let checked = false;
  el.dirty = false;
  el.dirtyChecked = false;
  const attribute = (name) => ({ get: () => el.getAttribute(name) || '', set: (v) => { el.setAttribute(name, v); } });
  Object.defineProperty(el, 'type', { get: () => (el.getAttribute('type') || 'text').toLowerCase(), set: (v) => { el.setAttribute('type', v); } });
  Object.defineProperty(el, 'name', attribute('name'));
  Object.defineProperty(el, 'defaultValue', attribute('value'));
  Object.defineProperty(el, 'defaultChecked', {
    get: () => el.hasAttribute('checked'),
    set: (v) => { if (v) el.setAttribute('checked', ''); else el.removeAttribute('checked'); },
  });
  const hasChoice = () => el.type === 'checkbox' || el.type === 'radio';
  Object.defineProperty(el, 'value', {
    configurable: true, // for tests of a chosen file
    get: () => (hasChoice() ? el.getAttribute('value') ?? 'on' : el.dirty ? value : el.defaultValue),
    set: (v) => {
      if (hasChoice() || el.type === 'hidden') {
        el.setAttribute('value', v);
        return;
      }
      el.dirty = true;
      value = String(v).replace(/[\\r\\n]/g, '');
    },
  });
  Object.defineProperty(el, 'checked', {
    get: () => (el.dirtyChecked ? checked : el.defaultChecked),
    set: (v) => {
      el.dirtyChecked = true;
      checked = !!v;
      if (checked && el.type === 'radio' && el.name !== '') uncheckOthers(el);
    },
  });
}

/** Of radio buttons with the same name in a form (or outside one), only one is checked. */
function uncheckOthers(el) {
  let root = el;
  while (root.parentNode && root.tagName !== 'FORM') root = root.parentNode;
  for (const n of root.querySelectorAll('input')) {
    if (n !== el && n.type === 'radio' && n.name === el.name && n.checked) n.checked = false;
  }
}

// Minimal faithful DOM shim supporting lyn.js, blocks.js, context.js, server.js, call.js, live.js
class FakeNode {
  static ELEMENT_NODE = 1;
  static TEXT_NODE = 3;
  static COMMENT_NODE = 8;
  constructor(nodeType, tagName, text) {
    this.nodeType = nodeType;
    this.tagName = tagName ? tagName.toUpperCase() : null;
    this.nodeName = this.tagName || (nodeType === 3 ? '#text' : '#comment');
    this.nodeValue = text ?? null;
    this.parentNode = null;
    this.childNodes = [];
    this.attributes = [];
    this._attrs = Object.create(null);
    this._listeners = Object.create(null);
    this.style = {};
    if (this.tagName === 'TEXTAREA') textareaValue(this);
    else if (this.tagName === 'INPUT') inputState(this);
    else {
      this.value = '';
      this.checked = false;
    }
    this.disabled = false;
    this.isConnected = true;
    this.namespaceURI = 'http://www.w3.org/1999/xhtml';
  }
  get parentElement() { return this.parentNode && this.parentNode.nodeType === 1 ? this.parentNode : null; }
  get firstChild() { return this.childNodes[0] || null; }
  get lastChild() { return this.childNodes[this.childNodes.length - 1] || null; }
  get nextSibling() {
    if (!this.parentNode) return null;
    const i = this.parentNode.childNodes.indexOf(this);
    return i >= 0 && i + 1 < this.parentNode.childNodes.length ? this.parentNode.childNodes[i + 1] : null;
  }
  get children() { return this.childNodes.filter(n => n.nodeType === 1); }
  get className() { return this._attrs['class'] || ''; }
  set className(v) { this.setAttribute('class', v); }
  get textContent() {
    if (this.nodeType === 3 || this.nodeType === 8) return this.nodeValue || '';
    return this.childNodes.filter(c => c.nodeType !== 8).map(c => c.textContent).join('');
  }
  set textContent(v) {
    this.childNodes = [];
    if (v !== '' && v != null) this.appendChild(new FakeNode(3, null, String(v)));
  }
  get innerHTML() { return this.textContent; }
  set innerHTML(v) { this._rawHtml = String(v); this.childNodes = []; }
  setAttribute(k, v) {
    const val = String(v);
    this._attrs[k] = val;
    if (this.tagName !== 'INPUT' && this.tagName !== 'TEXTAREA') { // (see inputState and textareaValue)
      if (k === 'value') this.value = val;
      if (k === 'checked') this.checked = true;
    }
    if (k === 'disabled') this.disabled = true;
    const idx = this.attributes.findIndex(a => a.name === k);
    if (idx >= 0) this.attributes[idx].value = val;
    else this.attributes.push({ name: k, value: val });
  }
  getAttribute(k) { return Object.prototype.hasOwnProperty.call(this._attrs, k) ? this._attrs[k] : null; }
  hasAttribute(k) { return Object.prototype.hasOwnProperty.call(this._attrs, k); }
  removeAttribute(k) {
    delete this._attrs[k];
    if (k === 'checked' && this.tagName !== 'INPUT') this.checked = false;
    if (k === 'disabled') this.disabled = false;
    this.attributes = this.attributes.filter(a => a.name !== k);
  }
  appendChild(child) {
    if (child.nodeType === 11) {
      for (const c of child.childNodes.slice()) this.appendChild(c);
      return child;
    }
    if (child.parentNode) child.parentNode.removeChild(child);
    child.parentNode = this;
    this.childNodes.push(child);
    return child;
  }
  insertBefore(child, ref) {
    if (!ref) return this.appendChild(child);
    if (child.nodeType === 11) {
      for (const c of child.childNodes.slice()) this.insertBefore(c, ref);
      return child;
    }
    if (child.parentNode) child.parentNode.removeChild(child);
    const idx = this.childNodes.indexOf(ref);
    child.parentNode = this;
    if (idx >= 0) this.childNodes.splice(idx, 0, child);
    else this.childNodes.push(child);
    return child;
  }
  removeChild(child) {
    const idx = this.childNodes.indexOf(child);
    if (idx >= 0) this.childNodes.splice(idx, 1);
    child.parentNode = null;
    return child;
  }
  replaceChild(next, old) {
    const idx = this.childNodes.indexOf(old);
    if (idx >= 0) {
      if (next.parentNode) next.parentNode.removeChild(next);
      next.parentNode = this;
      old.parentNode = null;
      this.childNodes[idx] = next;
    }
    return old;
  }
  cloneNode(deep) {
    const c = new FakeNode(this.nodeType, this.tagName, this.nodeValue);
    for (const a of this.attributes) c.setAttribute(a.name, a.value);
    if (this.dirty) c.value = this.value;
    if (this.dirtyChecked) c.checked = this.checked;
    if (deep) for (const ch of this.childNodes) c.appendChild(ch.cloneNode(true));
    return c;
  }
  // As in a browser: this node keeps the text before offset, a new one after it gets the rest
  splitText(offset) {
    const rest = new FakeNode(3, null, this.nodeValue.slice(offset));
    this.nodeValue = this.nodeValue.slice(0, offset);
    if (this.parentNode) this.parentNode.insertBefore(rest, this.nextSibling);
    return rest;
  }
  addEventListener(type, fn) {
    (this._listeners[type] || (this._listeners[type] = [])).push(fn);
  }
  dispatchEvent(ev) {
    ev.target = ev.target || this;
    ev.currentTarget = this;
    for (const fn of (this._listeners[ev.type] || [])) fn(ev);
  }
  click() { this.dispatchEvent({ type: 'click', preventDefault(){}, stopPropagation(){} }); }
  matches(sel) {
    const mAttr = /^\\[([^=\\]]+)(?:="([^"]*)")?\\]\$/.exec(sel);
    if (mAttr) return mAttr[2] !== undefined ? this.getAttribute(mAttr[1]) === mAttr[2] : this.hasAttribute(mAttr[1]);
    const mTagAttr = /^([a-z0-9-]+)\\[([^=\\]]+)="([^"]*)"\\](?:\\[([^=\\]]+)="([^"]*)"\\])?\$/i.exec(sel);
    if (mTagAttr) {
      if (this.tagName !== mTagAttr[1].toUpperCase()) return false;
      if (this.getAttribute(mTagAttr[2]) !== mTagAttr[3]) return false;
      if (mTagAttr[4] && this.getAttribute(mTagAttr[4]) !== mTagAttr[5]) return false;
      return true;
    }
    if (/^[a-z0-9-]+\$/i.test(sel)) return this.tagName === sel.toUpperCase();
    if (sel.startsWith('#')) return this.getAttribute('id') === sel.slice(1);
    if (sel.startsWith('.')) return (this.className || '').split(/\\s+/).includes(sel.slice(1));
    return false;
  }
  closest(sel) {
    for (let n = this; n; n = n.parentElement) if (n.matches(sel)) return n;
    return null;
  }
  querySelectorAll(sel) {
    const out = [];
    const walk = (n) => {
      for (const c of n.childNodes) {
        if (c.nodeType === 1) {
          if (c.matches(sel)) out.push(c);
          walk(c);
        }
      }
    };
    walk(this);
    return out;
  }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
  contains(other) {
    for (let n = other; n; n = n.parentNode) if (n === this) return true;
    return false;
  }
}

const decode = (s) => s.replace(/&quot;/g,'"').replace(/&lt;/g,'<').replace(/&gt;/g,'>').replace(/&#0?39;/g,"'").replace(/&amp;/g,'&');

function parseSimpleHtml(str) {
  const root = new FakeNode(1, 'html');
  const head = new FakeNode(1, 'head');
  const body = new FakeNode(1, 'body');
  root.appendChild(head);
  root.appendChild(body);
  const stack = [body];
  let inHead = false;
  const VOID = new Set(['area','base','br','col','embed','hr','img','input','link','meta','param','source','track','wbr']);
  const re = /<!--([\\s\\S]*?)-->|<\\/?([a-zA-Z][a-zA-Z0-9-]*)([^>]*)>|([^<]+)/g;
  let m;
  while ((m = re.exec(str))) {
    const parent = stack[stack.length - 1];
    if (m[1] !== undefined) {
      parent.appendChild(new FakeNode(8, null, m[1]));
    } else if (m[4] !== undefined) {
      parent.appendChild(new FakeNode(3, null, decode(m[4])));
    } else {
      const full = m[0];
      const tag = m[2].toLowerCase();
      if (full.startsWith('</')) {
        if (tag === 'head') { inHead = false; stack.length = 1; stack[0] = body; }
        else if (tag !== 'html' && tag !== 'body' && stack.length > 1) stack.pop();
      } else {
        if (tag === 'html') continue;
        if (tag === 'head') { inHead = true; stack.length = 1; stack[0] = head; continue; }
        if (tag === 'body') { inHead = false; stack.length = 1; stack[0] = body; continue; }
        const el = new FakeNode(1, tag);
        const attrRe = /([a-zA-Z0-9_:-]+)(?:="([^"]*)"|='([^']*)')?/g;
        let am;
        while ((am = attrRe.exec(m[3] || ''))) {
          const val = am[2] !== undefined ? am[2] : (am[3] !== undefined ? am[3] : '');
          el.setAttribute(am[1], val.replace(/&quot;/g,'"').replace(/&amp;/g,'&').replace(/&lt;/g,'<').replace(/&gt;/g,'>').replace(/&#039;/g,"'"));
        }
        parent.appendChild(el);
        const selfClose = full.endsWith('/>') || VOID.has(tag);
        if (!selfClose) {
          if (tag === 'script' || tag === 'style' || tag === 'textarea') {
            const closeIdx = str.indexOf('</' + tag + '>', re.lastIndex);
            if (closeIdx >= 0) {
              const text = str.slice(re.lastIndex, closeIdx);
              // (a textarea's first line break isn't part of its text)
              el.textContent = tag === 'textarea' ? decode(text.replace(/^(?:\\r\\n?|\\n)/, '')) : text;
              re.lastIndex = closeIdx + tag.length + 3;
            }
          } else {
            stack.push(el);
          }
        }
      }
    }
  }
  return { root, head, body };
}

async function run(html) {
const errors = [];
const parsed = parseSimpleHtml(html);
const winListeners = Object.create(null);
const document = {
  readyState: 'complete',
  documentElement: parsed.root,
  head: parsed.head,
  body: parsed.body,
  title: (parsed.head.querySelector('title') || { textContent: '' }).textContent,
  cookie: '',
  hidden: false,
  querySelector: (s) => parsed.root.querySelector(s),
  querySelectorAll: (s) => parsed.root.querySelectorAll(s),
  getElementById: (id) => parsed.root.querySelector('#' + id),
  createElement: (t) => new FakeNode(1, t),
  createElementNS: (ns, t) => { const e = new FakeNode(1, t); e.namespaceURI = ns; return e; },
  createTextNode: (t) => new FakeNode(3, null, t),
  createComment: (t) => new FakeNode(8, null, t),
  createDocumentFragment: () => new FakeNode(11, null, null),
  createTreeWalker(root, what) {
    const list = [];
    const walk = (n) => {
      for (const c of n.childNodes) {
        if (what === 128 && c.nodeType === 8) list.push(c);
        walk(c);
      }
    };
    walk(root);
    let idx = 0;
    return { nextNode: () => (idx < list.length ? list[idx++] : null) };
  },
  addEventListener() {},
  removeEventListener() {},
  dispatchEvent() { return true; },
};

const ctx = {
  window: null,
  globalThis: null,
  document,
  Node: FakeNode,
  NodeFilter: { SHOW_COMMENT: 128 },
  CustomEvent: class CustomEvent { constructor(t, o) { this.type = t; this.detail = o && o.detail; } },
  URL,
  URLSearchParams,
  AbortController,
  queueMicrotask,
  setTimeout,
  clearTimeout,
  console: {
    log: () => {},
    warn: () => {},
    error: (...a) => errors.push(a.map(String).join(' ')),
  },
  location: { href: ${jsonEncode(url)}, pathname: new URL(${jsonEncode(url)}).pathname, origin: new URL(${jsonEncode(url)}).origin, assign(){}, replace(){} },
  history: { state: {}, pushState(){}, replaceState(){} },
  addEventListener: (t, fn) => (winListeners[t] || (winListeners[t] = [])).push(fn),
  dispatchEvent: (ev) => {
    if (ev.type === 'lyn:error') errors.push(String(ev.detail && ev.detail.error));
    for (const fn of (winListeners[ev.type] || [])) fn(ev);
    return true;
  },
  fetch: async () => ({ ok: true, status: 200, headers: { get: () => 'application/json' }, text: async () => '{"ok":true,"result":null}' }),
};
ctx.window = ctx;
ctx.globalThis = ctx;
vm.createContext(ctx);

// Load runtime scripts & inline component scripts from the rendered HTML
for (const s of document.querySelectorAll('script')) {
  const type = s.getAttribute('type') || '';
  if (type === 'application/json') continue;
  const src = s.getAttribute('src');
  if (src) {
    const m = /\\/_lyn\\/assets\\/([a-z0-9_-]+)\\.js/i.exec(src);
    if (m) {
      const code = readFileSync(join(distDir, m[1] + '.js'), 'utf8');
      vm.runInContext(code, ctx, { filename: m[1] + '.js' });
    }
  } else if (s.textContent.trim()) {
    vm.runInContext(s.textContent, ctx, { filename: 'inline.js' });
  }
}

const flush = () => new Promise((r) => setTimeout(r, 15));
const runTest = vm.runInContext('(async (flush) => {\\n' + ${jsonEncode(scriptBody)} + '\\n})', ctx);
const result = await runTest(flush);
return { ok: true, data: result ?? {}, errors };
}

const results = [];
const failed = (err) => ({ ok: false, data: {}, errors: [String(err && err.stack || err)] });
for (let i = 0; i < htmls.length; i += 40) {
  results.push(...await Promise.all(htmls.slice(i, i + 40).map((html) => run(html).catch(failed))));
}
process.stdout.write(JSON.stringify(results), () => process.exit(0));
''';
      scriptFile.writeAsStringSync(runner, flush: true);
      final proc = await Process.run('node', [scriptFile.path]);
      final outStr = proc.stdout.toString().trim();
      final errStr = proc.stderr.toString().trim();
      if (proc.exitCode != 0 || outStr.isEmpty) {
        return List.filled(
          htmls.length,
          BrowserEvalResult(
            ok: false,
            data: const {},
            consoleErrors: [if (errStr.isNotEmpty) errStr else 'Node exited with ${proc.exitCode}'],
            stdoutText: outStr,
            stderrText: errStr,
          ),
        );
      }
      return (jsonDecode(outStr) as List).map((parsed) {
        final errs = (parsed['errors'] as List?)?.map((e) => e.toString()).toList() ?? const <String>[];
        return BrowserEvalResult(
          ok: parsed['ok'] == true && errs.isEmpty,
          data: parsed['data'] is Map ? Map<String, dynamic>.from(parsed['data'] as Map) : const {},
          consoleErrors: errs,
          stdoutText: outStr,
          stderrText: errStr,
        );
      }).toList();
    } finally {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}
