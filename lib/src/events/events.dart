/// Application Event Bus for synchronous and async domain events.
library;

import 'dart:async';

typedef EventListener = FutureOr<void> Function(dynamic payload);

class LynEvents {
  static final Map<String, List<(EventListener, bool)>> _listeners = {};

  static void on(String event, EventListener listener) {
    _listeners.putIfAbsent(event, () => []).add((listener, false));
  }

  static void once(String event, EventListener listener) {
    _listeners.putIfAbsent(event, () => []).add((listener, true));
  }

  static void off(String event, [EventListener? listener]) {
    if (listener == null) {
      _listeners.remove(event);
    } else {
      _listeners[event]?.removeWhere((e) => e.$1 == listener);
    }
  }

  static Future<void> emit(String event, [dynamic payload]) async {
    final list = _listeners[event];
    if (list == null || list.isEmpty) return;
    final snapshot = List.of(list);
    list.removeWhere((e) => e.$2); // remove `once` handlers before invoking
    for (final (fn, _) in snapshot) {
      await fn(payload);
    }
  }

  static void clear() => _listeners.clear();
}
