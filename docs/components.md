# Components, JSX & Reactivity (`.lynd`)

Every `.lynd` component is a Dart function returning `LynNode`:

```dart
LynNode Counter() {
  var count = state(0);
  final doubled = count * 2;
  return (
    <div>
      <button onClick={() { count = count + 1; }}>Count: {count} (2x = {doubled})</button>
    </div>
  );
}
```

## 0-Byte JavaScript on Static Pages
If a component has no `state()`, `context()`, `live()`, `call()`, or event handlers, `lyn-dart` emits **zero bytes** of JavaScript and skips runtime hydration tags altogether.

## Hooks
- `state(init)` / `state<T>(init)` — reactive island state serialized with `LynJson.encodeEmbedded`
- `context('key', defaultVal)` — shared state across components/layouts with server-side policy enforcement (`Context.serverOnly`, `Context.allow`, `Context.guard`, `Context.strict`)
- `live('channel', init)` or `live(listRows())` — real-time SSE/poll subscriptions with automatic DB read tracking
- `call('fnName')` or `final (data, status, error, loading, run, progress) = call('/api/upload')` — reactive async RPC/HTTP runner with upload progress

## Minimal State Projection
Server locals referenced inside browser handlers are automatically analyzed by the compiler; when only specific keys of a map or list of maps are accessed in JS (e.g. `user['name']`), only those keys are serialized into `data-pe-state` (never leaking fields like `password_hash`).

## Compile-Time Safety Checks
- Lowercase HTML event handlers (`onclick={...}`) are a compile-time error — always use camelCase (`onClick={...}`).
- `srcdoc={...}` is a compile-time error to prevent XSS iframe injection.
- Combining `html={...}` with child elements is a compile-time error.
