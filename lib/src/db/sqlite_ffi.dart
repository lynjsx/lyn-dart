/// Zero-dependency dart:ffi bindings to system libsqlite3 (macOS/Linux/Windows).
/// Uses DynamicLibrary.process() malloc/free so no external pub packages are needed.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

// C allocator bindings from process libc (or msvcrt on Windows)
typedef _MallocC = Pointer<Void> Function(IntPtr size);
typedef _MallocDart = Pointer<Void> Function(int size);
typedef _FreeC = Void Function(Pointer<Void> ptr);
typedef _FreeDart = void Function(Pointer<Void> ptr);

// SQLite3 C function signatures
typedef _OpenV2C = Int32 Function(
  Pointer<Uint8> filename,
  Pointer<Pointer<Void>> ppDb,
  Int32 flags,
  Pointer<Uint8> zVfs,
);
typedef _OpenV2Dart = int Function(
  Pointer<Uint8> filename,
  Pointer<Pointer<Void>> ppDb,
  int flags,
  Pointer<Uint8> zVfs,
);
typedef _CloseV2C = Int32 Function(Pointer<Void> db);
typedef _CloseV2Dart = int Function(Pointer<Void> db);
typedef _BusyTimeoutC = Int32 Function(Pointer<Void> db, Int32 ms);
typedef _BusyTimeoutDart = int Function(Pointer<Void> db, int ms);
typedef _PrepareV2C = Int32 Function(
  Pointer<Void> db,
  Pointer<Uint8> zSql,
  Int32 nByte,
  Pointer<Pointer<Void>> ppStmt,
  Pointer<Pointer<Uint8>> pzTail,
);
typedef _PrepareV2Dart = int Function(
  Pointer<Void> db,
  Pointer<Uint8> zSql,
  int nByte,
  Pointer<Pointer<Void>> ppStmt,
  Pointer<Pointer<Uint8>> pzTail,
);
typedef _StepC = Int32 Function(Pointer<Void> stmt);
typedef _StepDart = int Function(Pointer<Void> stmt);
typedef _FinalizeC = Int32 Function(Pointer<Void> stmt);
typedef _FinalizeDart = int Function(Pointer<Void> stmt);
typedef _BindNullC = Int32 Function(Pointer<Void> stmt, Int32 idx);
typedef _BindNullDart = int Function(Pointer<Void> stmt, int idx);
typedef _BindInt64C = Int32 Function(Pointer<Void> stmt, Int32 idx, Int64 val);
typedef _BindInt64Dart = int Function(Pointer<Void> stmt, int idx, int val);
typedef _BindDoubleC = Int32 Function(Pointer<Void> stmt, Int32 idx, Double val);
typedef _BindDoubleDart = int Function(Pointer<Void> stmt, int idx, double val);
typedef _BindTextC = Int32 Function(
  Pointer<Void> stmt,
  Int32 idx,
  Pointer<Uint8> text,
  Int32 nBytes,
  IntPtr destructor,
);
typedef _BindTextDart = int Function(
  Pointer<Void> stmt,
  int idx,
  Pointer<Uint8> text,
  int nBytes,
  int destructor,
);
typedef _BindBlobC = Int32 Function(
  Pointer<Void> stmt,
  Int32 idx,
  Pointer<Uint8> data,
  Int32 nBytes,
  IntPtr destructor,
);
typedef _BindBlobDart = int Function(
  Pointer<Void> stmt,
  int idx,
  Pointer<Uint8> data,
  int nBytes,
  int destructor,
);
typedef _ColCountC = Int32 Function(Pointer<Void> stmt);
typedef _ColCountDart = int Function(Pointer<Void> stmt);
typedef _ColTypeC = Int32 Function(Pointer<Void> stmt, Int32 col);
typedef _ColTypeDart = int Function(Pointer<Void> stmt, int col);
typedef _ColNameC = Pointer<Uint8> Function(Pointer<Void> stmt, Int32 col);
typedef _ColNameDart = Pointer<Uint8> Function(Pointer<Void> stmt, int col);
typedef _ColInt64C = Int64 Function(Pointer<Void> stmt, Int32 col);
typedef _ColInt64Dart = int Function(Pointer<Void> stmt, int col);
typedef _ColDoubleC = Double Function(Pointer<Void> stmt, Int32 col);
typedef _ColDoubleDart = double Function(Pointer<Void> stmt, int col);
typedef _ColTextC = Pointer<Uint8> Function(Pointer<Void> stmt, Int32 col);
typedef _ColTextDart = Pointer<Uint8> Function(Pointer<Void> stmt, int col);
typedef _ColBlobC = Pointer<Uint8> Function(Pointer<Void> stmt, Int32 col);
typedef _ColBlobDart = Pointer<Uint8> Function(Pointer<Void> stmt, int col);
typedef _ColBytesC = Int32 Function(Pointer<Void> stmt, Int32 col);
typedef _ColBytesDart = int Function(Pointer<Void> stmt, int col);
typedef _ChangesC = Int32 Function(Pointer<Void> db);
typedef _ChangesDart = int Function(Pointer<Void> db);
typedef _Tick = NativeFunction<Int32 Function(Pointer<Void>)>;
typedef _FileControlC = Int32 Function(Pointer<Void> db, Pointer<Uint8> name, Int32 op, Pointer<Void> arg);
typedef _FileControlDart = int Function(Pointer<Void> db, Pointer<Uint8> name, int op, Pointer<Void> arg);
typedef _ProgressC = Void Function(Pointer<Void> db, Int32 steps, Pointer<_Tick> tick, Pointer<Void> data);
typedef _ProgressDart = void Function(Pointer<Void> db, int steps, Pointer<_Tick> tick, Pointer<Void> data);
typedef _LastInsertRowidC = Int64 Function(Pointer<Void> db);
typedef _LastInsertRowidDart = int Function(Pointer<Void> db);
typedef _ErrmsgC = Pointer<Uint8> Function(Pointer<Void> db);
typedef _ErrmsgDart = Pointer<Uint8> Function(Pointer<Void> db);

class _SqliteBindings {
  static _SqliteBindings? _instance;

  final _MallocDart malloc;
  final _FreeDart free;
  final _OpenV2Dart openV2;
  final _CloseV2Dart closeV2;
  final _BusyTimeoutDart busyTimeout;
  final _PrepareV2Dart prepareV2;
  final _StepDart step;
  final _FinalizeDart finalize;
  final _BindNullDart bindNull;
  final _BindInt64Dart bindInt64;
  final _BindDoubleDart bindDouble;
  final _BindTextDart bindText;
  final _BindBlobDart bindBlob;
  final _ColCountDart colCount;
  final _ColTypeDart colType;
  final _ColNameDart colName;
  final _ColInt64Dart colInt64;
  final _ColDoubleDart colDouble;
  final _ColTextDart colText;
  final _ColBlobDart colBlob;
  final _ColBytesDart colBytes;
  final _ChangesDart changes;
  final _ChangesDart totalChanges;
  final _ChangesDart autocommit;
  final _FileControlDart fileControl;
  final _ProgressDart progressHandler;
  final _LastInsertRowidDart lastInsertRowid;
  final _ErrmsgDart errmsg;

  _SqliteBindings._(DynamicLibrary lib, DynamicLibrary libc)
      : malloc = libc.lookupFunction<_MallocC, _MallocDart>('malloc'),
        free = libc.lookupFunction<_FreeC, _FreeDart>('free'),
        openV2 = lib.lookupFunction<_OpenV2C, _OpenV2Dart>('sqlite3_open_v2'),
        closeV2 = lib.lookupFunction<_CloseV2C, _CloseV2Dart>('sqlite3_close_v2'),
        busyTimeout = lib.lookupFunction<_BusyTimeoutC, _BusyTimeoutDart>('sqlite3_busy_timeout'),
        prepareV2 = lib.lookupFunction<_PrepareV2C, _PrepareV2Dart>('sqlite3_prepare_v2'),
        step = lib.lookupFunction<_StepC, _StepDart>('sqlite3_step'),
        finalize = lib.lookupFunction<_FinalizeC, _FinalizeDart>('sqlite3_finalize'),
        bindNull = lib.lookupFunction<_BindNullC, _BindNullDart>('sqlite3_bind_null'),
        bindInt64 = lib.lookupFunction<_BindInt64C, _BindInt64Dart>('sqlite3_bind_int64'),
        bindDouble = lib.lookupFunction<_BindDoubleC, _BindDoubleDart>('sqlite3_bind_double'),
        bindText = lib.lookupFunction<_BindTextC, _BindTextDart>('sqlite3_bind_text'),
        bindBlob = lib.lookupFunction<_BindBlobC, _BindBlobDart>('sqlite3_bind_blob'),
        colCount = lib.lookupFunction<_ColCountC, _ColCountDart>('sqlite3_column_count'),
        colType = lib.lookupFunction<_ColTypeC, _ColTypeDart>('sqlite3_column_type'),
        colName = lib.lookupFunction<_ColNameC, _ColNameDart>('sqlite3_column_name'),
        colInt64 = lib.lookupFunction<_ColInt64C, _ColInt64Dart>('sqlite3_column_int64'),
        colDouble = lib.lookupFunction<_ColDoubleC, _ColDoubleDart>('sqlite3_column_double'),
        colText = lib.lookupFunction<_ColTextC, _ColTextDart>('sqlite3_column_text'),
        colBlob = lib.lookupFunction<_ColBlobC, _ColBlobDart>('sqlite3_column_blob'),
        colBytes = lib.lookupFunction<_ColBytesC, _ColBytesDart>('sqlite3_column_bytes'),
        changes = lib.lookupFunction<_ChangesC, _ChangesDart>('sqlite3_changes'),
        totalChanges = lib.lookupFunction<_ChangesC, _ChangesDart>('sqlite3_total_changes'),
        autocommit = lib.lookupFunction<_ChangesC, _ChangesDart>('sqlite3_get_autocommit'),
        fileControl = lib.lookupFunction<_FileControlC, _FileControlDart>('sqlite3_file_control'),
        progressHandler = lib.lookupFunction<_ProgressC, _ProgressDart>('sqlite3_progress_handler'),
        lastInsertRowid = lib.lookupFunction<_LastInsertRowidC, _LastInsertRowidDart>('sqlite3_last_insert_rowid'),
        errmsg = lib.lookupFunction<_ErrmsgC, _ErrmsgDart>('sqlite3_errmsg');

  static _SqliteBindings get instance => _instance ??= _load();

  static _SqliteBindings _load() {
    final libc = Platform.isWindows
        ? DynamicLibrary.open('msvcrt.dll')
        : DynamicLibrary.process();
    final candidates = Platform.isMacOS
        ? ['/usr/lib/libsqlite3.dylib', 'libsqlite3.dylib']
        : Platform.isWindows
            ? ['sqlite3.dll', 'winsqlite3.dll']
            : ['libsqlite3.so.0', 'libsqlite3.so', '/usr/lib/x86_64-linux-gnu/libsqlite3.so.0'];
    Object? lastErr;
    for (final c in candidates) {
      try {
        final lib = DynamicLibrary.open(c);
        return _SqliteBindings._(lib, libc);
      } catch (e) {
        lastErr = e;
      }
    }
    throw StateError("SQLite isn't on this computer: ${Platform.isLinux ? 'on Ubuntu or Debian, sudo apt install libsqlite3-0' : 'install its library, sqlite3'} ($lastErr)");
  }

  Pointer<Uint8> allocUtf8(String s) {
    final bytes = utf8.encode(s);
    final ptr = malloc(bytes.length + 1).cast<Uint8>();
    final view = ptr.asTypedList(bytes.length + 1);
    view.setRange(0, bytes.length, bytes);
    view[bytes.length] = 0;
    return ptr;
  }

  Pointer<Uint8> allocBytes(Uint8List bytes) {
    final ptr = malloc(bytes.isEmpty ? 1 : bytes.length).cast<Uint8>();
    if (bytes.isNotEmpty) {
      ptr.asTypedList(bytes.length).setRange(0, bytes.length, bytes);
    }
    return ptr;
  }

  String readCString(Pointer<Uint8> ptr) {
    if (ptr == nullptr) return '';
    var len = 0;
    while (ptr[len] != 0) {
      len++;
    }
    if (len == 0) return '';
    return utf8.decode(ptr.asTypedList(len), allowMalformed: true);
  }
}

class SqliteFfiDatabase {
  static const int _sqliteOk = 0;
  static const int _sqliteRow = 100;
  static const int _sqliteDone = 101;
  static const int _sqliteOpenReadWrite = 0x00000002;
  static const int _sqliteOpenCreate = 0x00000004;
  static const int _sqliteOpenFullMutex = 0x00010000;
  static const int _sqliteTransient = -1;
  static const int _fileHasMoved = 20; // SQLITE_FCNTL_HAS_MOVED

  static const int _typeInteger = 1;
  static const int _typeFloat = 2;
  static const int _typeText = 3;
  static const int _typeBlob = 4;
  static const int _typeNull = 5;

  final _SqliteBindings _b;
  Pointer<Void> _db;
  bool _closed = false;

  SqliteFfiDatabase._(this._b, this._db);

  factory SqliteFfiDatabase.open(String path) {
    final b = _SqliteBindings.instance;
    final pathPtr = b.allocUtf8(path);
    final ppDb = b.malloc(sizeOf<Pointer<Void>>()).cast<Pointer<Void>>();
    try {
      final rc = b.openV2(
        pathPtr,
        ppDb,
        _sqliteOpenReadWrite | _sqliteOpenCreate | _sqliteOpenFullMutex,
        nullptr,
      );
      final db = ppDb.value;
      if (rc != _sqliteOk) {
        final msg = db != nullptr ? b.readCString(b.errmsg(db)) : 'code $rc';
        if (db != nullptr) b.closeV2(db);
        throw StateError('sqlite3_open_v2("$path") failed: $msg');
      }
      b.busyTimeout(db, 5000);
      final inst = SqliteFfiDatabase._(b, db);
      inst.execute('PRAGMA foreign_keys = ON');
      if (path != ':memory:') {
        try {
          inst.execute('PRAGMA journal_mode = WAL');
        } catch (_) {}
      }
      return inst;
    } finally {
      b.free(pathPtr.cast());
      b.free(ppDb.cast());
    }
  }

  bool get isClosed => _closed;

  /// Whether a transaction is open.
  bool get isInTransaction => _b.autocommit(_db) == 0;

  /// Whether a statement failed because the file couldn't be read or isn't a database. The connection may stay so when the
  /// file is right again.
  bool isBroken = false;

  /// Whether the file of this connection was deleted, or another one is in its place. What is written still goes to the old
  /// one, which nobody can open any more, and SQLite may not say so.
  bool get isMoved {
    final arg = _b.malloc(sizeOf<Int32>()).cast<Int32>()..value = 0;
    try {
      final rc = _b.fileControl(_db, nullptr, _fileHasMoved, arg.cast());
      return rc == _sqliteOk ? arg.value != 0 : rc & 0xff == 10; // (macOS's own SQLite answers with SQLITE_IOERR_VNODE)
    } finally {
      _b.free(arg.cast());
    }
  }

  StateError _failed(String what, int code, String sql) {
    if (const {10, 11, 26}.contains(code & 0xff)) isBroken = true; // (SQLITE_IOERR, _CORRUPT, _NOTADB)
    return StateError('SQLite $what error ($code): ${_b.readCString(_b.errmsg(_db))} [SQL: $sql]');
  }

  List<Map<String, dynamic>> select(String sql, [List<dynamic> params = const []]) => _rows(sql, params, null).rows;

  /// The first [keep] rows and how many there are, while nothing can be written. Stopped when it takes longer than [limit].
  ({List<Map<String, dynamic>> rows, int count}) readOnly(String sql, {required int keep, required Duration limit}) {
    // Back to what it was afterwards: the connection is the app's, and would refuse every write from then on
    final before = select('PRAGMA query_only').first.values.first;
    execute('PRAGMA query_only = ON');
    try {
      return _within(limit, () => _rows(sql, const [], keep));
    } finally {
      execute('PRAGMA query_only = $before');
    }
  }

  /// [execute] for a statement that somebody typed: stopped when it takes longer than [limit]. True beside it when it left a
  /// transaction open, which is rolled back: what the app writes next must not be part of it.
  (int affected, bool leftOpen) executeTyped(String sql, {required Duration limit}) {
    if (isInTransaction) return (_within(limit, () => execute(sql)), false); // (somebody else's, who ends it)
    var leftOpen = false;
    int affected;
    try {
      affected = _within(limit, () => execute(sql));
    } finally {
      leftOpen = isInTransaction;
      if (leftOpen) execute('ROLLBACK');
    }
    return (affected, leftOpen);
  }

  /// Stops what [run] asks when it takes longer than [limit].
  T _within<T>(Duration limit, T Function() run) {
    final watch = Stopwatch()..start();
    var stopped = false;
    final tick = NativeCallable<Int32 Function(Pointer<Void>)>.isolateLocal((Pointer<Void> _) {
      if (watch.elapsed > limit) stopped = true;
      return stopped ? 1 : 0;
    }, exceptionalReturn: 1);
    _b.progressHandler(_db, 10000, tick.nativeFunction, nullptr);
    try {
      return run();
    } on StateError {
      if (stopped) throw StateError('The query was stopped: it took longer than ${limit.inSeconds} seconds');
      rethrow;
    } finally {
      _b.progressHandler(_db, 0, nullptr, nullptr);
      tick.close();
    }
  }

  ({List<Map<String, dynamic>> rows, int count}) _rows(String sql, List<dynamic> params, int? keep) {
    _ensureOpen();
    final rows = <Map<String, dynamic>>[];
    var found = 0;
    _runStatement(sql, params, (stmt) {
      final count = _b.colCount(stmt);
      final colNames = [
        for (var i = 0; i < count; i++) _b.readCString(_b.colName(stmt, i)),
      ];
      while (true) {
        final rc = _b.step(stmt);
        if (rc == _sqliteRow) {
          found++;
          if (keep != null && found > keep) continue;
          final row = <String, dynamic>{};
          for (var i = 0; i < count; i++) {
            final t = _b.colType(stmt, i);
            switch (t) {
              case _typeInteger:
                row[colNames[i]] = _b.colInt64(stmt, i);
              case _typeFloat:
                row[colNames[i]] = _b.colDouble(stmt, i);
              case _typeText:
                final ptr = _b.colText(stmt, i);
                final n = _b.colBytes(stmt, i);
                row[colNames[i]] = ptr == nullptr || n == 0
                    ? ''
                    : utf8.decode(ptr.asTypedList(n), allowMalformed: true);
              case _typeBlob:
                final ptr = _b.colBlob(stmt, i);
                final n = _b.colBytes(stmt, i);
                row[colNames[i]] = ptr == nullptr || n == 0
                    ? Uint8List(0)
                    : Uint8List.fromList(ptr.asTypedList(n));
              case _typeNull:
              default:
                row[colNames[i]] = null;
            }
          }
          rows.add(row);
        } else if (rc == _sqliteDone) {
          break;
        } else {
          throw _failed('step', rc, sql);
        }
      }
    });
    return (rows: rows, count: found);
  }

  int execute(String sql, [List<dynamic> params = const []]) {
    _ensureOpen();
    final before = _b.totalChanges(_db);
    _runStatement(sql, params, (stmt) {
      while (true) {
        final rc = _b.step(stmt);
        if (rc == _sqliteDone) break;
        if (rc == _sqliteRow) continue;
        throw _failed('execute', rc, sql);
      }
    });
    // (CREATE TABLE and the like leave the count of the statement before)
    return _b.totalChanges(_db) == before ? 0 : _b.changes(_db);
  }

  int get lastInsertRowId {
    _ensureOpen();
    return _b.lastInsertRowid(_db);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    if (_db != nullptr) {
      _b.closeV2(_db);
      _db = nullptr;
    }
  }

  void _ensureOpen() {
    if (_closed || _db == nullptr) {
      throw StateError('SQLite database connection is closed');
    }
  }

  void _runStatement(
    String sql,
    List<dynamic> params,
    void Function(Pointer<Void> stmt) body,
  ) {
    final sqlBytes = utf8.encode(sql);
    final sqlPtr = _b.allocUtf8(sql);
    final ppStmt = _b.malloc(sizeOf<Pointer<Void>>()).cast<Pointer<Void>>();
    final tempAllocations = <Pointer<Void>>[];
    Pointer<Void> stmt = nullptr;
    try {
      final rc = _b.prepareV2(_db, sqlPtr, sqlBytes.length, ppStmt, nullptr);
      stmt = ppStmt.value;
      if (rc != _sqliteOk) {
        throw _failed('prepare', rc, sql);
      }
      for (var i = 0; i < params.length; i++) {
        final idx = i + 1;
        final val = params[i];
        int brc;
        if (val == null) {
          brc = _b.bindNull(stmt, idx);
        } else if (val is bool) {
          brc = _b.bindInt64(stmt, idx, val ? 1 : 0);
        } else if (val is int) {
          brc = _b.bindInt64(stmt, idx, val);
        } else if (val is double) {
          brc = _b.bindDouble(stmt, idx, val);
        } else if (val is Uint8List) {
          final bp = _b.allocBytes(val);
          tempAllocations.add(bp.cast());
          brc = _b.bindBlob(stmt, idx, bp, val.length, _sqliteTransient);
        } else if (val is List || val is Map) {
          throw ArgumentError(
            'Cannot bind raw List/Map parameter at index $idx (H-22). Serialize explicitly.',
          );
        } else {
          final text = val.toString();
          final tb = utf8.encode(text);
          final tp = _b.allocUtf8(text);
          tempAllocations.add(tp.cast());
          brc = _b.bindText(stmt, idx, tp, tb.length, _sqliteTransient);
        }
        if (brc != _sqliteOk) {
          throw StateError('SQLite bind error ($brc) at param $idx: ${_b.readCString(_b.errmsg(_db))}');
        }
      }
      body(stmt);
    } finally {
      if (stmt != nullptr) _b.finalize(stmt);
      for (final p in tempAllocations) {
        _b.free(p);
      }
      _b.free(sqlPtr.cast());
      _b.free(ppStmt.cast());
    }
  }
}
