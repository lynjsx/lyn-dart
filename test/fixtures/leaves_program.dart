/// Leads a group of processes, as a demo does, starts a program that takes a minute, names it in the file args[0], and waits.
import 'dart:io';
import 'package:lyn_dart/src/dev/process_group.dart';

Future<void> main(List<String> args) async {
  ProcessGroup.own();
  final left = await Process.start('/bin/sleep', ['60']);
  File(args[0]).writeAsStringSync('${left.pid}', flush: true);
  await left.exitCode;
}
