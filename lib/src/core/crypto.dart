/// Zero-dependency cryptographic primitives for lyn-dart:
/// SHA-1, SHA-256, SHA-512, HMAC-SHA256, PBKDF2-HMAC-SHA256, CSPRNG,
/// constant-time comparison, Base64URL, and RFC 8032 Ed25519.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

final Random _csprng = Random.secure();

/// Constant-time comparison for byte lists (H-16).
bool timingSafeEqualsBytes(List<int> a, List<int> b) {
  final lenA = a.length;
  final lenB = b.length;
  var diff = lenA ^ lenB;
  final maxLen = lenA > lenB ? lenA : lenB;
  for (var i = 0; i < maxLen; i++) {
    final ca = i < lenA ? a[i] : 0;
    final cb = i < lenB ? b[i] : 0;
    diff |= ca ^ cb;
  }
  return diff == 0;
}

/// Constant-time comparison for UTF-8 strings (H-16).
bool timingSafeEquals(String a, String b) =>
    timingSafeEqualsBytes(utf8.encode(a), utf8.encode(b));

/// Cryptographically secure random bytes (H-16).
Uint8List randomBytes(int length) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = _csprng.nextInt(256);
  }
  return out;
}

String randomHex(int byteLength) => bytesToHex(randomBytes(byteLength));

String randomToken([int byteLength = 32]) =>
    base64UrlEncodeNoPad(randomBytes(byteLength));

String bytesToHex(List<int> bytes) {
  const hexChars = '0123456789abcdef';
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(hexChars[(b >> 4) & 0x0f]);
    sb.write(hexChars[b & 0x0f]);
  }
  return sb.toString();
}

Uint8List hexToBytes(String hex) {
  final clean = hex.trim();
  if (clean.length.isOdd) {
    throw const FormatException('Invalid hex length');
  }
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String base64UrlEncodeNoPad(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

Uint8List base64UrlDecodeNoPad(String input) {
  var s = input.replaceAll('-', '+').replaceAll('_', '/');
  final rem = s.length % 4;
  if (rem == 2) {
    s += '==';
  } else if (rem == 3) {
    s += '=';
  } else if (rem == 1) {
    throw const FormatException('Invalid base64url string');
  }
  return Uint8List.fromList(base64.decode(s));
}

// ============================================================================
// SHA-1 (used for file content fingerprinting / cache keys)
// ============================================================================

int _rotl32(int x, int n) => ((x << n) | ((x & 0xffffffff) >>> (32 - n))) & 0xffffffff;
int _rotr32(int x, int n) => (((x & 0xffffffff) >>> n) | (x << (32 - n))) & 0xffffffff;

Uint8List sha1Bytes(List<int> data) {
  final msgLen = data.length;
  final bitLen = msgLen * 8;
  final padLen = ((56 - (msgLen + 1) % 64) + 64) % 64;
  final total = msgLen + 1 + padLen + 8;
  final buf = Uint8List(total);
  buf.setRange(0, msgLen, data);
  buf[msgLen] = 0x80;
  final bd = ByteData.sublistView(buf);
  bd.setUint32(total - 8, (bitLen ~/ 0x100000000) & 0xffffffff, Endian.big);
  bd.setUint32(total - 4, bitLen & 0xffffffff, Endian.big);

  var h0 = 0x67452301;
  var h1 = 0xEFCDAB89;
  var h2 = 0x98BADCFE;
  var h3 = 0x10325476;
  var h4 = 0xC3D2E1F0;
  final w = Uint32List(80);

  for (var offset = 0; offset < total; offset += 64) {
    for (var i = 0; i < 16; i++) {
      w[i] = bd.getUint32(offset + i * 4, Endian.big);
    }
    for (var i = 16; i < 80; i++) {
      w[i] = _rotl32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    }
    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;
    for (var i = 0; i < 80; i++) {
      int f;
      int k;
      if (i < 20) {
        f = (b & c) | ((~b & 0xffffffff) & d);
        k = 0x5A827999;
      } else if (i < 40) {
        f = b ^ c ^ d;
        k = 0x6ED9EBA1;
      } else if (i < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8F1BBCDC;
      } else {
        f = b ^ c ^ d;
        k = 0xCA62C1D6;
      }
      final temp = (_rotl32(a, 5) + f + e + k + w[i]) & 0xffffffff;
      e = d;
      d = c;
      c = _rotl32(b, 30);
      b = a;
      a = temp;
    }
    h0 = (h0 + a) & 0xffffffff;
    h1 = (h1 + b) & 0xffffffff;
    h2 = (h2 + c) & 0xffffffff;
    h3 = (h3 + d) & 0xffffffff;
    h4 = (h4 + e) & 0xffffffff;
  }

  final out = Uint8List(20);
  final obd = ByteData.sublistView(out);
  obd.setUint32(0, h0, Endian.big);
  obd.setUint32(4, h1, Endian.big);
  obd.setUint32(8, h2, Endian.big);
  obd.setUint32(12, h3, Endian.big);
  obd.setUint32(16, h4, Endian.big);
  return out;
}

String sha1Hex(String input) => bytesToHex(sha1Bytes(utf8.encode(input)));

// ============================================================================
// SHA-256 & HMAC-SHA256 & PBKDF2-HMAC-SHA256
// ============================================================================

const List<int> _k256 = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

Uint8List sha256Bytes(List<int> data) {
  final msgLen = data.length;
  final bitLen = msgLen * 8;
  final padLen = ((56 - (msgLen + 1) % 64) + 64) % 64;
  final total = msgLen + 1 + padLen + 8;
  final buf = Uint8List(total);
  buf.setRange(0, msgLen, data);
  buf[msgLen] = 0x80;
  final bd = ByteData.sublistView(buf);
  bd.setUint32(total - 8, (bitLen ~/ 0x100000000) & 0xffffffff, Endian.big);
  bd.setUint32(total - 4, bitLen & 0xffffffff, Endian.big);

  var h0 = 0x6a09e667;
  var h1 = 0xbb67ae85;
  var h2 = 0x3c6ef372;
  var h3 = 0xa54ff53a;
  var h4 = 0x510e527f;
  var h5 = 0x9b05688c;
  var h6 = 0x1f83d9ab;
  var h7 = 0x5be0cd19;
  final w = Uint32List(64);

  for (var offset = 0; offset < total; offset += 64) {
    for (var i = 0; i < 16; i++) {
      w[i] = bd.getUint32(offset + i * 4, Endian.big);
    }
    for (var i = 16; i < 64; i++) {
      final s0 = _rotr32(w[i - 15], 7) ^ _rotr32(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      final s1 = _rotr32(w[i - 2], 17) ^ _rotr32(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }
    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;
    var f = h5;
    var g = h6;
    var h = h7;

    for (var i = 0; i < 64; i++) {
      final s1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
      final ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final temp1 = (h + s1 + ch + _k256[i] + w[i]) & 0xffffffff;
      final s0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xffffffff;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xffffffff;
    }

    h0 = (h0 + a) & 0xffffffff;
    h1 = (h1 + b) & 0xffffffff;
    h2 = (h2 + c) & 0xffffffff;
    h3 = (h3 + d) & 0xffffffff;
    h4 = (h4 + e) & 0xffffffff;
    h5 = (h5 + f) & 0xffffffff;
    h6 = (h6 + g) & 0xffffffff;
    h7 = (h7 + h) & 0xffffffff;
  }

  final out = Uint8List(32);
  final obd = ByteData.sublistView(out);
  obd.setUint32(0, h0, Endian.big);
  obd.setUint32(4, h1, Endian.big);
  obd.setUint32(8, h2, Endian.big);
  obd.setUint32(12, h3, Endian.big);
  obd.setUint32(16, h4, Endian.big);
  obd.setUint32(20, h5, Endian.big);
  obd.setUint32(24, h6, Endian.big);
  obd.setUint32(28, h7, Endian.big);
  return out;
}

String sha256Hex(String input) => bytesToHex(sha256Bytes(utf8.encode(input)));

Uint8List hmacSha256Bytes(List<int> key, List<int> data) {
  const blockSize = 64;
  final k = Uint8List(blockSize);
  if (key.length > blockSize) {
    final hk = sha256Bytes(key);
    k.setRange(0, hk.length, hk);
  } else {
    k.setRange(0, key.length, key);
  }
  final ipad = Uint8List(blockSize + data.length);
  final opad = Uint8List(blockSize + 32);
  for (var i = 0; i < blockSize; i++) {
    ipad[i] = k[i] ^ 0x36;
    opad[i] = k[i] ^ 0x5c;
  }
  ipad.setRange(blockSize, ipad.length, data);
  final inner = sha256Bytes(ipad);
  opad.setRange(blockSize, opad.length, inner);
  return sha256Bytes(opad);
}

String hmacSha256Hex(String key, String data) =>
    bytesToHex(hmacSha256Bytes(utf8.encode(key), utf8.encode(data)));

String hmacSha256Base64Url(String key, String data) =>
    base64UrlEncodeNoPad(hmacSha256Bytes(utf8.encode(key), utf8.encode(data)));

Uint8List pbkdf2HmacSha256(
  List<int> password,
  List<int> salt,
  int iterations,
  int dkLen,
) {
  if (iterations <= 0) {
    throw ArgumentError.value(iterations, 'iterations', 'must be positive');
  }
  const hLen = 32;
  final blocks = (dkLen + hLen - 1) ~/ hLen;
  final dk = Uint8List(blocks * hLen);
  final saltBlock = Uint8List(salt.length + 4);
  saltBlock.setRange(0, salt.length, salt);
  final sbd = ByteData.sublistView(saltBlock);

  for (var block = 1; block <= blocks; block++) {
    sbd.setUint32(salt.length, block, Endian.big);
    var u = hmacSha256Bytes(password, saltBlock);
    final t = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = hmacSha256Bytes(password, u);
      for (var j = 0; j < hLen; j++) {
        t[j] ^= u[j];
      }
    }
    dk.setRange((block - 1) * hLen, block * hLen, t);
  }
  return Uint8List.sublistView(dk, 0, dkLen);
}

// ============================================================================
// SHA-512 (used by RFC 8032 Ed25519)
// ============================================================================

final List<int> _k512 = <int>[
  0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc,
  0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118,
  0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
  0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694,
  0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65,
  0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
  0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4,
  0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70,
  0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
  0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
  0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30,
  0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
  0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8,
  0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3,
  0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
  0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b,
  0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178,
  0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
  0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c,
  0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
];

int _rotr64(int x, int n) => (x >>> n) | (x << (64 - n));

Uint8List sha512Bytes(List<int> data) {
  final msgLen = data.length;
  final bitLen = msgLen * 8;
  final padLen = ((112 - (msgLen + 1) % 128) + 128) % 128;
  final total = msgLen + 1 + padLen + 16;
  final buf = Uint8List(total);
  buf.setRange(0, msgLen, data);
  buf[msgLen] = 0x80;
  final bd = ByteData.sublistView(buf);
  bd.setUint64(total - 8, bitLen, Endian.big);

  var h0 = 0x6a09e667f3bcc908;
  var h1 = 0xbb67ae8584caa73b;
  var h2 = 0x3c6ef372fe94f82b;
  var h3 = 0xa54ff53a5f1d36f1;
  var h4 = 0x510e527fade682d1;
  var h5 = 0x9b05688c2b3e6c1f;
  var h6 = 0x1f83d9abfb41bd6b;
  var h7 = 0x5be0cd19137e2179;
  final w = Int64List(80);

  for (var offset = 0; offset < total; offset += 128) {
    for (var i = 0; i < 16; i++) {
      w[i] = bd.getInt64(offset + i * 8, Endian.big);
    }
    for (var i = 16; i < 80; i++) {
      final s0 = _rotr64(w[i - 15], 1) ^ _rotr64(w[i - 15], 8) ^ (w[i - 15] >>> 7);
      final s1 = _rotr64(w[i - 2], 19) ^ _rotr64(w[i - 2], 61) ^ (w[i - 2] >>> 6);
      w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }

    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;
    var f = h5;
    var g = h6;
    var h = h7;

    for (var i = 0; i < 80; i++) {
      final s1 = _rotr64(e, 14) ^ _rotr64(e, 18) ^ _rotr64(e, 41);
      final ch = (e & f) ^ ((~e) & g);
      final temp1 = h + s1 + ch + _k512[i] + w[i];
      final s0 = _rotr64(a, 28) ^ _rotr64(a, 34) ^ _rotr64(a, 39);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = s0 + maj;

      h = g;
      g = f;
      f = e;
      e = d + temp1;
      d = c;
      c = b;
      b = a;
      a = temp1 + temp2;
    }

    h0 += a;
    h1 += b;
    h2 += c;
    h3 += d;
    h4 += e;
    h5 += f;
    h6 += g;
    h7 += h;
  }

  final out = Uint8List(64);
  final obd = ByteData.sublistView(out);
  obd.setInt64(0, h0, Endian.big);
  obd.setInt64(8, h1, Endian.big);
  obd.setInt64(16, h2, Endian.big);
  obd.setInt64(24, h3, Endian.big);
  obd.setInt64(32, h4, Endian.big);
  obd.setInt64(40, h5, Endian.big);
  obd.setInt64(48, h6, Endian.big);
  obd.setInt64(56, h7, Endian.big);
  return out;
}

// ============================================================================
// Pure-Dart RFC 8032 Ed25519 (per-service asymmetric mesh signing)
// ============================================================================

class Ed25519KeyPair {
  final Uint8List seed; // 32 bytes private seed
  final Uint8List publicKey; // 32 bytes compressed public key

  const Ed25519KeyPair(this.seed, this.publicKey);

  String get seedBase64Url => base64UrlEncodeNoPad(seed);
  String get publicKeyBase64Url => base64UrlEncodeNoPad(publicKey);
}

class _EdPoint {
  final BigInt x;
  final BigInt y;
  final BigInt z;
  final BigInt t;

  const _EdPoint(this.x, this.y, this.z, this.t);
}

class Ed25519 {
  static final BigInt _p = (BigInt.one << 255) - BigInt.from(19);
  static final BigInt _l = (BigInt.one << 252) +
      BigInt.parse('27742317777372353535851937790883648493');
  static final BigInt _d =
      _mod(-BigInt.from(121665) * _modInv(BigInt.from(121666)));
  static final BigInt _i = BigInt.two.modPow((_p - BigInt.one) ~/ BigInt.from(4), _p);
  static final BigInt _by = _mod(BigInt.from(4) * _modInv(BigInt.from(5)));
  static final BigInt _bx = _recoverX(_by, 0)!;
  static final _EdPoint _base = _EdPoint(_bx, _by, BigInt.one, _mod(_bx * _by));
  static final _EdPoint _neutral =
      _EdPoint(BigInt.zero, BigInt.one, BigInt.one, BigInt.zero);

  static BigInt _mod(BigInt x) {
    final r = x % _p;
    return r.isNegative ? r + _p : r;
  }

  static BigInt _modInv(BigInt x) => _mod(x).modPow(_p - BigInt.two, _p);

  static BigInt? _recoverX(BigInt y, int sign) {
    if (y >= _p) return null;
    final y2 = _mod(y * y);
    final x2 = _mod((y2 - BigInt.one) * _modInv(_d * y2 + BigInt.one));
    if (x2 == BigInt.zero) {
      return sign != 0 ? null : BigInt.zero;
    }
    var x = x2.modPow((_p + BigInt.from(3)) ~/ BigInt.from(8), _p);
    if (_mod(x * x - x2) != BigInt.zero) {
      x = _mod(x * _i);
    }
    if (_mod(x * x - x2) != BigInt.zero) return null;
    if ((x.isOdd ? 1 : 0) != sign) {
      x = _p - x;
    }
    return x;
  }

  static _EdPoint _add(_EdPoint p1, _EdPoint p2) {
    final a = _mod((p1.y - p1.x) * (p2.y - p2.x));
    final b = _mod((p1.y + p1.x) * (p2.y + p2.x));
    final c = _mod(BigInt.two * p1.t * p2.t * _d);
    final d = _mod(BigInt.two * p1.z * p2.z);
    final e = _mod(b - a);
    final f = _mod(d - c);
    final g = _mod(d + c);
    final h = _mod(b + a);
    return _EdPoint(
      _mod(e * f),
      _mod(g * h),
      _mod(f * g),
      _mod(e * h),
    );
  }

  static _EdPoint _scalarMul(_EdPoint pt, BigInt s) {
    var q = _neutral;
    var p = pt;
    var k = s;
    while (k > BigInt.zero) {
      if (k.isOdd) q = _add(q, p);
      p = _add(p, p);
      k >>= 1;
    }
    return q;
  }

  static Uint8List _encodePoint(_EdPoint pt) {
    final zi = _modInv(pt.z);
    final x = _mod(pt.x * zi);
    final y = _mod(pt.y * zi);
    final out = _encodeLittleEndian(y, 32);
    if (x.isOdd) out[31] |= 0x80;
    return out;
  }

  static _EdPoint? _decodePoint(Uint8List bytes) {
    if (bytes.length != 32) return null;
    final copy = Uint8List.fromList(bytes);
    final sign = (copy[31] & 0x80) != 0 ? 1 : 0;
    copy[31] &= 0x7f;
    final y = _decodeLittleEndian(copy);
    final x = _recoverX(y, sign);
    if (x == null) return null;
    return _EdPoint(x, y, BigInt.one, _mod(x * y));
  }

  static BigInt _decodeLittleEndian(List<int> bytes) {
    var acc = BigInt.zero;
    for (var i = bytes.length - 1; i >= 0; i--) {
      acc = (acc << 8) | BigInt.from(bytes[i] & 0xff);
    }
    return acc;
  }

  static Uint8List _encodeLittleEndian(BigInt value, int length) {
    final out = Uint8List(length);
    var v = value;
    for (var i = 0; i < length; i++) {
      out[i] = (v & BigInt.from(0xff)).toInt();
      v >>= 8;
    }
    return out;
  }

  static BigInt _clampScalar(Uint8List h) {
    final clamped = Uint8List.fromList(h.sublist(0, 32));
    clamped[0] &= 248;
    clamped[31] &= 127;
    clamped[31] |= 64;
    return _decodeLittleEndian(clamped);
  }

  static Ed25519KeyPair generateKeyPair() {
    final seed = randomBytes(32);
    return Ed25519KeyPair(seed, publicKeyFromSeed(seed));
  }

  static Uint8List publicKeyFromSeed(Uint8List seed) {
    if (seed.length != 32) {
      throw ArgumentError('Ed25519 seed must be 32 bytes');
    }
    final h = sha512Bytes(seed);
    final a = _clampScalar(h);
    return _encodePoint(_scalarMul(_base, a));
  }

  static Uint8List sign(Uint8List seed, List<int> message) {
    if (seed.length != 32) {
      throw ArgumentError('Ed25519 seed must be 32 bytes');
    }
    final h = sha512Bytes(seed);
    final a = _clampScalar(h);
    final prefix = h.sublist(32, 64);
    final pub = _encodePoint(_scalarMul(_base, a));

    final rInput = Uint8List(32 + message.length)
      ..setRange(0, 32, prefix)
      ..setRange(32, 32 + message.length, message);
    final r = _decodeLittleEndian(sha512Bytes(rInput)) % _l;
    final rEncoded = _encodePoint(_scalarMul(_base, r));

    final kInput = Uint8List(64 + message.length)
      ..setRange(0, 32, rEncoded)
      ..setRange(32, 64, pub)
      ..setRange(64, 64 + message.length, message);
    final k = _decodeLittleEndian(sha512Bytes(kInput)) % _l;
    final s = (r + k * a) % _l;
    final sEncoded = _encodeLittleEndian(s, 32);

    return Uint8List(64)
      ..setRange(0, 32, rEncoded)
      ..setRange(32, 64, sEncoded);
  }

  static bool verify(Uint8List publicKey, List<int> message, Uint8List signature) {
    if (publicKey.length != 32 || signature.length != 64) return false;
    final aPt = _decodePoint(publicKey);
    if (aPt == null) return false;
    final rBytes = signature.sublist(0, 32);
    final sBytes = signature.sublist(32, 64);
    final rPt = _decodePoint(rBytes);
    if (rPt == null) return false;
    final s = _decodeLittleEndian(sBytes);
    if (s >= _l) return false;

    final kInput = Uint8List(64 + message.length)
      ..setRange(0, 32, rBytes)
      ..setRange(32, 64, publicKey)
      ..setRange(64, 64 + message.length, message);
    final k = _decodeLittleEndian(sha512Bytes(kInput)) % _l;

    final lhs = _encodePoint(_scalarMul(_base, s));
    final rhs = _encodePoint(_add(rPt, _scalarMul(aPt, k)));
    return timingSafeEqualsBytes(lhs, rhs);
  }
}
