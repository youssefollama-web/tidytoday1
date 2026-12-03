import 'package:flutter_test/flutter_test.dart';
import 'package:tidytoday/main.dart';

void main() {
  test('task becomes due after its interval passes', () {
    final t = CleanTask('1', 'r1', 'Mop floor', 7,
        DateTime.now().subtract(const Duration(days: 8)));
    expect(t.isDue(DateTime.now()), isTrue);
    expect(t.daysOverdue(DateTime.now()), greaterThanOrEqualTo(1));
  });

  test('task done today is not due', () {
    final t = CleanTask('2', 'r1', 'Wipe counters', 2, DateTime.now());
    expect(t.isDue(DateTime.now()), isFalse);
  });
}
