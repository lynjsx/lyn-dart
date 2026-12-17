/// Base class for all compiled .lynd component classes providing 100% SSR parity
/// with the Dart-in-the-browser stdlib (`runtime/dart.js`).
library;

import 'dart:math' as math;
import 'component_context.dart';
import 'lyn_node.dart';
import 'zindex.dart';

typedef Dict = Map<String, dynamic>;

/// SSR placeholder for `final req = call(...)` handles.
class LynCallHandle {
  dynamic data;
  String status = 'idle';
  String? error;
  bool loading = false;
  int progress = 0;

  dynamic run([dynamic arg1, dynamic arg2]) => null;
}

/// Callback hooks wired by full-stack batteries (Auth/Permissions/Live/Queue)
/// so LynBase remains cleanly decoupled without circular imports.
class LynRuntimeHooks {
  static bool Function(String permission)? isAllowedFn;
  static void Function(String channel, [dynamic payload])? liveNotifyFn;
  static String Function(String jobName, Map<String, dynamic> payload,
      {String queue, int priority, int delaySeconds, String? uniqueKey})? dispatchFn;
  static Map<String, dynamic>? Function(String jobId)? jobProgressFn;
}

abstract class LynBase {
  // ---- Component helpers ----

  T prop<T>(Map<String, dynamic> props, String name, T defaultValue) {
    if (!props.containsKey(name) || props[name] == null) return defaultValue;
    final val = props[name];
    if (val is T) return val;
    if (defaultValue is int) return toInt(val) as T;
    if (defaultValue is double) return toDouble(val) as T;
    if (defaultValue is String) return str(val) as T;
    if (defaultValue is bool) return truthy(val) as T;
    return val as T;
  }

  LynNode renderComponent(String name, [Map<String, dynamic> props = const {}]) {
    final lookup = ComponentContext.current?.componentLookup;
    if (lookup != null) return lookup(name, props);
    return LynNode.empty;
  }

  /// Whether the visitor passes the @Auth and @Permission of the component [name]. (Generated code asks this first.)
  bool mayRender(String name) => ComponentContext.current?.mayRender?.call(name) ?? true;

  void navigate(String url, {bool shallow = false, bool replace = false, bool reload = false, String? title}) {
    // Browser-side navigation; no-op on SSR
  }

  // ---- Dart-in-the-browser stdlib (100% parity with runtime/dart.js) ----

  bool truthy(dynamic v) =>
      v != null && v != false && v != 0 && v != '';

  String str(dynamic v) {
    if (v == null) return '';
    if (v is bool) return v ? 'true' : 'false';
    return v.toString();
  }

  double numVal(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim()) ?? 0.0;
    if (v is bool) return v ? 1.0 : 0.0;
    return 0.0;
  }

  int toInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.truncate();
    if (v is String) {
      return int.tryParse(v.trim()) ?? (double.tryParse(v.trim())?.truncate() ?? 0);
    }
    if (v is bool) return v ? 1 : 0;
    return 0;
  }

  double toDouble(dynamic v) => numVal(v);

  int intDiv(dynamic a, dynamic b) => toInt(a) ~/ toInt(b);

  int ceilDiv(dynamic a, dynamic b) {
    final d = toInt(b);
    return d <= 0 ? 0 : (toInt(a) / d).ceil();
  }

  bool eq(dynamic a, dynamic b) {
    if (a == b) return true;
    if (a == null || b == null) return false;
    return str(a) == str(b);
  }

  bool ne(dynamic a, dynamic b) => !eq(a, b);

  dynamic get(dynamic obj, dynamic key, [dynamic fallback]) {
    if (obj == null) return fallback;
    if (obj is List) {
      final idx = toInt(key);
      return idx >= 0 && idx < obj.length ? obj[idx] : fallback;
    }
    if (obj is Map) {
      if (obj.containsKey(key)) return obj[key] ?? fallback;
      final ks = str(key);
      if (obj.containsKey(ks)) return obj[ks] ?? fallback;
    }
    return fallback;
  }

  int size(dynamic v) {
    if (v is List) return v.length;
    if (v is Iterable) return v.length;
    if (v is Map) return v.length;
    if (v is String) return v.length;
    return 0;
  }

  int len(dynamic v) => size(v);

  bool isEmpty(dynamic v) => size(v) == 0;

  bool isNotEmpty(dynamic v) => size(v) > 0;

  String upper(dynamic s) => str(s).toUpperCase();

  String lower(dynamic s) => str(s).toLowerCase();

  String trim(dynamic s) => str(s).trim();

  String trimLeft(dynamic s) => str(s).trimLeft();

  String trimRight(dynamic s) => str(s).trimRight();

  String padLeft(dynamic s, int width, [String padding = ' ']) =>
      str(s).padLeft(width, padding);

  String padRight(dynamic s, int width, [String padding = ' ']) =>
      str(s).padRight(width, padding);

  bool contains(dynamic haystack, dynamic needle) {
    if (haystack is List) return haystack.any((x) => eq(x, needle));
    if (haystack is Map) return haystack.containsKey(str(needle));
    return str(haystack).contains(str(needle));
  }

  bool startsWith(dynamic s, dynamic prefix) => str(s).startsWith(str(prefix));

  bool endsWith(dynamic s, dynamic suffix) => str(s).endsWith(str(suffix));

  int indexOf(dynamic haystack, dynamic needle) {
    if (haystack is List) return haystack.indexWhere((x) => eq(x, needle));
    return str(haystack).indexOf(str(needle));
  }

  String replace(dynamic s, dynamic oldVal, dynamic newVal) =>
      str(s).replaceAll(str(oldVal), str(newVal));

  String substring(dynamic s, int start, [int? end]) {
    final text = str(s);
    final a = start.clamp(0, text.length);
    if (end == null) return text.substring(a);
    return text.substring(a, end.clamp(a, text.length));
  }

  String join(dynamic sepOrList, dynamic listOrSep) {
    if (sepOrList is Iterable && listOrSep is String) {
      return sepOrList.map(str).join(listOrSep);
    }
    if (listOrSep is Iterable) {
      return listOrSep.map(str).join(str(sepOrList));
    }
    return str(listOrSep);
  }

  List<String> split(dynamic s, dynamic sep) => str(s).split(str(sep));

  List<dynamic> map(dynamic arr, dynamic Function(dynamic) fn) =>
      arr is Iterable ? arr.map(fn).toList() : <dynamic>[];

  List<dynamic> filter(dynamic arr, bool Function(dynamic) fn) =>
      arr is Iterable ? arr.where(fn).toList() : <dynamic>[];

  List<dynamic> where(dynamic arr, bool Function(dynamic) fn) =>
      arr is Iterable ? arr.where(fn).toList() : <dynamic>[];

  dynamic find(dynamic arr, bool Function(dynamic) fn) {
    if (arr is! Iterable) return null;
    for (final item in arr) {
      if (fn(item)) return item;
    }
    return null;
  }

  bool any(dynamic arr, [bool Function(dynamic)? fn]) {
    if (arr is! Iterable) return false;
    return fn == null ? arr.isNotEmpty : arr.any(fn);
  }

  bool every(dynamic arr, bool Function(dynamic) fn) =>
      arr is Iterable && arr.every(fn);

  bool all(dynamic arr, bool Function(dynamic) fn) =>
      arr is Iterable && arr.every(fn);

  int count(dynamic arr, [bool Function(dynamic)? fn]) {
    if (arr is! Iterable) return size(arr);
    return fn == null ? arr.length : arr.where(fn).length;
  }

  dynamic fold(dynamic arr, dynamic initial, dynamic Function(dynamic, dynamic) fn) =>
      arr is Iterable ? arr.fold(initial, fn) : initial;

  List<dynamic> sort(dynamic arr, [int Function(dynamic, dynamic)? cmp]) {
    final copy = arr is Iterable ? arr.toList() : <dynamic>[];
    if (cmp != null) {
      copy.sort(cmp);
    } else {
      copy.sort((a, b) => str(a).compareTo(str(b)));
    }
    return copy;
  }

  List<dynamic> sortBy(dynamic arr, String key, [bool desc = false]) {
    final copy = arr is Iterable ? arr.toList() : <dynamic>[];
    final sign = desc ? -1 : 1;
    copy.sort((x, y) {
      final a = get(x, key);
      final b = get(y, key);
      final na = a is num ? a.toDouble() : double.tryParse(str(a).trim());
      final nb = b is num ? b.toDouble() : double.tryParse(str(b).trim());
      int c;
      if (na != null && nb != null) {
        c = na.compareTo(nb);
      } else {
        c = lower(a).compareTo(lower(b));
      }
      return sign * c;
    });
    return copy;
  }

  dynamic reverse(dynamic arr) {
    if (arr is List) return arr.reversed.toList();
    return str(arr).split('').reversed.join();
  }

  List<dynamic> concat(dynamic arr, dynamic item) {
    final base = arr is Iterable ? arr.toList() : <dynamic>[];
    if (item is Iterable) {
      base.addAll(item);
    } else {
      base.add(item);
    }
    return base;
  }

  List<String> keys(dynamic m) =>
      m is Map ? m.keys.map((k) => k.toString()).toList() : <String>[];

  List<dynamic> values(dynamic m) =>
      m is Map ? m.values.toList() : <dynamic>[];

  num min(num a, num b) => math.min(a, b);

  num max(num a, num b) => math.max(a, b);

  num clamp(num v, num lo, num hi) => v.clamp(lo, hi);

  double sum(dynamic arr, [dynamic Function(dynamic)? fn]) {
    if (arr is! Iterable) return 0.0;
    var acc = 0.0;
    for (final x in arr) {
      acc += fn != null ? numVal(fn(x)) : numVal(x);
    }
    return acc;
  }

  num abs(num v) => v.abs();

  double round(dynamic v, [int digits = 0]) {
    final n = numVal(v);
    final f = math.pow(10, digits);
    return (n * f).round() / f;
  }

  int floor(dynamic v) => numVal(v).floor();

  int ceil(dynamic v) => numVal(v).ceil();

  String formatNumber(dynamic v, [int decimals = 2]) {
    final d = decimals < 0 ? 0 : decimals;
    final fixed = numVal(v).toStringAsFixed(d);
    final parts = fixed.split('.');
    final intPart = parts[0];
    final neg = intPart.startsWith('-');
    final digits = neg ? intPart.substring(1) : intPart;
    final sb = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) sb.write(',');
      sb.write(digits[i]);
    }
    final formatted = '${neg ? '-' : ''}$sb';
    return parts.length > 1 ? '$formatted.${parts[1]}' : formatted;
  }

  String fmt(dynamic v) {
    final s = formatNumber(v, 3);
    if (!s.contains('.')) return s;
    return s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  List<int> range(int from, int to) =>
      [for (var i = from; i <= to; i++) i];

  List<dynamic> slice(dynamic arr, int from, [int? to]) {
    if (arr is! List) return const [];
    final n = arr.length;
    final a = from.clamp(0, n);
    final b = (to ?? n).clamp(a, n);
    return arr.sublist(a, b);
  }

  List<T> unique<T>(Iterable<T> arr) {
    final out = <T>[];
    for (final item in arr) {
      if (!out.any((x) => eq(x, item))) out.add(item);
    }
    return out;
  }

  List<dynamic> flatten(Iterable<dynamic> arr) {
    final out = <dynamic>[];
    for (final x in arr) {
      if (x is Iterable) {
        out.addAll(x);
      } else {
        out.add(x);
      }
    }
    return out;
  }

  List<List<T>> chunk<T>(List<T> arr, int chunkSize) {
    final sz = chunkSize < 1 ? 1 : chunkSize;
    final out = <List<T>>[];
    for (var i = 0; i < arr.length; i += sz) {
      out.add(arr.sublist(i, (i + sz).clamp(0, arr.length)));
    }
    return out;
  }

  Dict dict([
    dynamic k1, dynamic v1,
    dynamic k2, dynamic v2,
    dynamic k3, dynamic v3,
    dynamic k4, dynamic v4,
    dynamic k5, dynamic v5,
    dynamic k6, dynamic v6,
    dynamic k7, dynamic v7,
    dynamic k8, dynamic v8,
    dynamic k9, dynamic v9,
    dynamic k10, dynamic v10,
  ]) {
    final out = <String, dynamic>{};
    void add(dynamic k, dynamic v) {
      if (k != null) out[str(k)] = v;
    }
    add(k1, v1); add(k2, v2); add(k3, v3); add(k4, v4); add(k5, v5);
    add(k6, v6); add(k7, v7); add(k8, v8); add(k9, v9); add(k10, v10);
    return out;
  }

  Dict withKey(dynamic m, dynamic key, dynamic value) {
    final out = m is Map ? Map<String, dynamic>.from(m) : <String, dynamic>{};
    out[str(key)] = value;
    return out;
  }

  List<T> without<T>(Iterable<T> arr, dynamic item) =>
      arr.where((v) => !eq(v, item)).toList();

  Map<String, String> fieldErrors(dynamic err) {
    final out = <String, String>{};
    if (err is Map && err['errors'] is Map) {
      (err['errors'] as Map).forEach((k, v) {
        out[k.toString()] = v is List && v.isNotEmpty ? str(v.first) : str(v);
      });
    }
    return out;
  }

  String urlencode(dynamic s) => Uri.encodeQueryComponent(str(s));

  int zIndex([String layer = 'base', int offset = 0]) => ZIndex.of(layer, offset);

  int zIndexNext([String layer = 'modal']) => ZIndex.next(layer);

  void zIndexRelease(String layer, int value) => ZIndex.release(layer, value);

  bool isAllowed(String permission) =>
      LynRuntimeHooks.isAllowedFn?.call(permission) ?? false;

  bool is_allowed(String permission) => isAllowed(permission);

  void liveNotify(String channel, [dynamic payload]) =>
      LynRuntimeHooks.liveNotifyFn?.call(channel, payload);

  String dispatch(
    String jobName,
    Map<String, dynamic> payload, {
    String queue = 'default',
    int priority = 0,
    int delaySeconds = 0,
    String? uniqueKey,
  }) =>
      LynRuntimeHooks.dispatchFn?.call(
        jobName,
        payload,
        queue: queue,
        priority: priority,
        delaySeconds: delaySeconds,
        uniqueKey: uniqueKey,
      ) ??
      '';

  Map<String, dynamic>? jobProgress(String jobId) =>
      LynRuntimeHooks.jobProgressFn?.call(jobId);
}
