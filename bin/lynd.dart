import 'dart:io';
import 'package:lyn_dart/src/cli/cli.dart';

Future<void> main(List<String> args) async {
  exitCode = await LynCli.run(args);
}
