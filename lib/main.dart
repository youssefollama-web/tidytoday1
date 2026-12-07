// TidyToday — a solo cleaning schedule app.
// "What needs cleaning today?" — no account, no sync, reminders always free.
import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

final FlutterLocalNotificationsPlugin notifications =
    FlutterLocalNotificationsPlugin();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
  const iosInit = DarwinInitializationSettings(
    requestAlertPermission: false,
    requestBadgePermission: false,
    requestSoundPermission: false,
  );
  if (!kIsWeb) {
    try {
      await notifications.initialize(
          const InitializationSettings(android: androidInit, iOS: iosInit));
    } catch (_) {
      // Notifications are a bonus, never a blocker (e.g. desktop test builds).
    }
  }
  runApp(const TidyApp());
}

// ---------------------------------------------------------------- brand

/// TidyToday brand palette: deep teal + warm coral on clean neutrals.
/// Light and dark schemes are both derived from the same seed so the
/// app feels like one product in either mode.
const Color kBrandTeal = Color(0xFF0F766E);
const Color kBrandCoral = Color(0xFFFF7A59);
const Color kBrandSand = Color(0xFFF6F3EC);

ThemeData _tidyTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(
    seedColor: kBrandTeal,
    brightness: brightness,
    secondary: kBrandCoral,
  );
  final base = ThemeData(colorScheme: scheme, useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor:
        brightness == Brightness.light ? const Color(0xFFF7F8F7) : null,
    appBarTheme: AppBarTheme(
      centerTitle: false,
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      iconTheme: IconThemeData(color: scheme.onSurface),
      titleTextStyle: TextStyle(
          color: scheme.onSurface, fontSize: 20, fontWeight: FontWeight.w800),
    ),
    cardTheme: CardTheme(
      elevation: 0,
      // v3: softer Base44-inspired cards — no border, bigger radius, a
      // clean white surface on light mode so cards float on the page.
      color: brightness == Brightness.light
          ? Colors.white
          : scheme.surfaceContainerLow,
      margin: const EdgeInsets.symmetric(vertical: 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      labelTextStyle: WidgetStateProperty.all(
          const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      side: BorderSide.none,
      labelStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
      padding: const EdgeInsets.symmetric(horizontal: 4),
    ),
  );
}

/// Icon + colour for a room, matched by name so user-added rooms with
/// common names get a sensible look too.
(IconData, Color) roomVisual(String name) {
  final n = name.toLowerCase();
  if (n.contains('kitchen')) return (Icons.kitchen, const Color(0xFFE86A33));
  if (n.contains('bath')) return (Icons.shower, const Color(0xFF2D9CDB));
  if (n.contains('bed')) return (Icons.bed, const Color(0xFF7C6BD9));
  if (n.contains('living') || n.contains('lounge')) {
    return (Icons.chair, const Color(0xFF3F9E4D));
  }
  if (n.contains('office')) return (Icons.desk, const Color(0xFFB07D2B));
  if (n.contains('whole') || n.contains('home') || n.contains('house')) {
    return (Icons.home, kBrandTeal);
  }
  return (Icons.meeting_room, const Color(0xFF64748B));
}

// ---------------------------------------------------------------- models

class Room {
  final String id;
  String name;
  Room(this.id, this.name);
  Map<String, dynamic> toJson() => {'id': id, 'name': name};
  factory Room.fromJson(Map<String, dynamic> j) => Room(j['id'], j['name']);
}

class CleanTask {
  final String id;
  final String roomId;
  String name;
  int intervalDays;
  DateTime? lastDone;
  CleanTask(this.id, this.roomId, this.name, this.intervalDays, this.lastDone);

  DateTime get nextDue =>
      (lastDone ?? DateTime.now()).add(Duration(days: intervalDays));
  int daysOverdue(DateTime now) =>
      DateUtils.dateOnly(now).difference(DateUtils.dateOnly(nextDue)).inDays;
  bool isDue(DateTime now) => daysOverdue(now) >= 0;

  Map<String, dynamic> toJson() => {
        'id': id,
        'roomId': roomId,
        'name': name,
        'intervalDays': intervalDays,
        'lastDone': lastDone?.toIso8601String(),
      };
  factory CleanTask.fromJson(Map<String, dynamic> j) => CleanTask(
        j['id'],
        j['roomId'],
        j['name'],
        j['intervalDays'],
        j['lastDone'] == null ? null : DateTime.parse(j['lastDone']),
      );
}

// ---------------------------------------------------------------- store

class Store extends ChangeNotifier {
  List<Room> rooms = [];
  List<CleanTask> tasks = [];
  Set<String> completionDays = {}; // 'yyyy-mm-dd' days with >=1 completion
  // 'yyyy-mm-dd' -> ids of tasks completed that day. Only today's entry
  // is read (for the Today progress count); older entries are pruned.
  Map<String, List<String>> completionLog = {};
  int totalCompletions = 0;
  bool isPro = false;
  int reminderHour = 9;
  String themeChoice = 'system'; // 'system' | 'light' | 'dark'
  bool ratingPromptShown = false;
  bool onboardingSeen = false;
  bool loaded = false;
  int _seq = 0;

  ThemeMode get themeMode => switch (themeChoice) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };

  String _newId() => '${DateTime.now().microsecondsSinceEpoch}-${_seq++}';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('tidy_state_v1');
    if (raw == null) {
      _seed();
      await save();
    } else {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      rooms = (j['rooms'] as List).map((e) => Room.fromJson(e)).toList();
      tasks = (j['tasks'] as List).map((e) => CleanTask.fromJson(e)).toList();
      completionDays = (j['completionDays'] as List).cast<String>().toSet();
      final rawLog = j['completionLog'];
      if (rawLog is Map) {
        completionLog = rawLog.map((k, v) =>
            MapEntry(k as String, (v as List).cast<String>()));
      }
      totalCompletions = j['totalCompletions'] ?? 0;
      isPro = j['isPro'] ?? false;
      reminderHour = j['reminderHour'] ?? 9;
      themeChoice = j['themeChoice'] ?? 'system';
      ratingPromptShown = j['ratingPromptShown'] ?? false;
      onboardingSeen = j['onboardingSeen'] ?? false;
    }
    loaded = true;
    notifyListeners();
    await scheduleReminder();
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'tidy_state_v1',
        jsonEncode({
          'rooms': rooms.map((e) => e.toJson()).toList(),
          'tasks': tasks.map((e) => e.toJson()).toList(),
          'completionDays': completionDays.toList(),
          'completionLog': completionLog,
          'totalCompletions': totalCompletions,
          'isPro': isPro,
          'reminderHour': reminderHour,
          'themeChoice': themeChoice,
          'ratingPromptShown': ratingPromptShown,
          'onboardingSeen': onboardingSeen,
        }));
  }

  void _seed() {
    final seed = <String, List<(String, int)>>{
      'Kitchen': [
        ('Wipe counters & stove', 2),
        ('Clean the sink', 3),
        ('Take out the trash', 3),
        ('Mop the floor', 7),
        ('Clean the microwave', 7),
        ('Clean the fridge', 30),
        ('Clean the oven', 30),
      ],
      'Bathroom': [
        ('Clean the toilet', 4),
        ('Wipe mirror & sink', 4),
        ('Scrub shower / tub', 7),
        ('Mop the floor', 7),
        ('Wash towels & bath mat', 7),
      ],
      'Bedroom': [
        ('Change bed sheets', 7),
        ('Dust surfaces', 7),
        ('Vacuum the floor', 7),
      ],
      'Living Room': [
        ('Tidy & declutter', 3),
        ('Vacuum / sweep', 5),
        ('Dust shelves & TV', 7),
        ('Mop hard floors', 7),
      ],
      'Whole Home': [
        ('Do laundry', 4),
        ('Vacuum hallway & stairs', 7),
        ('Clean windows', 30),
        ('Clean door handles & switches', 14),
      ],
    };
    // First-run dates are set by hand for a handful of tasks so the app
    // opens alive — a few things due today, a couple already overdue —
    // instead of an empty "All caught up!" screen. The value is how many
    // days ago the task was last done: equal to its interval = due today,
    // more than its interval = overdue by the difference.
    const firstRunBack = <String, int>{
      'Take out the trash': 3, // every 3 days -> due today
      'Clean the sink': 3, // every 3 days -> due today
      'Tidy & declutter': 3, // every 3 days -> due today
      'Clean the toilet': 5, // every 4 days -> 1 day overdue
      'Wipe counters & stove': 4, // every 2 days -> 2 days overdue
    };
    // Every other task is staggered into the future, as if last done a
    // fraction of its interval ago, so the whole home is not due at once.
    var i = 0;
    seed.forEach((roomName, roomTasks) {
      final room = Room(_newId(), roomName);
      rooms.add(room);
      for (final (name, days) in roomTasks) {
        final back = firstRunBack[name] ?? (i * 3) % days;
        tasks.add(CleanTask(_newId(), room.id, name, days,
            DateTime.now().subtract(Duration(days: back))));
        i++;
      }
    });
  }

  List<CleanTask> dueTasks(DateTime now) {
    final due = tasks.where((t) => t.isDue(now)).toList();
    due.sort((a, b) => b.daysOverdue(now).compareTo(a.daysOverdue(now)));
    return due;
  }

  String roomName(String id) =>
      rooms.firstWhere((r) => r.id == id, orElse: () => Room('', '')).name;

  String _dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> markDone(CleanTask t) async {
    final now = DateTime.now();
    t.lastDone = now;
    totalCompletions++;
    final key = _dayKey(now);
    completionDays.add(key);
    // Remember which tasks were finished today so the Today hero can
    // show "X of Y done today" even after a restart. Past days are
    // pruned — only today's entry is ever read.
    final todays = completionLog.putIfAbsent(key, () => []);
    if (!todays.contains(t.id)) todays.add(t.id);
    completionLog.removeWhere((k, _) => k != key);
    await save();
    notifyListeners();
    await scheduleReminder();
  }

  /// Tasks completed today that still exist (a task deleted after being
  /// completed no longer counts toward today's progress).
  int completedTodayCount(DateTime now) {
    final ids = completionLog[_dayKey(now)] ?? const <String>[];
    final existing = tasks.map((t) => t.id).toSet();
    return ids.where(existing.contains).length;
  }

  /// Everything that was on today's plate: what is still due plus what
  /// has already been completed today.
  int dueTodayTotal(DateTime now) =>
      completedTodayCount(now) + dueTasks(now).length;

  /// Tasks grouped for the Upcoming tab, in display order. Only
  /// non-empty groups come back; inside a group, most urgent first.
  List<(String, List<CleanTask>)> upcomingGroups(DateTime now) {
    final sorted = [...tasks]
      ..sort((a, b) => b.daysOverdue(now).compareTo(a.daysOverdue(now)));
    final groups = <String, List<CleanTask>>{
      'Overdue': [],
      'Today': [],
      'Tomorrow': [],
      'Next 7 days': [],
      'Later': [],
    };
    for (final t in sorted) {
      final od = t.daysOverdue(now);
      final key = od > 0
          ? 'Overdue'
          : od == 0
              ? 'Today'
              : od == -1
                  ? 'Tomorrow'
                  : od >= -7
                      ? 'Next 7 days'
                      : 'Later';
      groups[key]!.add(t);
    }
    return [
      for (final e in groups.entries)
        if (e.value.isNotEmpty) (e.key, e.value)
    ];
  }

  /// Restore the seeded starter home (5 rooms, 22 tasks) and clear the
  /// completion history that belonged to the old home. Settings (theme,
  /// Pro, onboarding) are kept.
  Future<void> resetToStarterHome() async {
    rooms = [];
    tasks = [];
    completionDays = {};
    completionLog = {};
    totalCompletions = 0;
    _seed();
    await save();
    notifyListeners();
    await scheduleReminder();
  }

  /// Wipe everything: the saved state is deleted and the store returns
  /// to first-run defaults, so the app shows onboarding again. The
  /// starter home is re-seeded in memory (exactly what a fresh install
  /// loads) and is only persisted once onboarding is finished.
  Future<void> eraseEverything() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('tidy_state_v1');
    rooms = [];
    tasks = [];
    completionDays = {};
    completionLog = {};
    totalCompletions = 0;
    isPro = false;
    reminderHour = 9;
    themeChoice = 'system';
    ratingPromptShown = false;
    onboardingSeen = false;
    _seed();
    notifyListeners();
    await scheduleReminder();
  }

  int get streak {
    var s = 0;
    var day = DateTime.now();
    bool has(DateTime d) => completionDays.contains(_dayKey(d));
    if (!has(day)) day = day.subtract(const Duration(days: 1));
    while (has(day)) {
      s++;
      day = day.subtract(const Duration(days: 1));
    }
    return s;
  }

  Future<void> addTask(String roomId, String name, int days) async {
    tasks.add(CleanTask(_newId(), roomId, name, days,
        DateTime.now().subtract(Duration(days: days))));
    await save();
    notifyListeners();
  }

  Future<void> deleteTask(CleanTask t) async {
    tasks.removeWhere((e) => e.id == t.id);
    await save();
    notifyListeners();
  }

  Future<void> addRoom(String name) async {
    rooms.add(Room(_newId(), name));
    await save();
    notifyListeners();
  }

  Future<void> deleteRoom(Room room) async {
    rooms.removeWhere((r) => r.id == room.id);
    tasks.removeWhere((t) => t.roomId == room.id);
    await save();
    notifyListeners();
    await scheduleReminder();
  }

  Future<void> setPro(bool v) async {
    isPro = v;
    await save();
    notifyListeners();
  }

  Future<void> markOnboardingSeen() async {
    onboardingSeen = true;
    await save();
    notifyListeners();
  }

  Future<void> markRatingPromptShown() async {
    ratingPromptShown = true;
    await save();
    notifyListeners();
  }

  Future<void> setThemeChoice(String choice) async {
    themeChoice = choice;
    await save();
    notifyListeners();
  }

  Future<void> setReminderHour(int h) async {
    reminderHour = h;
    await save();
    notifyListeners();
    await scheduleReminder();
  }

  Future<void> scheduleReminder() async {
    if (kIsWeb) return;
    // Daily reminder, re-registered on every app open and completion so the
    // task count in the text stays fresh. (Hour-exact scheduling via
    // zonedSchedule + device timezone is on the pre-launch list.)
    try {
      await notifications.cancel(2);
    } catch (_) {
      return;
    }
    final dueCount = dueTasks(DateTime.now()).length;
    await notifications.periodicallyShow(
      2,
      'TidyToday',
      dueCount > 0
          ? 'You have $dueCount cleaning task${dueCount == 1 ? '' : 's'} waiting today.'
          : 'Check what needs cleaning today — it only takes a minute.',
      RepeatInterval.daily,
      const NotificationDetails(
        android: AndroidNotificationDetails('daily', 'Daily reminder',
            importance: Importance.defaultImportance),
        iOS: DarwinNotificationDetails(),
      ),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    );
  }
}

// ---------------------------------------------------------------- app

class TidyApp extends StatefulWidget {
  const TidyApp({super.key});
  @override
  State<TidyApp> createState() => _TidyAppState();
}

class _TidyAppState extends State<TidyApp> {
  final store = Store();
  @override
  void initState() {
    super.initState();
    store.load();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) => MaterialApp(
        title: 'TidyToday',
        debugShowCheckedModeBanner: false,
        theme: _tidyTheme(Brightness.light),
        darkTheme: _tidyTheme(Brightness.dark),
        themeMode: store.themeMode,
        home: !store.loaded
            ? const Scaffold(body: Center(child: CircularProgressIndicator()))
            : store.onboardingSeen
                ? HomeScreen(store: store)
                : OnboardingScreen(store: store),
      ),
    );
  }
}

class HomeScreen extends StatefulWidget {
  final Store store;
  const HomeScreen({super.key, required this.store});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int tab = 0;
  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final pages = [
      TodayTab(store: store),
      RoomsTab(store: store),
      UpcomingTab(store: store),
      SettingsTab(store: store),
    ];
    return Scaffold(
      body: pages[tab],
      // One big, obvious way in: the same Add button on Today, My Home
      // and Upcoming — everywhere except Settings.
      floatingActionButton: tab == 3
          ? null
          : FloatingActionButton.extended(
              onPressed: () => showAddTaskDialog(context, store),
              backgroundColor: kBrandCoral,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text('Add task',
                  style: TextStyle(fontWeight: FontWeight.w800)),
            ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(
              icon: Icon(Icons.today_outlined),
              selectedIcon: Icon(Icons.today),
              label: 'Today'),
          NavigationDestination(
              icon: Icon(Icons.home_work_outlined),
              selectedIcon: Icon(Icons.home_work),
              label: 'My Home'),
          NavigationDestination(
              icon: Icon(Icons.upcoming_outlined),
              selectedIcon: Icon(Icons.upcoming),
              label: 'Upcoming'),
          NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings),
              label: 'Settings'),
        ],
      ),
    );
  }
}

/// The one add-task flow, shared by the big + button (Today and My Home)
/// and by each room's add icon in My Home. [initialRoomId] preselects a
/// room; without it the picker starts on the first room.
Future<void> showAddTaskDialog(BuildContext context, Store store,
    {String? initialRoomId}) async {
  if (store.rooms.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Add a room first — you will find it in My Home.')));
    return;
  }
  final ctrl = TextEditingController();
  var roomId = initialRoomId ?? store.rooms.first.id;
  var days = 7;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setS) => AlertDialog(
        title: const Text('Add a cleaning task'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<String>(
            value: roomId,
            decoration: const InputDecoration(labelText: 'Room'),
            items: store.rooms
                .map((r) =>
                    DropdownMenuItem(value: r.id, child: Text(r.name)))
                .toList(),
            onChanged: (v) => setS(() => roomId = v ?? roomId),
          ),
          TextField(
              controller: ctrl,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Task name')),
          const SizedBox(height: 16),
          // Repeat interval: quick chips for the common rhythms plus a
          // −/+ stepper for any value from 1 to 90 days. Both controls
          // drive the same [days] value, so they always stay in sync.
          Row(children: [
            const Text('Repeat every'),
            const Spacer(),
            IconButton(
              icon: const Icon(Icons.remove_circle_outline),
              onPressed:
                  days > 1 ? () => setS(() => days--) : null,
            ),
            SizedBox(
              width: 64,
              child: Text('$days day${days == 1 ? '' : 's'}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
            IconButton(
              icon: const Icon(Icons.add_circle_outline),
              onPressed:
                  days < 90 ? () => setS(() => days++) : null,
            ),
          ]),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            children: [
              for (final d in [1, 3, 7, 14, 30, 60, 90])
                ChoiceChip(
                  label: Text('${d}d'),
                  selected: days == d,
                  onSelected: (_) => setS(() => days = d),
                ),
            ],
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Add')),
        ],
      ),
    ),
  );
  if (ok == true && ctrl.text.trim().isNotEmpty) {
    await store.addTask(roomId, ctrl.text.trim(), days);
  }
}

// ---------------------------------------------------------------- onboarding

/// First-run walkthrough, shown once (Store.onboardingSeen). Three
/// swipeable pages that teach the whole app: the Today list, the repeating
/// schedule with free reminders, and the big + button.
class OnboardingScreen extends StatefulWidget {
  final Store store;
  const OnboardingScreen({super.key, required this.store});
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _controller = PageController();
  int _page = 0;

  static const _pages = <(IconData, String, String)>[
    (
      Icons.cleaning_services,
      'What needs cleaning today?',
      'Today shows only what\'s due. Tap Done when you\'ve cleaned it — that\'s it.',
    ),
    (
      Icons.notifications_active_outlined,
      'It repeats on your schedule',
      'Every task has its own rhythm — every 2 days, weekly, monthly. TidyToday reminds you, and reminders are free, forever.',
    ),
    (
      Icons.add_task,
      'Make it yours',
      'Add your rooms and tasks with the big + button, and set each one to repeat as often as you like.',
    ),
  ];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _finish() => widget.store.markOnboardingSeen();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final last = _page == _pages.length - 1;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: PageView.builder(
                controller: _controller,
                itemCount: _pages.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (context, i) {
                  final (icon, title, body) = _pages[i];
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(28),
                          decoration: const BoxDecoration(
                            color: kBrandTeal,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(icon, size: 56, color: Colors.white),
                        ),
                        const SizedBox(height: 28),
                        Text(title,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                fontSize: 24, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 12),
                        Text(body,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 16,
                                height: 1.4,
                                color: scheme.onSurfaceVariant)),
                      ],
                    ),
                  );
                },
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < _pages.length; i++)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 250),
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    width: i == _page ? 22 : 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: i == _page ? kBrandCoral : scheme.outlineVariant,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: _finish,
                    child: const Text('Skip'),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: kBrandCoral,
                        foregroundColor: Colors.white),
                    onPressed: last
                        ? _finish
                        : () => _controller.nextPage(
                            duration: const Duration(milliseconds: 300),
                            curve: Curves.easeOut),
                    child: Text(last ? 'Get started' : 'Next'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Small pill that says where a task stands: overdue, due today, in N days.
class StatusChip extends StatelessWidget {
  final int daysOverdue;
  const StatusChip({super.key, required this.daysOverdue});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final (String label, Color bg, Color fg) = daysOverdue > 0
        ? (
            '$daysOverdue day${daysOverdue == 1 ? '' : 's'} overdue',
            dark ? const Color(0xFF5A2320) : const Color(0xFFFCE8E2),
            dark ? const Color(0xFFFFB4A8) : const Color(0xFFB3261E)
          )
        : daysOverdue == 0
            ? (
                'Due today',
                dark ? const Color(0xFF574A12) : const Color(0xFFFDF3D3),
                dark ? const Color(0xFFFFE082) : const Color(0xFF8A6D00)
              )
            : (
                'Due in ${-daysOverdue} day${daysOverdue == -1 ? '' : 's'}',
                dark ? const Color(0xFF14423C) : const Color(0xFFE6F2ED),
                dark ? const Color(0xFF8FE3D0) : const Color(0xFF0B5B52)
              );
    return Chip(
      label: Text(label),
      backgroundColor: bg,
      labelStyle: TextStyle(color: fg, fontSize: 11, fontWeight: FontWeight.w700),
      visualDensity: VisualDensity.compact,
    );
  }
}

// ---------------------------------------------------------------- today

/// "MONDAY 7 DECEMBER" — the date line at the top of the Today tab.
String todayLabel(DateTime d) {
  const weekdays = [
    'MONDAY', 'TUESDAY', 'WEDNESDAY', 'THURSDAY', 'FRIDAY', 'SATURDAY',
    'SUNDAY'
  ];
  const months = [
    'JANUARY', 'FEBRUARY', 'MARCH', 'APRIL', 'MAY', 'JUNE', 'JULY',
    'AUGUST', 'SEPTEMBER', 'OCTOBER', 'NOVEMBER', 'DECEMBER'
  ];
  return '${weekdays[d.weekday - 1]} ${d.day} ${months[d.month - 1]}';
}

/// Mark a task done, confirm with a snackbar, and — once, after the 7th
/// completed task — ask for a rating. Shared by Today and Upcoming.
Future<void> completeTask(
    BuildContext context, Store store, CleanTask t) async {
  await store.markDone(t);
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Done — ${t.name}. Nice work!')));
  // One-time rating ask, after the 7th completed task — the moment the
  // habit has actually formed.
  if (store.totalCompletions == 7 && !store.ratingPromptShown) {
    await store.markRatingPromptShown();
    if (context.mounted) {
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.favorite, color: kBrandCoral, size: 36),
          title: const Text('Enjoying TidyToday?'),
          content: const Text(
              'You have kept your home on schedule for 7 tasks. A quick rating helps other busy people find the app.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('Not yet')),
            FilledButton(
                onPressed: () {
                  Navigator.pop(c);
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                      content: Text(
                          'Thank you! Ratings open when the app is live in the store.')));
                },
                child: const Text('Rate it')),
          ],
        ),
      );
    }
  }
}

class TodayTab extends StatelessWidget {
  final Store store;
  const TodayTab({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final due = store.dueTasks(now);
    final scheme = Theme.of(context).colorScheme;
    final doneToday = store.completedTodayCount(now);
    final totalToday = store.dueTodayTotal(now);
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: kBrandTeal,
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.cleaning_services,
                color: Colors.white, size: 18),
          ),
          const SizedBox(width: 10),
          const Text('TidyToday'),
        ]),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 10),
            child: Text(
              todayLabel(now),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.4,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          // Gradient hero with the three numbers that matter.
          Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              gradient: const LinearGradient(
                colors: [Color(0xFF0F766E), Color(0xFF0B5B52)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('What needs cleaning today?',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(
                  due.isEmpty
                      ? 'Nothing at all — your home is on schedule.'
                      : 'One tap when it is done. Small steps, calm home.',
                  style: TextStyle(color: Colors.white.withOpacity(0.85)),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _heroStat('${due.length}', 'due today'),
                    _heroStat('${store.streak}', 'day streak'),
                    _heroStat('${store.totalCompletions}', 'tasks done'),
                  ],
                ),
                if (totalToday > 0) ...[
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('$doneToday of $totalToday done today',
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700)),
                      Text(
                          '${(doneToday * 100 / totalToday).round()}%',
                          style: TextStyle(
                              color: Colors.white.withOpacity(0.85),
                              fontWeight: FontWeight.w700)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: doneToday / totalToday,
                      minHeight: 6,
                      backgroundColor: Colors.white.withOpacity(0.25),
                      valueColor:
                          const AlwaysStoppedAnimation<Color>(Colors.white),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (due.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(children: [
                  Icon(Icons.celebration, size: 44, color: scheme.primary),
                  const SizedBox(height: 10),
                  const Text('All caught up!',
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  const Text('Nothing is due today. Enjoy your clean home.'),
                ]),
              ),
            ),
          ...due.map((t) {
            final od = t.daysOverdue(now);
            final (icon, color) = roomVisual(store.roomName(t.roomId));
            return Card(
              child: ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                leading: CircleAvatar(
                  radius: 22,
                  backgroundColor: color.withOpacity(0.15),
                  child: Icon(icon, color: color),
                ),
                title: Text(t.name,
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(children: [
                    StatusChip(daysOverdue: od),
                    const SizedBox(width: 8),
                    // Room name only — the chip already says when it is
                    // due, and "Kitchen · every 3 days" truncated badly.
                    Flexible(
                      child: Text(store.roomName(t.roomId),
                          overflow: TextOverflow.ellipsis),
                    ),
                  ]),
                ),
                trailing: FilledButton(
                  onPressed: () => completeTask(context, store, t),
                  child: const Text('Done'),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _heroStat(String v, String label) => Column(children: [
        Text(v,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.w800)),
        Text(label, style: TextStyle(color: Colors.white.withOpacity(0.85))),
      ]);
}

// ---------------------------------------------------------------- upcoming

/// Every task, grouped by when it is due: Overdue / Today / Tomorrow /
/// Next 7 days / Later. Due and overdue rows get a Done button, so this
/// tab doubles as a catch-up list.
class UpcomingTab extends StatelessWidget {
  final Store store;
  const UpcomingTab({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final groups = store.upcomingGroups(now);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Upcoming')),
      body: store.tasks.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(20),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.event_note_outlined,
                            size: 44, color: scheme.primary),
                        const SizedBox(height: 10),
                        const Text('No tasks yet',
                            style: TextStyle(
                                fontSize: 17, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 4),
                        const Text(
                            'Tap the big + Add task button to create your first one.',
                            textAlign: TextAlign.center),
                      ]),
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              children: [
                for (final (label, groupTasks) in groups) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 18, 2, 6),
                    child: Text(label,
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w800)),
                  ),
                  for (final t in groupTasks) _row(context, t, now),
                ],
                const SizedBox(height: 24),
              ],
            ),
    );
  }

  Widget _row(BuildContext context, CleanTask t, DateTime now) {
    final od = t.daysOverdue(now);
    final (icon, color) = roomVisual(store.roomName(t.roomId));
    return Card(
      child: ListTile(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: CircleAvatar(
          radius: 22,
          backgroundColor: color.withOpacity(0.15),
          child: Icon(icon, color: color),
        ),
        title:
            Text(t.name, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            StatusChip(daysOverdue: od),
            const SizedBox(width: 8),
            Flexible(
              child: Text(store.roomName(t.roomId),
                  overflow: TextOverflow.ellipsis),
            ),
          ]),
        ),
        trailing: od >= 0
            ? FilledButton(
                onPressed: () => completeTask(context, store, t),
                child: const Text('Done'),
              )
            : null,
      ),
    );
  }
}

// ---------------------------------------------------------------- rooms

class RoomsTab extends StatelessWidget {
  final Store store;
  const RoomsTab({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return Scaffold(
      appBar: AppBar(title: const Text('My Home'), actions: [
        IconButton(
          icon: const Icon(Icons.add_home_work),
          tooltip: 'Add room',
          onPressed: () => _addRoom(context),
        ),
      ]),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        children: [
          for (final room in store.rooms) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 16, 2, 6),
              child: Row(children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: roomVisual(room.name).$2.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(roomVisual(room.name).$1,
                      color: roomVisual(room.name).$2, size: 20),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(room.name,
                      style: const TextStyle(
                          fontSize: 17, fontWeight: FontWeight.w800)),
                ),
                Text(
                    '${store.tasks.where((t) => t.roomId == room.id).length} tasks',
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.outline)),
                IconButton(
                  icon: const Icon(Icons.add_task),
                  tooltip: 'Add task',
                  onPressed: () => _addTask(context, room.id),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_sweep_outlined),
                  tooltip: 'Delete room',
                  onPressed: () => _deleteRoom(context, room),
                ),
              ]),
            ),
            ...store.tasks.where((t) => t.roomId == room.id).map((t) {
              final od = t.daysOverdue(now);
              return Card(
                child: ListTile(
                  title: Text(t.name,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(children: [
                      StatusChip(daysOverdue: od),
                      const SizedBox(width: 8),
                      Text('every ${t.intervalDays} days'),
                    ]),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => store.deleteTask(t),
                  ),
                ),
              );
            }),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Future<void> _deleteRoom(BuildContext context, Room room) async {
    final count = store.tasks.where((t) => t.roomId == room.id).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete ${room.name}?'),
        content: Text(
            'This also deletes its $count cleaning task${count == 1 ? '' : 's'}. This cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel')),
          FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(c).colorScheme.error),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true) await store.deleteRoom(room);
  }

  Future<void> _addRoom(BuildContext context) async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Add a room'),
        content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Room name')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(c, ctrl.text.trim()),
              child: const Text('Add')),
        ],
      ),
    );
    if (name != null && name.isNotEmpty) await store.addRoom(name);
  }

  Future<void> _addTask(BuildContext context, String roomId) =>
      showAddTaskDialog(context, store, initialRoomId: roomId);
}

// ---------------------------------------------------------------- settings

class SettingsTab extends StatelessWidget {
  final Store store;
  const SettingsTab({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text('Appearance',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
        ),
        const ListTile(
          leading: Icon(Icons.dark_mode_outlined),
          title: Text('Theme'),
          subtitle: Text('Choose light, dark, or follow your phone'),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                  value: 'system',
                  icon: Icon(Icons.brightness_auto_outlined),
                  label: Text('System')),
              ButtonSegment(
                  value: 'light',
                  icon: Icon(Icons.light_mode_outlined),
                  label: Text('Light')),
              ButtonSegment(
                  value: 'dark',
                  icon: Icon(Icons.dark_mode_outlined),
                  label: Text('Dark')),
            ],
            selected: {store.themeChoice},
            onSelectionChanged: (s) => store.setThemeChoice(s.first),
          ),
        ),
        const Divider(),
        const ListTile(
          leading: Icon(Icons.notifications_active_outlined),
          title: Text('Daily reminder'),
          subtitle: Text(
              'One gentle nudge a day with your task count — always free, never paywalled'),
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.workspace_premium_outlined),
          title: Text(store.isPro ? 'TidyToday Pro is ON' : 'TidyToday Pro'),
          subtitle: Text(store.isPro
              ? 'Thank you for supporting TidyToday.'
              : 'Unlimited rooms & tasks, multiple homes, custom repeats.'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(context,
              MaterialPageRoute(builder: (_) => PaywallScreen(store: store))),
        ),
        const Divider(),
        const ListTile(
          leading: Icon(Icons.lock_outline),
          title: Text('No account. No tracking.'),
          subtitle: Text(
              'Everything stays on your phone. Reminders are free forever — that is the deal.'),
        ),
        const Divider(),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text('Your data',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
        ),
        ListTile(
          leading: const Icon(Icons.restart_alt),
          title: const Text('Reset to starter home'),
          subtitle: const Text(
              'Bring back the original 5 rooms and 23 tasks. Your current rooms, tasks and history are replaced.'),
          onTap: () => _confirmReset(context),
        ),
        ListTile(
          leading: Icon(Icons.delete_forever_outlined,
              color: Theme.of(context).colorScheme.error),
          title: Text('Erase everything',
              style:
                  TextStyle(color: Theme.of(context).colorScheme.error)),
          subtitle: const Text(
              'Delete all rooms, tasks and history from this phone. The app starts again from the welcome screens.'),
          onTap: () => _confirmErase(context),
        ),
        const SizedBox(height: 16),
      ]),
    );
  }

  Future<void> _confirmReset(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Reset to starter home?'),
        content: const Text(
            'Your current rooms and tasks will be replaced by the original starter home — 5 rooms and 23 tasks — and your completion history will be cleared. This cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Reset')),
        ],
      ),
    );
    if (ok == true) {
      await store.resetToStarterHome();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Starter home restored. Welcome back!')));
      }
    }
  }

  Future<void> _confirmErase(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Erase everything?'),
        content: const Text(
            'All rooms, tasks, history and settings stored on this phone will be deleted. The app will start again from the welcome screens, like a fresh install. This cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel')),
          FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(c).colorScheme.error),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Erase')),
        ],
      ),
    );
    if (ok == true) {
      // No snackbar afterwards: erasing flips the app back to the
      // onboarding screens, so this tab is gone by the time it returns.
      await store.eraseEverything();
    }
  }
}

// ---------------------------------------------------------------- paywall

class PaywallScreen extends StatelessWidget {
  final Store store;
  const PaywallScreen({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('TidyToday Pro')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Container(
          padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: const LinearGradient(
              colors: [Color(0xFF0F766E), Color(0xFF0B5B52)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: const Column(children: [
            Icon(Icons.workspace_premium, size: 52, color: Color(0xFFFFC24B)),
            SizedBox(height: 10),
            Text('A calmer home, without limits',
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w800)),
          ]),
        ),
        const SizedBox(height: 16),
        ...const [
          'Unlimited rooms and cleaning tasks',
          'More than one home (house, flat, office)',
          'Custom repeat schedules for every task',
          'Reminders stay free for everyone — Pro is about space, not pressure',
        ].map((f) => ListTile(
              leading:
                  const Icon(Icons.check_circle, color: Color(0xFF0F766E)),
              title: Text(f),
            )),
        const SizedBox(height: 8),
        _plan(context, 'Yearly', '\$19.99 / year',
            '7 days free, then \$19.99/year', true),
        _plan(context, 'Monthly', '\$4.99 / month', 'Flexible, cancel anytime',
            false),
        _plan(context, 'Lifetime', '\$39.99 once', 'Pay once, yours forever',
            false),
        const SizedBox(height: 12),
        const Text(
          'Test build: purchases activate when TidyToday goes live on the App Store.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.grey),
        ),
        TextButton(
          onPressed: () async {
            await store.setPro(true);
            if (context.mounted) Navigator.pop(context);
          },
          child: const Text('Developer test: unlock Pro'),
        ),
      ]),
    );
  }

  Widget _plan(BuildContext context, String name, String price, String sub,
      bool best) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: best ? kBrandTeal : scheme.outlineVariant.withOpacity(0.6),
          width: best ? 2 : 1,
        ),
      ),
      child: ListTile(
        title: Row(children: [
          Text(name, style: const TextStyle(fontWeight: FontWeight.w800)),
          if (best) ...[
            const SizedBox(width: 8),
            const Chip(
              label: Text('BEST VALUE'),
              backgroundColor: kBrandCoral,
              labelStyle: TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w800),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ]),
        subtitle: Text(sub),
        trailing: Text(price,
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
        onTap: () {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content:
                  Text('Purchases are not active in this test build yet.')));
        },
      ),
    );
  }
}
