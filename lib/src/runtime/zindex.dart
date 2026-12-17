/// Semantic Z-Index layer manager with SSR + browser parity.
library;

import 'dart:async';

class ZIndex {
  static const Map<String, int> layers = {
    'base': 0,
    'dropdown': 1000,
    'sticky': 1100,
    'overlay': 1200,
    'modal': 1300,
    'popover': 1400,
    'toast': 1500,
    'tooltip': 1600,
  };

  static final Object _zoneKey = Object();
  static final Map<String, int> _fallbackCounters = {};

  static Map<String, int> get _counters =>
      (Zone.current[_zoneKey] as Map<String, int>?) ?? _fallbackCounters;

  static R runScoped<R>(R Function() fn) =>
      runZoned(fn, zoneValues: {_zoneKey: <String, int>{}});

  static int of([String layer = 'base', int offset = 0]) =>
      (layers[layer] ?? 0) + offset;

  static int next([String layer = 'modal']) {
    final base = of(layer);
    final cur = _counters[layer] ?? base;
    final val = cur + 1;
    _counters[layer] = val;
    return val;
  }

  static void release(String layer, int value) {
    final base = of(layer);
    if (_counters[layer] == value) {
      _counters[layer] = value - 1 < base ? base : value - 1;
    }
  }

  static void reset() => _fallbackCounters.clear();
}
