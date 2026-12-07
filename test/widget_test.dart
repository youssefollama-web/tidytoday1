import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tidytoday/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  // Calendar projection: a task falls due on every day that is a whole
  // number of intervals away from its next due date…
  test('calendar projection: due days are whole intervals from next due',
      () {
    // Last done 1 Dec with a 7-day interval -> next due 8 Dec.
    final t = CleanTask('p1', 'r1', 'Weekly task', 7, DateTime(2026, 12, 1));
    expect(t.nextDue, DateTime(2026, 12, 8));
    expect(t.isDueOn(DateTime(2026, 12, 8)), isTrue); // the day itself
    expect(t.isDueOn(DateTime(2026, 12, 15)), isTrue); // one interval on
    expect(t.isDueOn(DateTime(2026, 12, 29)), isTrue); // three intervals on
    expect(t.isDueOn(DateTime(2026, 12, 9)), isFalse);
    expect(t.isDueOn(DateTime(2026, 12, 7)), isFalse);
  });

  // …in both directions, so earlier days of the month are populated too.
  test('calendar projection: past days project backwards from next due',
      () {
    final t = CleanTask('p2', 'r1', 'Weekly task', 7, DateTime(2026, 12, 1));
    expect(t.isDueOn(DateTime(2026, 12, 1)), isTrue); // one interval back
    expect(t.isDueOn(DateTime(2026, 11, 24)), isTrue); // two intervals back
    expect(t.isDueOn(DateTime(2026, 11, 30)), isFalse);
    expect(t.isDueOn(DateTime(2026, 12, 2)), isFalse);
  });

  test('store projects tasks onto a day and counts a day\'s waiting tasks',
      () {
    final store = Store();
    store.rooms = [Room('r1', 'Kitchen')];
    // Next due 4 Dec (every 3 days) and 31 Dec (every 30 days).
    final a = CleanTask('a', 'r1', 'Every 3 days', 3, DateTime(2026, 12, 1));
    final b = CleanTask('b', 'r1', 'Monthly', 30, DateTime(2026, 12, 1));
    store.tasks = [a, b];
    expect(store.tasksDueOn(DateTime(2026, 12, 4)).map((t) => t.id), ['a']);
    expect(store.tasksDueOn(DateTime(2026, 12, 7)).map((t) => t.id), ['a']);
    expect(store.tasksDueOn(DateTime(2026, 12, 5)), isEmpty);
    expect(
        store.tasksDueOn(DateTime(2026, 12, 31)).map((t) => t.id), ['a', 'b']);
    // The reminder's count: nothing waits before the first due date,
    // then every task whose due date has arrived is waiting.
    expect(store.dueCountOn(DateTime(2026, 12, 3)), 0);
    expect(store.dueCountOn(DateTime(2026, 12, 4)), 1);
    expect(store.dueCountOn(DateTime(2026, 12, 30)), 1);
    expect(store.dueCountOn(DateTime(2026, 12, 31)), 2);
  });

  test('next reminder is today before the chosen time, tomorrow after',
      () {
    final store = Store();
    store.reminderHour = 9;
    store.reminderMinute = 30;
    expect(store.nextReminderAt(DateTime(2026, 12, 7, 8, 0)),
        DateTime(2026, 12, 7, 9, 30));
    // Exactly at the chosen time counts as passed — fire tomorrow.
    expect(store.nextReminderAt(DateTime(2026, 12, 7, 9, 30)),
        DateTime(2026, 12, 8, 9, 30));
    expect(store.nextReminderAt(DateTime(2026, 12, 7, 21, 5)),
        DateTime(2026, 12, 8, 9, 30));
  });

  test('reminder text counts the waiting tasks', () {
    expect(reminderBodyText(0), contains('only takes a minute'));
    expect(reminderBodyText(1), '1 task needs cleaning today.');
    expect(reminderBodyText(4), '4 tasks need cleaning today.');
  });

  test('upcoming groups tasks by when they are due', () {
    final store = Store();
    store.rooms = [Room('r1', 'Kitchen')];
    final now = DateTime.now();
    CleanTask task(String id, int interval, int daysAgo) => CleanTask(
        id, 'r1', id, interval, now.subtract(Duration(days: daysAgo)));
    store.tasks = [
      task('overdue', 2, 5), // 3 days overdue
      task('today', 3, 3), // due today
      task('tomorrow', 7, 6), // due tomorrow
      task('nextWeek', 7, 2), // due in 5 days
      task('later', 30, 1), // due in 29 days
    ];
    final groups = store.upcomingGroups(now);
    expect(groups.map((g) => g.$1),
        ['Overdue', 'Today', 'Tomorrow', 'Next 7 days', 'Later']);
    expect(groups[0].$2.single.name, 'overdue');
    expect(groups[1].$2.single.name, 'today');
    expect(groups[2].$2.single.name, 'tomorrow');
    expect(groups[3].$2.single.name, 'nextWeek');
    expect(groups[4].$2.single.name, 'later');
  });

  test('today progress counts completions plus what is still due',
      () async {
    SharedPreferences.setMockInitialValues({});
    final store = Store();
    store.rooms = [Room('r1', 'Kitchen')];
    final now = DateTime.now();
    final trash = CleanTask('t1', 'r1', 'Take out the trash', 3,
        now.subtract(const Duration(days: 3)));
    final sink = CleanTask('t2', 'r1', 'Clean the sink', 3,
        now.subtract(const Duration(days: 4)));
    store.tasks = [trash, sink];
    expect(store.completedTodayCount(now), 0);
    expect(store.dueTodayTotal(now), 2);
    await store.markDone(trash);
    final after = DateTime.now();
    expect(store.completedTodayCount(after), 1);
    // Total stays 2: one done, one still due.
    expect(store.dueTodayTotal(after), 2);
    expect(store.dueTasks(after).single.name, 'Clean the sink');
  });

  test('reset restores starter home; erase returns to first run', () async {
    SharedPreferences.setMockInitialValues({});
    final store = Store();
    await store.load(); // first run: seeds
    expect(store.rooms.length, 5);
    // The shipped seed actually holds 23 tasks (7+5+3+4+4), not 22.
    expect(store.tasks.length, 23);
    expect(store.onboardingSeen, isFalse);
    await store.markOnboardingSeen();
    await store.addRoom('Garage');
    expect(store.rooms.length, 6);

    await store.resetToStarterHome();
    expect(store.rooms.length, 5);
    expect(store.tasks.length, 23);
    expect(store.onboardingSeen, isTrue); // settings survive a reset

    await store.eraseEverything();
    expect(store.onboardingSeen, isFalse); // onboarding will show again
    expect(store.rooms.length, 5); // starter home re-seeded in memory
    expect(store.tasks.length, 23);
    final prefs = await SharedPreferences.getInstance();
    // Nothing is persisted until the fresh onboarding is finished.
    expect(prefs.getString('tidy_state_v1'), isNull);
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

  testWidgets('four tabs exist and Add task also shows on Upcoming',
      (tester) async {
    await tester
        .pumpWidget(MaterialApp(home: HomeScreen(store: Store())));
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('My Home'), findsOneWidget);
    expect(find.text('Upcoming'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    await tester.tap(find.text('Upcoming'));
    await tester.pumpAndSettle();
    expect(find.text('Add task'), findsOneWidget);
    expect(find.text('No tasks yet'), findsOneWidget);
  });

  testWidgets('settings shows the reminder switch and time', (tester) async {
    await tester
        .pumpWidget(MaterialApp(home: SettingsTab(store: Store())));
    expect(find.text('Daily reminder'), findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);
    expect(find.text('Reminder time'), findsOneWidget);
    expect(find.text('9:00 AM'), findsOneWidget);
  });

  testWidgets('upcoming calendar shows the month and the selected day',
      (tester) async {
    final store = Store();
    store.rooms = [Room('r1', 'Kitchen')];
    final now = DateTime.now();
    store.tasks = [
      CleanTask('c1', 'r1', 'Mop the floor', 7,
          now.subtract(const Duration(days: 7))), // due today
    ];
    await tester.pumpWidget(MaterialApp(home: UpcomingTab(store: store)));
    expect(find.text('List'), findsOneWidget);
    await tester.tap(find.text('Calendar'));
    await tester.pumpAndSettle();
    expect(find.text(monthTitle(now)), findsOneWidget);
    // Today starts selected, with its due task listed underneath.
    expect(find.text(dayTitle(now)), findsOneWidget);
    expect(find.text('Mop the floor'), findsOneWidget);
  });
}
