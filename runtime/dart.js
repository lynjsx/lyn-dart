/*
 * Dart-in-the-browser stdlib for lyn-dart (.lynd).
 * Parsed by runtime/build.mjs into runtime/dist/dart.json so pages ship ONLY the helpers they call.
 */
(({ php, global }) => {
  function isMap(v) {
    return v !== null && typeof v === 'object' && !Array.isArray(v);
  }
  function toStr(v) {
    if (v === null || v === undefined) return '';
    if (typeof v === 'boolean') return v ? 'true' : 'false';
    return String(v);
  }
  function toNum(v) {
    const n = Number(v);
    return Number.isNaN(n) ? 0 : n;
  }
  function lynPermissions() {
    if (Array.isArray(global.__lyn_permissions)) return global.__lyn_permissions;
    if (global.document && typeof global.document.querySelector === 'function') {
      const meta = global.document.querySelector('meta[name="lyn-permissions"]');
      if (meta) {
        try {
          const parsed = JSON.parse(meta.getAttribute('content') || '[]');
          if (Array.isArray(parsed)) return parsed;
        } catch (_) {}
      }
    }
    return [];
  }

  const dart = {
    truthy(v) {
      return v !== false && v !== null && v !== undefined && v !== '' && v !== 0;
    },
    str(v) {
      return toStr(v);
    },
    num(v) {
      return toNum(v);
    },
    toInt(v) {
      return Math.trunc(toNum(v));
    },
    toDouble(v) {
      return toNum(v);
    },
    intDiv(a, b) {
      const d = toNum(b);
      if (d === 0) throw new RangeError('IntegerDivisionByZeroException');
      return Math.trunc(toNum(a) / d);
    },
    ceilDiv(a, b) {
      const d = Math.trunc(toNum(b));
      return d <= 0 ? 0 : Math.ceil(Math.trunc(toNum(a)) / d);
    },
    eq(a, b) {
      return a === b || (a != null && b != null && String(a) === String(b));
    },
    ne(a, b) {
      return !dart.eq(a, b);
    },
    get(obj, key, fallback) {
      if (obj === null || obj === undefined) return fallback === undefined ? null : fallback;
      if (Array.isArray(obj)) {
        const idx = Math.trunc(toNum(key));
        return idx >= 0 && idx < obj.length ? obj[idx] : (fallback === undefined ? null : fallback);
      }
      if (Object.prototype.hasOwnProperty.call(obj, key)) {
        const val = obj[key];
        return val === undefined ? (fallback === undefined ? null : fallback) : val;
      }
      return fallback === undefined ? null : fallback;
    },
    size(v) {
      if (Array.isArray(v)) return v.length;
      if (typeof v === 'string') return v.length;
      if (isMap(v)) return Object.keys(v).length;
      return 0;
    },
    len(v) {
      return dart.size(v);
    },
    isEmpty(v) {
      return dart.size(v) === 0;
    },
    isNotEmpty(v) {
      return dart.size(v) > 0;
    },
    upper(s) {
      return dart.str(s).toUpperCase();
    },
    lower(s) {
      return dart.str(s).toLowerCase();
    },
    trim(s) {
      return dart.str(s).trim();
    },
    trimLeft(s) {
      return dart.str(s).trimStart();
    },
    trimRight(s) {
      return dart.str(s).trimEnd();
    },
    padLeft(s, width, pad) {
      return dart.str(s).padStart(Math.trunc(toNum(width)), pad === undefined ? ' ' : dart.str(pad));
    },
    padRight(s, width, pad) {
      return dart.str(s).padEnd(Math.trunc(toNum(width)), pad === undefined ? ' ' : dart.str(pad));
    },
    contains(haystack, needle) {
      if (Array.isArray(haystack)) return haystack.some((x) => dart.eq(x, needle));
      if (isMap(haystack)) return Object.prototype.hasOwnProperty.call(haystack, dart.str(needle));
      return dart.str(haystack).includes(dart.str(needle));
    },
    startsWith(s, prefix) {
      return dart.str(s).startsWith(dart.str(prefix));
    },
    endsWith(s, suffix) {
      return dart.str(s).endsWith(dart.str(suffix));
    },
    indexOf(haystack, needle) {
      if (Array.isArray(haystack)) return haystack.findIndex((x) => dart.eq(x, needle));
      return dart.str(haystack).indexOf(dart.str(needle));
    },
    replace(s, oldVal, newVal) {
      return dart.str(s).split(dart.str(oldVal)).join(dart.str(newVal));
    },
    substring(s, start, end) {
      const str = dart.str(s);
      const a = Math.max(0, Math.trunc(toNum(start)));
      if (end === undefined || end === null) return str.slice(a);
      return str.slice(a, Math.max(a, Math.trunc(toNum(end))));
    },
    join(sep, list) {
      if (Array.isArray(sep) && typeof list === 'string') {
        return sep.map((x) => (x == null ? '' : String(x))).join(list);
      }
      return Array.isArray(list) ? list.map((x) => (x == null ? '' : String(x))).join(dart.str(sep)) : dart.str(list);
    },
    split(s, sep) {
      return dart.str(s).split(dart.str(sep));
    },
    map(arr, fn) {
      return Array.isArray(arr) ? arr.map((v, i) => fn(v, i)) : [];
    },
    filter(arr, fn) {
      return Array.isArray(arr) ? arr.filter((v, i) => dart.truthy(fn(v, i))) : [];
    },
    where(arr, fn) {
      return dart.filter(arr, fn);
    },
    find(arr, fn) {
      return Array.isArray(arr) ? (arr.find((v, i) => dart.truthy(fn(v, i))) ?? null) : null;
    },
    firstWhere(arr, fn, orElse) {
      if (Array.isArray(arr)) {
        const hit = arr.find((v, i) => dart.truthy(fn(v, i)));
        if (hit !== undefined) return hit;
      }
      return typeof orElse === 'function' ? orElse() : null;
    },
    any(arr, fn) {
      if (!Array.isArray(arr)) return false;
      return fn ? arr.some((v, i) => dart.truthy(fn(v, i))) : arr.length > 0;
    },
    every(arr, fn) {
      return Array.isArray(arr) ? arr.every((v, i) => dart.truthy(fn(v, i))) : true;
    },
    all(arr, fn) {
      return dart.every(arr, fn);
    },
    count(arr, fn) {
      if (!Array.isArray(arr)) return 0;
      return fn ? arr.filter((v, i) => dart.truthy(fn(v, i))).length : arr.length;
    },
    fold(arr, initial, fn) {
      if (!Array.isArray(arr)) return initial;
      let acc = initial;
      for (let i = 0; i < arr.length; i++) acc = fn(acc, arr[i]);
      return acc;
    },
    sort(arr, cmp) {
      if (!Array.isArray(arr)) return [];
      const copy = arr.slice();
      return cmp ? copy.sort(cmp) : copy.sort((a, b) => dart.str(a).localeCompare(dart.str(b)));
    },
    reverse(arr) {
      return Array.isArray(arr) ? arr.slice().reverse() : Array.from(dart.str(arr)).reverse().join('');
    },
    concat(arr, item) {
      const base = Array.isArray(arr) ? arr : [];
      return Array.isArray(item) ? base.concat(item) : base.concat([item]);
    },
    keys(m) {
      return isMap(m) ? Object.keys(m) : [];
    },
    values(m) {
      return isMap(m) ? Object.values(m) : [];
    },
    min(...args) {
      const flat = args.length === 1 && Array.isArray(args[0]) ? args[0] : args;
      return flat.length ? Math.min(...flat.map(toNum)) : null;
    },
    max(...args) {
      const flat = args.length === 1 && Array.isArray(args[0]) ? args[0] : args;
      return flat.length ? Math.max(...flat.map(toNum)) : null;
    },
    clamp(v, lo, hi) {
      const n = toNum(v);
      return Math.min(toNum(hi), Math.max(toNum(lo), n));
    },
    sum(arr, fn) {
      if (!Array.isArray(arr)) return 0;
      let acc = 0;
      for (let i = 0; i < arr.length; i++) acc += toNum(fn ? fn(arr[i], i) : arr[i]);
      return acc;
    },
    abs(v) {
      return Math.abs(toNum(v));
    },
    round(v, digits) {
      const n = toNum(v);
      const d = digits === undefined || digits === null ? 0 : Math.trunc(toNum(digits));
      const f = Math.pow(10, d);
      return Math.round(n * f) / f;
    },
    floor(v) {
      return Math.floor(toNum(v));
    },
    ceil(v) {
      return Math.ceil(toNum(v));
    },
    formatNumber(v, decimals) {
      const d = decimals === undefined || decimals === null ? 2 : Math.max(0, Math.trunc(toNum(decimals)));
      return toNum(v).toLocaleString('en-US', { minimumFractionDigits: d, maximumFractionDigits: d });
    },
    range(from, to) {
      const a = Math.trunc(toNum(from));
      const b = Math.trunc(toNum(to));
      const out = [];
      for (let i = a; i <= b; i++) out.push(i);
      return out;
    },
    slice(arr, from, to) {
      if (!Array.isArray(arr)) return [];
      const n = arr.length;
      const a = Math.max(0, Math.min(n, Math.trunc(toNum(from))));
      const b = to === undefined || to === null ? n : Math.max(a, Math.min(n, Math.trunc(toNum(to))));
      return arr.slice(a, b);
    },
    unique(arr) {
      if (!Array.isArray(arr)) return [];
      const out = [];
      for (const item of arr) {
        if (!out.some((x) => dart.eq(x, item))) out.push(item);
      }
      return out;
    },
    flatten(arr) {
      if (!Array.isArray(arr)) return [];
      return arr.reduce((acc, x) => acc.concat(Array.isArray(x) ? x : [x]), []);
    },
    chunk(arr, size) {
      if (!Array.isArray(arr)) return [];
      const sz = Math.max(1, Math.trunc(toNum(size)));
      const out = [];
      for (let i = 0; i < arr.length; i += sz) out.push(arr.slice(i, i + sz));
      return out;
    },
    sortBy(arr, key, desc) {
      if (!Array.isArray(arr)) return [];
      const numeric = (v) => (typeof v === 'number' || (typeof v === 'string' && v.trim() !== '' && !Number.isNaN(Number(v))));
      const sign = desc === true ? -1 : 1;
      return arr.slice().sort((x, y) => {
        const a = x === null || x === undefined ? null : (Object.prototype.hasOwnProperty.call(x, key) ? x[key] : null);
        const b = y === null || y === undefined ? null : (Object.prototype.hasOwnProperty.call(y, key) ? y[key] : null);
        let c;
        if (numeric(a) && numeric(b)) c = Number(a) - Number(b);
        else {
          const sa = dart.str(a).toLowerCase();
          const sb = dart.str(b).toLowerCase();
          c = sa < sb ? -1 : (sa > sb ? 1 : 0);
        }
        return sign * (c < 0 ? -1 : (c > 0 ? 1 : 0));
      });
    },
    dict(...pairs) {
      const out = {};
      for (let i = 0; i + 1 < pairs.length; i += 2) {
        const k = dart.str(pairs[i]);
        const v = pairs[i + 1];
        if (k === '__proto__') Object.defineProperty(out, k, { value: v, writable: true, enumerable: true, configurable: true });
        else out[k] = v;
      }
      return out;
    },
    withKey(m, key, value) {
      const out = isMap(m) ? Object.assign({}, m) : {};
      const k = dart.str(key);
      if (k === '__proto__') Object.defineProperty(out, k, { value, writable: true, enumerable: true, configurable: true });
      else out[k] = value;
      return out;
    },
    without(arr, item) {
      return Array.isArray(arr) ? arr.filter((v) => !dart.eq(v, item)) : [];
    },
    fieldErrors(err) {
      const errs = err && err.data && err.data.errors;
      const out = {};
      if (!isMap(errs)) return out;
      for (const k of Object.keys(errs)) {
        const v = errs[k];
        out[k] = Array.isArray(v) ? (v.length ? v[0] : '') : v;
      }
      return out;
    },
    zIndex(layer, offset) {
      const base = { base: 0, dropdown: 1000, sticky: 1100, overlay: 1200, modal: 1300, popover: 1400, toast: 1500, tooltip: 1600 };
      return (base[dart.str(layer || 'base')] ?? 0) + toNum(offset);
    },
    zIndexNext(layer) {
      const store = (global.__lynZ || (global.__lynZ = {}));
      const key = dart.str(layer || 'modal');
      const cur = store[key] !== undefined ? store[key] : dart.zIndex(key, 0);
      const next = cur + 1;
      store[key] = next;
      return next;
    },
    zIndexRelease(layer, val) {
      const store = (global.__lynZ || (global.__lynZ = {}));
      const key = dart.str(layer || 'modal');
      if (store[key] === val) store[key] = Math.max(dart.zIndex(key, 0), val - 1);
      return null;
    },
    fmt(v) {
      const s = dart.formatNumber(v, 3);
      return s.includes('.') ? s.replace(/0+$/, '').replace(/\.$/, '') : s;
    },
    x_text(v) {
      if (v === null || v === undefined) return 'null';
      if (Array.isArray(v)) return '[' + v.map(dart.x_text).join(', ') + ']';
      if (isMap(v) && Object.getPrototypeOf(v) === Object.prototype) {
        return '{' + php.ownKeys(v).map((k) => k + ': ' + dart.x_text(v[k])).join(', ') + '}';
      }
      return String(v);
    },
    // A value between tags: a map is its text, as on the server, alone and in a list. (lyn.js would show its values)
    x_shown(v) {
      if (v === null || typeof v !== 'object') return v;
      if (Array.isArray(v)) return v.some((x) => x !== null && typeof x === 'object') ? v.map(dart.x_shown) : v;
      return Object.getPrototypeOf(v) === Object.prototype ? dart.x_text(v) : v;
    },
    x_double(v) {
      return typeof v === 'number' && Number.isInteger(v) && Math.abs(v) < 1e21 ? v.toFixed(1) : v;
    },
    x_mod(a, b) {
      const r = a % b;
      return r < 0 ? r + Math.abs(b) : r + 0;
    },
    x_round(v) {
      return v < 0 ? -Math.round(-v) : Math.round(v);
    },
    x_compare(a, b) {
      return a < b ? -1 : a > b ? 1 : 0;
    },
    x_parse(v, what, orNull) {
      const s = dart.str(v).trim();
      const ok = what === 'int' ? /^[+-]?(\d+|0x[\da-f]+)$/i.test(s) : /^[+-]?(\d+\.?\d*|\.\d+)(e[+-]?\d+)?$/i.test(s);
      if (ok) return /^-0x/i.test(s) ? -Number(s.slice(1)) : Number(s);
      if (orNull) return null;
      throw new Error('FormatException: Invalid ' + (what === 'int' ? 'number' : 'double') + ' "' + s + '"');
    },
    x_first(v, last) {
      if (!v || !v.length) throw new Error('Bad state: No element');
      return last ? v[v.length - 1] : v[0];
    },
    x_firstWhere(arr, fn, orElse, last) {
      const from = last ? arr.slice().reverse() : arr;
      for (const x of from) if (fn(x)) return x;
      if (orElse) return orElse();
      throw new Error('Bad state: No element');
    },
    x_join(arr, sep) {
      return arr.map(dart.x_text).join(sep === undefined ? '' : sep);
    },
    x_has(v, x) {
      if (x instanceof RegExp) return x.test(v);
      return v.includes(x);
    },
    x_replace(s, from, to, first) {
      if (from instanceof RegExp) return s.replace(first ? from : new RegExp(from.source, from.flags.replace('g', '') + 'g'), () => to);
      return first ? s.replace(from, () => to) : s.split(from).join(to);
    },
    x_sort(arr, cmp) {
      arr.sort(cmp || dart.x_compare);
      return null;
    },
    x_each(v, fn) {
      // (two parameters: asMap(), whose keys are the places)
      if (Array.isArray(v)) v.forEach((x, i) => (fn.length === 2 ? fn(i, x) : fn(x)));
      else Object.keys(v).forEach((k) => fn(k, v[k]));
      return null;
    },
    x_map(v, fn) {
      if (Array.isArray(v) && fn.length !== 2) return v.map((x) => fn(x));
      const out = {};
      for (const k of Object.keys(v)) {
        const e = fn(k, v[k]);
        php.setKey(out, e.key, e.value);
      }
      return out;
    },
    x_entries(m) {
      if (Array.isArray(m)) return m.map((value, key) => ({ key, value }));
      return Object.keys(m).map((key) => ({ key, value: m[key] }));
    },
    x_addAll(v, more) {
      if (Array.isArray(v)) v.push(...more);
      else for (const k of Object.keys(more)) php.setKey(v, k, more[k]);
      return null;
    },
    x_remove(v, x) {
      if (Array.isArray(v)) {
        const i = v.indexOf(x);
        if (i >= 0) v.splice(i, 1);
        return i >= 0;
      }
      const old = Object.prototype.hasOwnProperty.call(v, x) ? v[x] : null;
      delete v[x];
      return old;
    },
    x_removeWhere(v, fn, keep) {
      if (Array.isArray(v)) {
        for (let i = v.length - 1; i >= 0; i--) if (!fn(v[i]) === !!keep) v.splice(i, 1);
      } else {
        for (const k of Object.keys(v)) if (!fn(k, v[k]) === !!keep) delete v[k];
      }
      return null;
    },
    x_clear(v) {
      if (Array.isArray(v)) v.length = 0;
      else for (const k of Object.keys(v)) delete v[k];
      return null;
    },
    x_putIfAbsent(m, k, fn) {
      if (!Object.prototype.hasOwnProperty.call(m, k)) php.setKey(m, k, fn());
      return m[k];
    },
    is_allowed(permission) {
      const rawKey = dart.str(permission).trim().toLowerCase();
      if (!rawKey) return false;
      const wanted = rawKey.split(/[|,]+/).map((s) => s.trim()).filter(Boolean);
      if (!wanted.length) return false;
      const grants = lynPermissions();
      for (let i = 0; i < wanted.length; i++) {
        const needle = wanted[i];
        for (let j = 0; j < grants.length; j++) {
          const g = dart.str(grants[j]).trim().toLowerCase();
          if (!g) continue;
          if (g === '*' || g === needle) return true;
          if (g.endsWith('.*') && needle.startsWith(g.slice(0, -1))) return true;
          if (g.endsWith(':*') && needle.startsWith(g.slice(0, -1))) return true;
        }
      }
      return false;
    },
    isAllowed(permission) {
      return dart.is_allowed(permission);
    }
  };

  return dart;
});
