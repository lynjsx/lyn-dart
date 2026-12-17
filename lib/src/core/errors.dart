/// Core exceptions for lyn-dart (.lynd).
library;

class CompileError implements Exception {
  final String message;
  final String file;
  final int line;
  final int column;

  const CompileError(
    this.message, [
    this.file = '<eval>',
    this.line = 1,
    this.column = 1,
  ]);

  @override
  String toString() => '$file:$line:$column: $message';

  Map<String, dynamic> toDiagnostic() => {
        'file': file,
        'line': line,
        'column': column,
        'severity': 'error',
        'message': message,
      };
}

/// What the Dart compiler found in an app, at the lines of the files it was written in.
class DartErrors implements Exception {
  final List<CompileError> errors;
  const DartErrors(this.errors);

  @override
  String toString() => errors.join('\n');
}

class RpcError implements Exception {
  final String message;
  final int status;
  final dynamic data;

  const RpcError(this.message, [this.status = 400, this.data]);

  /// `Retry-After` of a refused rate limit.
  Map<String, String> get responseHeaders => {
        if (status == 429 && data is Map && data['retryAfter'] != null) 'Retry-After': '${data['retryAfter']}',
      };

  @override
  String toString() => 'RpcError($status): $message';
}

class ValidationError extends RpcError {
  final Map<String, List<String>> errors;

  ValidationError(
    this.errors, [
    String message = 'Validation failed',
  ]) : super(message, 422, {'errors': errors});

  Map<String, String> firstErrors() {
    final out = <String, String>{};
    errors.forEach((k, v) {
      if (v.isNotEmpty) out[k] = v.first;
    });
    return out;
  }
}

class HttpException implements Exception {
  final int status;
  final String message;
  final Map<String, String> headers;

  const HttpException(
    this.status,
    this.message, [
    this.headers = const {},
  ]);

  @override
  String toString() => 'HttpException($status): $message';
}

/// A request body that isn't valid JSON, or is nested too deeply.
class InvalidJsonException extends HttpException implements FormatException {
  final FormatException _cause;
  InvalidJsonException(this._cause) : super(400, 'Invalid JSON: ${_cause.message}');

  @override
  int? get offset => _cause.offset;
  @override
  dynamic get source => _cause.source;
}

class NotFoundException extends HttpException {
  const NotFoundException([String message = 'Not Found'])
      : super(404, message);
}

class RedirectException implements Exception {
  final String location;
  final int status;

  const RedirectException(this.location, [this.status = 302]);

  @override
  String toString() => 'RedirectException($status -> $location)';
}
