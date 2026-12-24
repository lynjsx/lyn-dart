/// Compares the next run of expressions with a search minute by minute, in this process's time zone. (test/studio_runs_test.dart
/// starts it with some; TZ can't change within a process.)
library;

import 'package:lyn_dart/src/schedule/schedule.dart';

void main(List<String> args) {
  var compared = 0;
  for (final start in args.map(DateTime.parse)) {
    for (final line in ['0 0 * * *', '45 1 * * *', '30 2 * * *', '15 2 * * *', '*/7 * * * *', '* * * * *', '15 */2 * * *', '10-20 1,2 * * 0', '0 0 * * 1']) {
      final cron = CronExpression(line);
      for (var minutes = 0; minutes < 6 * 60; minutes += 17) {
        final from = start.add(Duration(minutes: minutes, seconds: 17, milliseconds: 3));
        var want = from.add(const Duration(seconds: 42, milliseconds: 997));
        while (!cron.isDue(want)) {
          want = want.add(const Duration(minutes: 1));
        }
        final next = cron.next(from);
        if (next != want) print('$line after $from (${from.timeZoneOffset}): $next instead of $want (${want.timeZoneOffset})');
        compared++;
      }
    }
  }
  print('$compared compared');
}
