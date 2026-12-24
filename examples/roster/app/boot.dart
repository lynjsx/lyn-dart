import 'package:lyn_dart/lyn_dart.dart';

/// Where the app keeps its files: `storage/` in its own folder, wherever it is started.
String storageDir = 'storage';

void bootstrap(LynApp app) => storageDir = app.config.storageDir;
