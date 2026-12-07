import 'package:flutter/material.dart';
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

  // The first-run seed relies on this arithmetic: last done exactly one
  // interval ago = due today; further back = overdue by the difference.
  test('seed math: last done one interval ago is due today, not overdue', () {
    final t = CleanTask('3', 'r1', 'Take out the trash', 3,
        DateTime.now().subtract(const Duration(days: 3)));
    expect(t.isDue(DateTime.now()), isTrue);
    expect(t.daysOverdue(DateTime.now()), 0);
  });

  test('seed math: toilet seed is overdue by 1, counters seed by 2', () {
    final toilet = CleanTask('4', 'r1', 'Clean the toilet', 4,
        DateTime.now().subtract(const Duration(days: 5)));
    expect(toilet.daysOverdue(DateTime.now()), 1);
    final counters = CleanTask('5', 'r1', 'Wipe counters & stove', 2,
        DateTime.now().subtract(const Duration(days: 4)));
    expect(counters.daysOverdue(DateTime.now()), 2);
  });

  testWidgets('onboarding opens on page 1 with Skip and Next',
      (tester) async {
    await tester.pumpWidget(
        MaterialApp(home: OnboardingScreen(store: Store())));
    expect(find.text('What needs cleaning today?'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);
    expect(find.text('Next'), findsOneWidget);
  });

  testWidgets('big Add task button shows on Today, hides on Settings',
      (tester) async {
    await tester
        .pumpWidget(MaterialApp(home: HomeScreen(store: Store())));
    expect(find.text('Add task'), findsOneWidget);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Add task'), findsNothing);
  });
}
