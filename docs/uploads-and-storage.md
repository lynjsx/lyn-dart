# Uploads and Storage

## Receiving a file

An endpoint with an `UploadedFile?` parameter gets the file of the form field with that name:

```dart
// ui/api/uploads.lynd
@Auth()
@Route('/api/upload', methods: ['POST'])
Future<Dict> upload(UploadedFile? file) async {
  if (file == null) throw RpcError('Choose a file', 422);
  file.validate(maxBytes: 5 * 1024 * 1024, allowedMimes: ['image/*', 'application/pdf']);
  final path = await file.store('photos');
  return {'path': path, 'name': file.name, 'size': file.size, 'type': file.mimeType};
}
```

```text
{"path":"photos/6d1e…b2.png","name":"cat.png","size":48211,"type":"image/png"}
```

| Member | Value |
| --- | --- |
| `file.name` | The client's file name, cleaned: no folders, no leading dots, at most 200 bytes |
| `file.size`, `file.bytes` | |
| `file.mimeType` | The type found **in the file's bytes**: PNG, JPEG, GIF, WebP, PDF, ZIP, GZIP, MP4, SVG, HTML, PHP, JSON, CSV or plain text; `application/octet-stream` for others |
| `file.clientMime` | What the browser said. Don't trust it |
| `file.safeExtension()` | An extension from `mimeType`; `bin` when there is no safe one |
| `file.validate(maxBytes:, allowedMimes:, allowedExtensions:)` | Throws a validation error (422) with the messages under `file` |
| `file.store('folder', disk: 'local')` | Saves it under a random name and returns the path |

`image/*` doesn't include SVG, which can hold scripts. A request may be up to 50 MB and is read into memory; larger ones get 413.

Several files: take `LynRequest req` and look through `req.files`. It has one file per field name.

## Progress

`call()` sends a `File` as the form field `file` and reports progress:

```dart
// ui/pages/upload.lynd
LynNode Upload() {
  final up = call('/api/upload', method: 'POST', lazy: true);
  return (
    <main>
      <input type="file" disabled={up.loading} onChange={(e) {
        if (e.target.files.length > 0) { up.run(e.target.files[0]); }
      }} />
      {up.loading ? <progress max="100" value={up.progress}></progress> : null}
      <p>{up.status == 'success' ? 'Saved ' + str(get(up.data, 'name')) : ''}</p>
      <p class="error">{up.error}</p>
    </main>
  );
}
```

After a failed validation `up.error` is `Validation failed`; `call()` doesn't give the messages per field.

## Disks

A disk is a place for files. Register them in the bootstrap file:

```dart
// bootstrap.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  Storage.register('local', LocalDisk(app.config.storageDir, baseUrl: '/files'));
  Storage.register('media', S3Disk(
    endpoint: 'https://ACCOUNT.r2.cloudflarestorage.com',
    bucket: 'media',
    region: 'auto',
    accessKeyId: Env.get('S3_KEY', '')!,
    secretAccessKey: Env.get('S3_SECRET', '')!,
  ));
}
```

Without a `local` disk, `Storage.disk()` uses the folder `storage` in the working directory.

```dart
final disk = Storage.disk();                       // or Storage.disk('media')
await disk.put('reports/may.txt', utf8.encode('Hello'), contentType: 'text/plain');
final bytes = await disk.get('reports/may.txt');   // null when it doesn't exist
final names = await disk.list('reports');          // [reports/may.txt]
final there = await disk.exists('reports/may.txt');
final gone = await disk.delete('reports/may.txt'); // false when it wasn't there
print([bytes, names, there, gone]);
```

Paths are relative, with `/`. On a local disk, `..`, an absolute path, a backslash or a link that leads out of the folder is refused:
`Path traversal rejected in storage path "../x"`.

`S3Disk` works with Amazon S3, Cloudflare R2 and MinIO. `pathStyle: false` puts the bucket in the host name. `list` returns at most one
page of names (1000) and an empty list when the request fails.

## Download links

`temporaryUrl` gives a link that works for a while (5 minutes unless you pass `expiresInSeconds`). On S3 it points to the bucket. On a
local disk the link is signed with `APP_KEY` and starts with `baseUrl`, and **you provide the endpoint behind it**:

```dart
// ui/api/files.lynd
@Route('/files/{...path}')
Future<LynResponse> download(LynRequest req) async {
  final disk = Storage.disk() as LocalDisk;
  final path = req.routeParams['path'] ?? '';
  final expires = int.tryParse(req.query['expires'] ?? '') ?? 0;
  if (!disk.verifySignedUrl(path, expires, req.query['sig'] ?? '')) throw RpcError('This link has expired', 403);
  final bytes = await disk.get(path);
  if (bytes == null) throw NotFoundException('No such file');
  return LynResponse.bytes(bytes, headers: {'Content-Disposition': 'attachment'});
}

@Auth()
@Route('/api/link')
Dict link(String path) => {'url': Storage.disk().temporaryUrl(path, expiresInSeconds: 60)};
```

Send uploads as attachments, as here, or with a type you checked. Don't put them in `public/`: a file there is served with the type of
its extension.

`temporaryUrl` for a local disk needs `APP_KEY`: `LocalDisk signing key / APP_KEY is not configured.` Pass `signingSecret:` to
`LocalDisk` to use another key.
