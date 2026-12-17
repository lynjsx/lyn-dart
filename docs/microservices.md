# Microservices Mesh (`--split`) & ServiceAuth

Annotate functions with `@Service('billing')` to split a monolith into isolated service processes without changing caller code:

```dart
@Service('billing')
Map<String, dynamic> chargeInvoice(int invoiceId) {
  return {'invoiceId': invoiceId, 'charged': true};
}
```

## Running in Split Mode

```bash
# Inspect planned topology
lynd split:plan

# Generate Ed25519 asymmetric keypairs (recommended for zero shared secrets)
lynd service:keygen gateway

# Start gateway + isolated service workers
lynd serve --split
```

## Security Guarantees (H-18)
- **No `APP_KEY` fallback**: Isolated service nodes require `INTERNAL_SERVICE_KEY` (>=32 bytes in prod) or `LYN_SERVICE_PUBLIC_KEYS` (Ed25519) — refusing all traffic if unconfigured.
- **Body Integrity & Replay Protection**: Every service token binds `sha256(rawBody)`, target service (`aud`), short TTL (30s), and unique `jti` checked against a default-ON replay cache.
- **Fresh Token per Failover Retry**: `Mesh.call()` signs a new token with a fresh `jti` on every round-robin retry attempt.
- **Verified Client IP Propagation**: Propagates visitor IP inside the signed service token so downstream `@RateLimit` counts per visitor rather than per gateway.
