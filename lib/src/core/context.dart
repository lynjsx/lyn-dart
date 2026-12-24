/// Shared reactive Context with access policies (serverOnly, allow, guard, strict).
library;

import 'dart:async';

typedef ContextGuard = bool Function(String componentName);

class ContextPolicy {
  final dynamic defaultValue;
  final bool hasDefault;
  final bool serverOnly;
  final Set<String>? allow;
  final ContextGuard? guard;
  final bool strict;

  const ContextPolicy({
    this.defaultValue,
    this.hasDefault = false,
    this.serverOnly = false,
    this.allow,
    this.guard,
    this.strict = false,
  });
}

class Context {
  static final Object _zoneKey = Object();
  static final Map<String, ContextPolicy> _policies = {};
  static final Map<String, dynamic> _globalValues = {};
  static bool _strictMode = false;

  static Map<String, dynamic>? get _requestStore =>
      Zone.current[_zoneKey] as Map<String, dynamic>?;

  /// Runs [fn] within an isolated per-request Context store.
  static R runScoped<R>(R Function() fn) {
    final store = Map<String, dynamic>.from(_globalValues);
    return runZoned(fn, zoneValues: {_zoneKey: store});
  }

  /// Enable global strict mode: undeclared context keys cannot be read by components.
  static void setStrict(bool strict) => _strictMode = strict;

  /// Declares a context key with optional access controls.
  static void define(
    String key, {
    dynamic defaultValue,
    bool hasDefault = false,
    bool serverOnly = false,
    List<String>? allow,
    ContextGuard? guard,
    bool strict = false,
  }) {
    _policies[key] = ContextPolicy(
      defaultValue: defaultValue,
      hasDefault: hasDefault || defaultValue != null,
      serverOnly: serverOnly,
      allow: allow?.toSet(),
      guard: guard,
      strict: strict,
    );
    if (defaultValue != null && !_globalValues.containsKey(key)) {
      _globalValues[key] = defaultValue;
    }
  }

  static void set(String key, dynamic value) {
    final store = _requestStore;
    if (store != null) {
      store[key] = value;
    } else {
      _globalValues[key] = value;
    }
  }

  /// Every value of the current request, for the profiler.
  static Map<String, dynamic> snapshot() => {...?_requestStore};

  static dynamic get(String key, [dynamic defaultValue]) {
    final store = _requestStore;
    if (store != null && store.containsKey(key)) return store[key];
    if (_globalValues.containsKey(key)) return _globalValues[key];
    final policy = _policies[key];
    if (policy != null && policy.hasDefault) return policy.defaultValue;
    return defaultValue;
  }

  /// Reads a context value on behalf of a component, enforcing serverOnly/allow/guard/strict policies.
  static dynamic use(String key, dynamic defaultValue, String componentName) {
    final policy = _policies[key];
    if (policy == null && _strictMode) {
      throw StateError(
        'Context "$key" is not declared (strict mode enabled) when accessed by <$componentName>.',
      );
    }
    if (policy != null) {
      if (policy.serverOnly) {
        throw StateError(
          'Context "$key" is serverOnly and cannot be exposed to browser component <$componentName>.',
        );
      }
      if (policy.allow != null && !policy.allow!.contains(componentName)) {
        throw StateError(
          'Component <$componentName> is not allowed to access context "$key".',
        );
      }
      if (policy.guard != null && policy.guard!(componentName) != true) {
        throw StateError(
          'Context guard denied <$componentName> access to "$key".',
        );
      }
    }
    final store = _requestStore;
    if (store != null && store.containsKey(key)) return store[key];
    if (_globalValues.containsKey(key)) return _globalValues[key];
    if (policy != null && policy.hasDefault) return policy.defaultValue;
    set(key, defaultValue);
    return defaultValue;
  }

  static Map<String, ContextPolicy> get policies => Map.unmodifiable(_policies);

  static void reset() {
    _policies.clear();
    _globalValues.clear();
    _strictMode = false;
  }
}
