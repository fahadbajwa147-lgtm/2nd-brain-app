import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:local_auth/local_auth.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:share_plus/share_plus.dart';

final FlutterLocalNotificationsPlugin notifications =
    FlutterLocalNotificationsPlugin();

Future<void> initNotifications() async {
  tzdata.initializeTimeZones();
  tz.setLocalLocation(tz.getLocation('Asia/Karachi'));
  const android = AndroidInitializationSettings('@mipmap/ic_launcher');
  await notifications.initialize(
      settings: const InitializationSettings(android: android),
      onDidReceiveNotificationResponse: _onNotificationAction,
      onDidReceiveBackgroundNotificationResponse: _onNotificationAction);
  await notifications
      .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>()
      ?.requestNotificationsPermission();
  await notifications
      .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>()
      ?.requestExactAlarmsPermission();
}

@pragma('vm:entry-point')
Future<void> _onNotificationAction(NotificationResponse response) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
      'pendingAction', '${response.actionId ?? 'open'}|${response.payload ?? ''}');
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  await initNotifications();
  runApp(const ReminderApp());
}

// ---------- Categories & priority ----------
const categories = ['Personal', 'Work', 'Study', 'Health', 'Bills', 'Other'];
const categoryIcons = {
  'Personal': Icons.person,
  'Work': Icons.work,
  'Study': Icons.school,
  'Health': Icons.favorite,
  'Bills': Icons.receipt_long,
  'Other': Icons.label,
};
const categoryColors = {
  'Personal': Colors.deepPurple,
  'Work': Colors.blue,
  'Study': Colors.orange,
  'Health': Colors.red,
  'Bills': Colors.teal,
  'Other': Colors.grey,
};
const priorities = ['Low', 'Medium', 'High'];
const priorityColors = {
  'Low': Colors.green,
  'Medium': Colors.orange,
  'High': Colors.red,
};

class Reminder {
  String id;
  String title;
  String note;
  int hour;
  int minute;
  String? date;
  List<int> days;
  bool enabled;
  String category;
  String priority;
  bool completed;
  Reminder(
      {required this.id,
      required this.title,
      this.note = '',
      required this.hour,
      required this.minute,
      this.date,
      required this.days,
      this.enabled = true,
      this.category = 'Personal',
      this.priority = 'Medium',
      this.completed = false});

  Map<String, dynamic> toJson() => {
        'id': id, 'title': title, 'note': note, 'hour': hour,
        'minute': minute, 'date': date, 'days': days, 'enabled': enabled,
        'category': category, 'priority': priority, 'completed': completed
      };
  factory Reminder.fromJson(Map<String, dynamic> j) => Reminder(
      id: j['id'],
      title: j['title'],
      note: j['note'] ?? '',
      hour: j['hour'],
      minute: j['minute'],
      date: j['date'],
      days: List<int>.from(j['days'] ?? []),
      enabled: j['enabled'] ?? true,
      category: j['category'] ?? 'Personal',
      priority: j['priority'] ?? 'Medium',
      completed: j['completed'] ?? false);

  int get notifId => id.hashCode.abs() % 100000;

  String get timeText {
    final h = hour % 12 == 0 ? 12 : hour % 12;
    final ap = hour >= 12 ? 'PM' : 'AM';
    return '$h:${minute.toString().padLeft(2, '0')} $ap';
  }

  String get whenText {
    if (date != null) {
      final d = DateTime.parse(date!);
      const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
      return '${d.day} ${months[d.month - 1]} ${d.year}';
    }
    if (days.isEmpty || days.length == 7) return 'Every day';
    const names = ['Mon','Tue','Wed','Thu','Fri','Sat','Sun'];
    final sorted = [...days]..sort();
    return sorted.map((d) => names[d - 1]).join(', ');
  }

  DateTime? nextOccurrence(DateTime now) {
    if (!enabled || completed) return null;
    if (date != null) {
      final d = DateTime.parse(date!);
      final t = DateTime(d.year, d.month, d.day, hour, minute);
      return t.isAfter(now) ? t : null;
    }
    for (int add = 0; add < 8; add++) {
      final d = DateTime(now.year, now.month, now.day + add, hour, minute);
      if (d.isAfter(now) && (days.isEmpty || days.contains(d.weekday))) {
        return d;
      }
    }
    return null;
  }

  bool isToday(DateTime now) {
    final t = nextOccurrence(now);
    return t != null &&
        t.year == now.year && t.month == now.month && t.day == now.day;
  }
}

Future<void> scheduleNotification(Reminder r) async {
  await notifications.cancel(id: r.notifId);
  if (!r.enabled || r.completed) return;
  final next = r.nextOccurrence(DateTime.now());
  if (next == null) return;
  const details = NotificationDetails(
    android: AndroidNotificationDetails('reminders', 'Reminders',
        channelDescription: 'Reminder notifications',
        importance: Importance.max,
        priority: Priority.high,
        actions: [
          AndroidNotificationAction('done', '✅ Done',
              cancelNotification: true),
          AndroidNotificationAction('snooze', '⏰ Snooze 10m',
              cancelNotification: true),
        ]),
  );
  await notifications.zonedSchedule(
    id: r.notifId,
    title: '⏰ ${r.title}',
    body: r.note.isEmpty ? 'Reminder: ${r.title}' : r.note,
    scheduledDate: tz.TZDateTime.from(next, tz.local),
    notificationDetails: details,
    payload: r.id,
    androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
    matchDateTimeComponents: r.date != null
        ? null
        : (r.days.isEmpty
            ? DateTimeComponents.time
            : DateTimeComponents.dayOfWeekAndTime),
  );
  // Missed-reminder re-alert after 15 minutes if not marked done
  await notifications.cancel(id: r.notifId + 700000);
  await notifications.zonedSchedule(
    id: r.notifId + 700000,
    title: '🔔 Missed: ${r.title}',
    body: 'You missed this reminder 15 minutes ago. Tap Done or Snooze.',
    scheduledDate:
        tz.TZDateTime.from(next.add(const Duration(minutes: 15)), tz.local),
    notificationDetails: details,
    payload: r.id,
    androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
  );
}

Future<void> snoozeNotification(Reminder r) async {
  const details = NotificationDetails(
    android: AndroidNotificationDetails('reminders', 'Reminders',
        channelDescription: 'Reminder notifications',
        importance: Importance.max,
        priority: Priority.high),
  );
  await notifications.zonedSchedule(
    id: r.notifId + 500000,
    title: '⏰ ${r.title} (snoozed)',
    body: r.note.isEmpty ? 'Reminder: ${r.title}' : r.note,
    scheduledDate:
        tz.TZDateTime.now(tz.local).add(const Duration(minutes: 10)),
    notificationDetails: details,
    payload: r.id,
    androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
  );
}

// ---------- App ----------
class ReminderApp extends StatefulWidget {
  const ReminderApp({super.key});
  @override
  State<ReminderApp> createState() => _ReminderAppState();
}

class _ReminderAppState extends State<ReminderApp> {
  bool dark = false;
  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance()
        .then((p) => setState(() => dark = p.getBool('darkMode') ?? false));
  }

  Future<void> _setDark(bool v) async {
    setState(() => dark = v);
    final p = await SharedPreferences.getInstance();
    await p.setBool('darkMode', v);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: '2nd Brain',
        debugShowCheckedModeBanner: false,
        theme: _premiumTheme(Brightness.light),
        darkTheme: _premiumTheme(Brightness.dark),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: AuthGate(dark: dark, onDarkChanged: _setDark),
      );
}



// ---------- Premium Dark Purple + Gold theme ----------
ThemeData _premiumTheme(Brightness brightness) {
  const gold = Color(0xFFD4AF37);
  const deepPurple = Color(0xFF3B1D6E);
  final isDark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: deepPurple,
    brightness: brightness,
  ).copyWith(
    primary: gold,
    onPrimary: const Color(0xFF1A1207),
    secondary: const Color(0xFF9D7BFF),
    surface: isDark ? const Color(0xFF1E1438) : const Color(0xFFFFFBF2),
  );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor:
        isDark ? const Color(0xFF120A24) : const Color(0xFFF6F1E7),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      foregroundColor: isDark ? Colors.white : deepPurple,
      titleTextStyle: TextStyle(
        color: isDark ? Colors.white : deepPurple,
        fontSize: 22,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.3,
      ),
    ),
    cardTheme: CardThemeData(
      color: isDark ? const Color(0xFF1E1438) : Colors.white,
      elevation: isDark ? 0 : 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: gold.withValues(alpha: isDark ? 0.25 : 0.35),
        ),
      ),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: gold,
      foregroundColor: Color(0xFF1A1207),
      elevation: 6,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: isDark ? const Color(0xFF241847) : Colors.white,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: gold.withValues(alpha: 0.4)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: gold.withValues(alpha: 0.35)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: gold, width: 1.6),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      side: BorderSide(color: gold.withValues(alpha: 0.45)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: isDark ? const Color(0xFF1A1033) : Colors.white,
      indicatorColor: gold.withValues(alpha: 0.28),
      labelTextStyle: WidgetStateProperty.all(
        const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: gold,
        foregroundColor: const Color(0xFF1A1207),
        textStyle: const TextStyle(fontWeight: FontWeight.w800),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        padding: const EdgeInsets.symmetric(vertical: 14),
      ),
    ),
  );
}

// ---------- Auth ----------
class AuthGate extends StatelessWidget {
  final bool dark;
  final ValueChanged<bool> onDarkChanged;
  const AuthGate({super.key, required this.dark, required this.onDarkChanged});
  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        if (snap.hasData) {
          return LockGate(dark: dark, onDarkChanged: onDarkChanged);
        }
        return const LoginPage();
      },
    );
  }
}

class LockGate extends StatefulWidget {
  final bool dark;
  final ValueChanged<bool> onDarkChanged;
  const LockGate({super.key, required this.dark, required this.onDarkChanged});
  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> {
  bool? _locked;
  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      final on = p.getBool('biometricLock') ?? false;
      setState(() => _locked = on);
      if (on) _unlock();
    });
  }

  Future<void> _unlock() async {
    final auth = LocalAuthentication();
    try {
      final ok = await auth.authenticate(
        localizedReason: 'Unlock 2nd Brain with fingerprint or face',
        biometricOnly: false,
      );
      if (ok && mounted) setState(() => _locked = false);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (_locked == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_locked!) {
      return Scaffold(
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.fingerprint, size: 72, color: Colors.deepPurple),
            const SizedBox(height: 16),
            const Text('2nd Brain is locked',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 20),
            FilledButton.icon(
                onPressed: _unlock,
                icon: const Icon(Icons.fingerprint),
                label: const Text('Unlock with fingerprint / face')),
            TextButton(
                onPressed: () => FirebaseAuth.instance.signOut(),
                child: const Text('Logout')),
          ]),
        ),
      );
    }
    return HomePage(dark: widget.dark, onDarkChanged: widget.onDarkChanged);
  }
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _isSignup = false;
  bool _busy = false;
  bool _showPass = false;
  String? _error;

  Future<void> _submit() async {
    setState(() { _busy = true; _error = null; });
    try {
      if (_isSignup) {
        final cred = await FirebaseAuth.instance
            .createUserWithEmailAndPassword(
                email: _email.text.trim(), password: _password.text);
        if (_name.text.trim().isNotEmpty) {
          await cred.user?.updateDisplayName(_name.text.trim());
        }
      } else {
        await FirebaseAuth.instance.signInWithEmailAndPassword(
            email: _email.text.trim(), password: _password.text);
      }
    } on FirebaseAuthException catch (e) {
      setState(() => _error = e.message ?? 'Login failed');
    } catch (e) {
      setState(() => _error = 'Something went wrong. Check internet.');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _forgot() async {
    if (_email.text.trim().isEmpty) {
      setState(() => _error = 'Write your email first, then tap Forgot password');
      return;
    }
    try {
      await FirebaseAuth.instance
          .sendPasswordResetEmail(email: _email.text.trim());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Password reset email sent. Check your inbox.')));
      }
    } on FirebaseAuthException catch (e) {
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SizedBox(height: 40),
            const Icon(Icons.notifications_active,
                size: 72, color: Colors.deepPurple),
            const SizedBox(height: 12),
            const Text('2nd Brain',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 30, fontWeight: FontWeight.bold)),
            Text(_isSignup ? 'Create your account' : 'Welcome back',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.grey)),
            const SizedBox(height: 32),
            if (_isSignup) ...[
              TextField(
                  controller: _name,
                  decoration: const InputDecoration(
                      labelText: 'Full name',
                      prefixIcon: Icon(Icons.person),
                      border: OutlineInputBorder())),
              const SizedBox(height: 14),
            ],
            TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                    labelText: 'Email',
                    prefixIcon: Icon(Icons.email),
                    border: OutlineInputBorder())),
            const SizedBox(height: 14),
            TextField(
                controller: _password,
                obscureText: !_showPass,
                decoration: InputDecoration(
                    labelText: 'Password',
                    prefixIcon: const Icon(Icons.lock),
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                        icon: Icon(_showPass
                            ? Icons.visibility_off
                            : Icons.visibility),
                        onPressed: () =>
                            setState(() => _showPass = !_showPass)))),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: Colors.red)),
            ],
            const SizedBox(height: 20),
            FilledButton(
                onPressed: _busy ? null : _submit,
                style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16)),
                child: _busy
                    ? const SizedBox(
                        width: 20, height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(_isSignup ? 'Sign Up' : 'Login')),
            if (!_isSignup)
              TextButton(
                  onPressed: _forgot, child: const Text('Forgot password?')),
            TextButton(
                onPressed: () => setState(() {
                      _isSignup = !_isSignup;
                      _error = null;
                    }),
                child: Text(_isSignup
                    ? 'Already have account? Login'
                    : 'New here? Create account')),
            const SizedBox(height: 12),
            const Text(
                'Your reminders sync to cloud. Login on any device to see them.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey, fontSize: 12)),
          ]),
        ),
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  final bool dark;
  final ValueChanged<bool> onDarkChanged;
  const HomePage({super.key, required this.dark, required this.onDarkChanged});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<Reminder> reminders = [];
  Timer? _timer;
  DateTime _now = DateTime.now();
  int _tab = 0;
  String _search = '';
  String _filter = 'All';
  String profileName = 'Fahad Hassan Bajwa';
  String profileEmail = '';
  bool biometricLock = false;
  DateTime _calMonth = DateTime(DateTime.now().year, DateTime.now().month);
  DateTime _calDay = DateTime.now();

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      setState(() => _now = DateTime.now());
      _checkPendingAction();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  CollectionReference<Map<String, dynamic>> get _cloud =>
      FirebaseFirestore.instance
          .collection('users')
          .doc(FirebaseAuth.instance.currentUser!.uid)
          .collection('reminders');

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instance.currentUser;
    profileName = user?.displayName ??
        prefs.getString('profileName') ??
        profileName;
    profileEmail = user?.email ?? prefs.getString('profileEmail') ?? '';
    biometricLock = prefs.getBool('biometricLock') ?? false;
    // Local first (fast + offline)
    final raw = prefs.getString('reminders');
    if (raw != null) {
      reminders =
          (jsonDecode(raw) as List).map((e) => Reminder.fromJson(e)).toList();
    }
    setState(() {});
    // Then cloud (source of truth across devices)
    try {
      final snap = await _cloud.get();
      if (snap.docs.isNotEmpty) {
        reminders = snap.docs.map((d) => Reminder.fromJson(d.data())).toList();
        await prefs.setString('reminders',
            jsonEncode(reminders.map((r) => r.toJson()).toList()));
        if (mounted) setState(() {});
      } else if (reminders.isNotEmpty) {
        // First login: upload existing local reminders to cloud
        for (final r in reminders) {
          await _cloud.doc(r.id).set(r.toJson());
        }
      }
    } catch (_) {}
    for (final r in reminders) {
      scheduleNotification(r);
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'reminders', jsonEncode(reminders.map((r) => r.toJson()).toList()));
    try {
      final batch = FirebaseFirestore.instance.batch();
      for (final r in reminders) {
        batch.set(_cloud.doc(r.id), r.toJson());
      }
      await batch.commit();
    } catch (_) {}
  }

  List<Reminder> get active =>
      reminders.where((r) => !r.completed).toList();
  List<Reminder> get done => reminders.where((r) => r.completed).toList();

  Reminder? get _next {
    Reminder? best;
    DateTime? bestTime;
    for (final r in active) {
      final t = r.nextOccurrence(_now);
      if (t != null && (bestTime == null || t.isBefore(bestTime))) {
        best = r;
        bestTime = t;
      }
    }
    return best;
  }

  String _countdown(Reminder r) {
    final t = r.nextOccurrence(_now);
    if (t == null) return r.date != null ? 'Passed' : '';
    final diff = t.difference(_now);
    if (diff.inDays > 0) return 'in ${diff.inDays}d ${diff.inHours % 24}h';
    if (diff.inHours > 0) return 'in ${diff.inHours}h ${diff.inMinutes % 60}m';
    return 'in ${diff.inMinutes}m';
  }

  String get _greeting {
    final h = _now.hour;
    if (h < 12) return 'Good morning';
    if (h < 17) return 'Good afternoon';
    return 'Good evening';
  }

  Future<void> _checkPendingAction() async {
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getString('pendingAction');
    if (pending == null || pending.isEmpty) return;
    await prefs.remove('pendingAction');
    final parts = pending.split('|');
    if (parts.length < 2) return;
    final match = reminders.where((r) => r.id == parts[1]);
    if (match.isEmpty) return;
    final r = match.first;
    if (parts[0] == 'done') _markDone(r);
    if (parts[0] == 'snooze') snoozeNotification(r);
  }

  Future<void> _delete(Reminder r) async {
    await notifications.cancel(id: r.notifId);
    await notifications.cancel(id: r.notifId + 700000);
    try { await _cloud.doc(r.id).delete(); } catch (_) {}
    setState(() => reminders.remove(r));
    _save();
  }

  Future<void> _markDone(Reminder r) async {
    await notifications.cancel(id: r.notifId);
    await notifications.cancel(id: r.notifId + 700000);
    setState(() => r.completed = true);
    _save();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Done ✅ "${r.title}" moved to Completed')));
    }
  }

  Future<void> _addOrEdit([Reminder? existing]) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final noteCtrl = TextEditingController(text: existing?.note ?? '');
    TimeOfDay time = existing != null
        ? TimeOfDay(hour: existing.hour, minute: existing.minute)
        : const TimeOfDay(hour: 11, minute: 0);
    bool oneTime = existing?.date != null;
    DateTime pickedDate = existing?.date != null
        ? DateTime.parse(existing!.date!)
        : DateTime.now().add(const Duration(days: 1));
    Set<int> selectedDays = {...?existing?.days};
    String category = existing?.category ?? 'Personal';
    String priority = existing?.priority ?? 'Medium';

    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        const names = ['Mon','Tue','Wed','Thu','Fri','Sat','Sun'];
        const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
        return Padding(
          padding: EdgeInsets.only(
              left: 20, right: 20, top: 20,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: SingleChildScrollView(
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(existing == null ? 'Add Reminder' : 'Edit Reminder',
                    style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 12),
                if (existing == null) ...[
                  const Text('Quick templates'),
                  const SizedBox(height: 6),
                  Wrap(spacing: 8, children: [
                    for (final t in const [
                      ('💊 Medicine', 'Medicine', 'Health'),
                      ('💡 Light off', 'Light is going to be off', 'Work'),
                      ('🧾 Pay bill', 'Pay bill', 'Bills'),
                      ('📚 Study', 'Study time', 'Study'),
                      ('📞 Call family', 'Call family', 'Personal'),
                    ])
                      ActionChip(
                          label: Text(t.$1),
                          onPressed: () => setSheet(() {
                                titleCtrl.text = t.$2;
                                category = t.$3;
                              })),
                  ]),
                  const SizedBox(height: 12),
                ],
                TextField(
                    controller: titleCtrl,
                    decoration: InputDecoration(
                        labelText: 'What to remind?',
                        hintText: 'e.g. Submit CodeAlpha tasks',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.mic,
                              color: Color(0xFFD4AF37)),
                          tooltip: 'Voice add',
                          onPressed: () async {
                            final speech = SpeechToText();
                            final ok = await speech.initialize();
                            if (!ok) return;
                            await speech.listen(onResult: (result) {
                              setSheet(() {
                                titleCtrl.text = result.recognizedWords;
                                final words =
                                    result.recognizedWords.toLowerCase();
                                if (words.contains('tomorrow')) {
                                  oneTime = true;
                                  pickedDate = DateTime.now()
                                      .add(const Duration(days: 1));
                                }
                              });
                            });
                          },
                        ))),
                const SizedBox(height: 12),
                TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(
                        labelText: 'Note (optional)',
                        border: OutlineInputBorder())),
                const SizedBox(height: 12),
                const Text('Category'),
                const SizedBox(height: 6),
                Wrap(spacing: 8, children: [
                  for (final c in categories)
                    ChoiceChip(
                        avatar: Icon(categoryIcons[c], size: 16),
                        label: Text(c),
                        selected: category == c,
                        onSelected: (_) => setSheet(() => category = c)),
                ]),
                const SizedBox(height: 12),
                const Text('Priority'),
                const SizedBox(height: 6),
                Wrap(spacing: 8, children: [
                  for (final p in priorities)
                    ChoiceChip(
                        label: Text(p),
                        selected: priority == p,
                        selectedColor: priorityColors[p]!.withOpacity(0.3),
                        onSelected: (_) => setSheet(() => priority = p)),
                ]),
                const SizedBox(height: 12),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('One time (date)')),
                    ButtonSegment(value: false, label: Text('Repeat (days)')),
                  ],
                  selected: {oneTime},
                  onSelectionChanged: (s) => setSheet(() => oneTime = s.first),
                ),
                const SizedBox(height: 8),
                if (oneTime)
                  ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.calendar_month),
                      title: const Text('Date'),
                      trailing: Text(
                          '${pickedDate.day} ${months[pickedDate.month - 1]} ${pickedDate.year}',
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold)),
                      onTap: () async {
                        final d = await showDatePicker(
                            context: ctx,
                            initialDate: pickedDate,
                            firstDate:
                                DateTime.now().subtract(const Duration(days: 1)),
                            lastDate: DateTime.now()
                                .add(const Duration(days: 365 * 3)));
                        if (d != null) setSheet(() => pickedDate = d);
                      })
                else ...[
                  const Text('Repeat on days (none selected = every day)'),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, children: [
                    for (int d = 1; d <= 7; d++)
                      FilterChip(
                          label: Text(names[d - 1]),
                          selected: selectedDays.contains(d),
                          onSelected: (on) => setSheet(() => on
                              ? selectedDays.add(d)
                              : selectedDays.remove(d))),
                  ]),
                ],
                ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.access_time),
                    title: const Text('Time'),
                    trailing: Text(time.format(ctx),
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold)),
                    onTap: () async {
                      final picked =
                          await showTimePicker(context: ctx, initialTime: time);
                      if (picked != null) setSheet(() => time = picked);
                    }),
                const SizedBox(height: 16),
                SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Save Reminder'))),
              ])),
        );
      }),
    );

    if (saved != true) return;
    final title =
        titleCtrl.text.trim().isEmpty ? 'Reminder' : titleCtrl.text.trim();
    final dateStr = oneTime
        ? '${pickedDate.year}-${pickedDate.month.toString().padLeft(2, '0')}-${pickedDate.day.toString().padLeft(2, '0')}'
        : null;
    late Reminder r;
    setState(() {
      if (existing == null) {
        r = Reminder(
            id: DateTime.now().millisecondsSinceEpoch.toString(),
            title: title,
            note: noteCtrl.text.trim(),
            hour: time.hour,
            minute: time.minute,
            date: dateStr,
            days: selectedDays.toList(),
            category: category,
            priority: priority);
        reminders.add(r);
      } else {
        r = existing;
        r.title = title;
        r.note = noteCtrl.text.trim();
        r.hour = time.hour;
        r.minute = time.minute;
        r.date = dateStr;
        r.days = selectedDays.toList();
        r.category = category;
        r.priority = priority;
        r.completed = false;
      }
    });
    _save();
    scheduleNotification(r);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Reminder set: $title • ${r.whenText} at ${r.timeText}')));
    }
  }

  // ---------- UI pieces ----------
  Widget _statCard(String label, int value, IconData icon, Color color) {
    return Expanded(
        child: Card(
            child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Column(children: [
                  Icon(icon, color: color, size: 28),
                  const SizedBox(height: 6),
                  Text('$value',
                      style: const TextStyle(
                          fontSize: 22, fontWeight: FontWeight.bold)),
                  Text(label, style: const TextStyle(fontSize: 12)),
                ]))));
  }

  Widget _reminderTile(Reminder r) {
    final color = categoryColors[r.category] ?? Colors.deepPurple;
    return Card(
        child: ListTile(
      leading: CircleAvatar(
          backgroundColor: color.withOpacity(0.15),
          child: Icon(categoryIcons[r.category], color: color)),
      title: Row(children: [
        Expanded(
            child: Text(r.title,
                style: const TextStyle(fontWeight: FontWeight.w600))),
        Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
                color: priorityColors[r.priority]!.withOpacity(0.15),
                borderRadius: BorderRadius.circular(12)),
            child: Text(r.priority,
                style: TextStyle(
                    fontSize: 11, color: priorityColors[r.priority]))),
      ]),
      subtitle: Text('${r.category} • ${r.whenText} • ${r.timeText}'
          '${r.enabled ? ' • ${_countdown(r)}' : ' • Off'}'
          '${r.note.isEmpty ? '' : '\n${r.note}'}'),
      isThreeLine: r.note.isNotEmpty,
      trailing: PopupMenuButton<String>(
        onSelected: (v) async {
          if (v == 'done') _markDone(r);
          if (v == 'snooze') {
            await snoozeNotification(r);
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Snoozed 10 minutes ⏰')));
            }
          }
          if (v == 'toggle') {
            setState(() => r.enabled = !r.enabled);
            _save();
            scheduleNotification(r);
          }
          if (v == 'share') {
            await SharePlus.instance.share(ShareParams(
                text:
                    '⏰ Reminder from 2nd Brain: ${r.title}\n${r.whenText} at ${r.timeText}${r.note.isEmpty ? '' : '\n${r.note}'}\nPlease set this reminder in your phone too.'));
          }
          if (v == 'delete') _delete(r);
        },
        itemBuilder: (_) => [
          const PopupMenuItem(
              value: 'done',
              child: ListTile(
                  leading: Icon(Icons.check_circle, color: Colors.green),
                  title: Text('Mark done'))),
          const PopupMenuItem(
              value: 'snooze',
              child: ListTile(
                  leading: Icon(Icons.snooze), title: Text('Snooze 10 min'))),
          PopupMenuItem(
              value: 'toggle',
              child: ListTile(
                  leading: Icon(r.enabled
                      ? Icons.notifications_off
                      : Icons.notifications_active),
                  title: Text(r.enabled ? 'Turn off' : 'Turn on'))),
          const PopupMenuItem(
              value: 'share',
              child: ListTile(
                  leading: Icon(Icons.share, color: Color(0xFFD4AF37)),
                  title: Text('Share with family'))),
          const PopupMenuItem(
              value: 'delete',
              child: ListTile(
                  leading: Icon(Icons.delete, color: Colors.red),
                  title: Text('Delete'))),
        ],
      ),
      onTap: () => _addOrEdit(r),
    ));
  }

  Widget _dashboard() {
    final next = _next;
    final todayCount = active.where((r) => r.isToday(_now)).length;
    final upcoming = [...active]..sort((a, b) {
        final ta = a.nextOccurrence(_now), tb = b.nextOccurrence(_now);
        if (ta == null && tb == null) return 0;
        if (ta == null) return 1;
        if (tb == null) return -1;
        return ta.compareTo(tb);
      });
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text('$_greeting,',
          style: Theme.of(context).textTheme.titleMedium),
      Text(profileName.split(' ').first,
          style: Theme.of(context)
              .textTheme
              .headlineMedium
              ?.copyWith(fontWeight: FontWeight.bold)),
      const SizedBox(height: 16),
      Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
            gradient: const LinearGradient(
                colors: [Color(0xFF3B1D6E), Color(0xFF120A24)]),
            borderRadius: BorderRadius.circular(20)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            Icon(Icons.notifications_active, color: Colors.white),
            SizedBox(width: 8),
            Text('Next Reminder',
                style: TextStyle(color: Colors.white70, fontSize: 13)),
          ]),
          const SizedBox(height: 10),
          Text(next == null ? 'No upcoming reminder' : next.title,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.bold)),
          if (next != null)
            Text('${next.whenText} • ${next.timeText} • ${_countdown(next)}',
                style: const TextStyle(color: Colors.white70)),
        ]),
      ),
      const SizedBox(height: 16),
      Row(children: [
        _statCard('Today', todayCount, Icons.today, Colors.blue),
        const SizedBox(width: 10),
        _statCard('Active', active.length, Icons.alarm, Colors.deepPurple),
        const SizedBox(width: 10),
        _statCard('Completed', done.length, Icons.task_alt, Colors.green),
      ]),
      const SizedBox(height: 20),
      Text('Upcoming', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 8),
      if (upcoming.isEmpty)
        const Padding(
            padding: EdgeInsets.all(24),
            child: Text('No reminders yet.\nPress + Add to create your first reminder.',
                textAlign: TextAlign.center)),
      for (final r in upcoming.take(5)) _reminderTile(r),
    ]);
  }

  Widget _allReminders() {
    var list = [...active]..sort((a, b) {
        final ta = a.nextOccurrence(_now), tb = b.nextOccurrence(_now);
        if (ta == null && tb == null) return 0;
        if (ta == null) return 1;
        if (tb == null) return -1;
        return ta.compareTo(tb);
      });
    if (_filter != 'All') {
      list = list.where((r) => r.category == _filter).toList();
    }
    if (_search.isNotEmpty) {
      list = list
          .where((r) =>
              r.title.toLowerCase().contains(_search.toLowerCase()) ||
              r.note.toLowerCase().contains(_search.toLowerCase()))
          .toList();
    }
    return ListView(padding: const EdgeInsets.all(16), children: [
      TextField(
        decoration: const InputDecoration(
            hintText: 'Search reminders...',
            prefixIcon: Icon(Icons.search),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(16)))),
        onChanged: (v) => setState(() => _search = v),
      ),
      const SizedBox(height: 12),
      SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final f in ['All', ...categories])
              Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                      label: Text(f),
                      selected: _filter == f,
                      onSelected: (_) => setState(() => _filter = f))),
          ])),
      const SizedBox(height: 12),
      if (list.isEmpty)
        const Padding(
            padding: EdgeInsets.all(24),
            child: Text('No reminders found.', textAlign: TextAlign.center)),
      for (final r in list) _reminderTile(r),
      if (done.isNotEmpty) ...[
        const SizedBox(height: 20),
        Text('Completed History',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        for (final r in done)
          Card(
              child: ListTile(
            leading: const Icon(Icons.check_circle, color: Colors.green),
            title: Text(r.title,
                style: const TextStyle(
                    decoration: TextDecoration.lineThrough)),
            subtitle: Text('${r.category} • ${r.whenText} • ${r.timeText}'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                  icon: const Icon(Icons.restore),
                  tooltip: 'Restore',
                  onPressed: () {
                    setState(() => r.completed = false);
                    _save();
                    scheduleNotification(r);
                  }),
              IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                  tooltip: 'Delete forever',
                  onPressed: () => _delete(r)),
            ]),
          )),
      ],
    ]);
  }

  Widget _profile() {
    final initials = profileName
        .trim()
        .split(' ')
        .where((e) => e.isNotEmpty)
        .take(2)
        .map((e) => e[0].toUpperCase())
        .join();
    return ListView(padding: const EdgeInsets.all(16), children: [
      const SizedBox(height: 12),
      Center(
          child: CircleAvatar(
              radius: 44,
              backgroundColor: Color(0xFFD4AF37),
              child: Text(initials,
                  style: const TextStyle(fontSize: 32, color: Colors.white)))),
      const SizedBox(height: 12),
      Center(
          child: Text(profileName,
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold))),
      if (profileEmail.isNotEmpty)
        Center(child: Text(profileEmail,
            style: const TextStyle(color: Colors.grey))),
      const SizedBox(height: 20),
      Row(children: [
        _statCard('Active', active.length, Icons.alarm, Colors.deepPurple),
        const SizedBox(width: 10),
        _statCard('Completed', done.length, Icons.task_alt, Colors.green),
        const SizedBox(width: 10),
        _statCard('Total', reminders.length, Icons.list_alt, Colors.blue),
      ]),
      const SizedBox(height: 20),
      Card(
          child: Column(children: [
        ListTile(
            leading: const Icon(Icons.edit),
            title: const Text('Edit profile'),
            subtitle: const Text('Name and email'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _editProfile),
        const Divider(height: 1),
        SwitchListTile(
            secondary: const Icon(Icons.dark_mode),
            title: const Text('Dark mode'),
            value: widget.dark,
            onChanged: widget.onDarkChanged),
        const Divider(height: 1),
        SwitchListTile(
            secondary: const Icon(Icons.fingerprint),
            title: const Text('Fingerprint / Face lock'),
            subtitle: const Text('Unlock app with biometrics'),
            value: biometricLock,
            onChanged: (v) async {
              if (v) {
                final auth = LocalAuthentication();
                final can = await auth.canCheckBiometrics;
                if (!can) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                        content: Text(
                            'No fingerprint/face set up on this phone')));
                  }
                  return;
                }
                final ok = await auth.authenticate(
                    localizedReason: 'Confirm to enable biometric lock');
                if (!ok) return;
              }
              setState(() => biometricLock = v);
              final prefs = await SharedPreferences.getInstance();
              await prefs.setBool('biometricLock', v);
            }),
        const Divider(height: 1),
        ListTile(
            leading: const Icon(Icons.cloud_done, color: Colors.green),
            title: const Text('Cloud sync'),
            subtitle: Text(profileEmail.isEmpty
                ? 'Synced to your account'
                : 'Synced • $profileEmail')),
        const Divider(height: 1),
        ListTile(
            leading: const Icon(Icons.logout, color: Colors.red),
            title: const Text('Logout'),
            subtitle: const Text('Data stays safe in cloud'),
            onTap: () => FirebaseAuth.instance.signOut()),
      ])),
      const SizedBox(height: 16),
      const Center(
          child: Text('2nd Brain • v2.0',
              style: TextStyle(color: Colors.grey, fontSize: 12))),
    ]);
  }

  Future<void> _editProfile() async {
    final nameCtrl = TextEditingController(text: profileName);
    final emailCtrl = TextEditingController(text: profileEmail);
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('Edit Profile'),
              content: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: 'Name')),
                TextField(
                    controller: emailCtrl,
                    decoration: const InputDecoration(labelText: 'Email')),
              ]),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Cancel')),
                FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Save')),
              ],
            ));
    if (ok == true) {
      setState(() {
        profileName = nameCtrl.text.trim().isEmpty
            ? profileName
            : nameCtrl.text.trim();
        profileEmail = emailCtrl.text.trim();
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('profileName', profileName);
      await prefs.setString('profileEmail', profileEmail);
      try {
        await FirebaseAuth.instance.currentUser
            ?.updateDisplayName(profileName);
      } catch (_) {}
    }
  }


  Widget _calendar() {
    const months = ['January','February','March','April','May','June','July','August','September','October','November','December'];
    final first = DateTime(_calMonth.year, _calMonth.month, 1);
    final daysInMonth = DateTime(_calMonth.year, _calMonth.month + 1, 0).day;
    final startOffset = first.weekday - 1;
    bool hasReminder(DateTime d) => active.any((r) {
          if (r.date != null) {
            final rd = DateTime.parse(r.date!);
            return rd.year == d.year && rd.month == d.month && rd.day == d.day;
          }
          return r.days.isEmpty || r.days.contains(d.weekday);
        });
    final dayReminders = active.where((r) {
      if (r.date != null) {
        final rd = DateTime.parse(r.date!);
        return rd.year == _calDay.year && rd.month == _calDay.month && rd.day == _calDay.day;
      }
      return r.days.isEmpty || r.days.contains(_calDay.weekday);
    }).toList();
    return ListView(padding: const EdgeInsets.all(16), children: [
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        IconButton(
            icon: const Icon(Icons.chevron_left),
            onPressed: () => setState(() =>
                _calMonth = DateTime(_calMonth.year, _calMonth.month - 1))),
        Text('${months[_calMonth.month - 1]} ${_calMonth.year}',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        IconButton(
            icon: const Icon(Icons.chevron_right),
            onPressed: () => setState(() =>
                _calMonth = DateTime(_calMonth.year, _calMonth.month + 1))),
      ]),
      const SizedBox(height: 8),
      Row(children: [
        for (final n in const ['Mon','Tue','Wed','Thu','Fri','Sat','Sun'])
          Expanded(child: Center(child: Text(n, style: const TextStyle(fontWeight: FontWeight.w600))))
      ]),
      const SizedBox(height: 8),
      GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 7),
        itemCount: startOffset + daysInMonth,
        itemBuilder: (_, i) {
          if (i < startOffset) return const SizedBox();
          final day = i - startOffset + 1;
          final d = DateTime(_calMonth.year, _calMonth.month, day);
          final selected = d.year == _calDay.year && d.month == _calDay.month && d.day == _calDay.day;
          final today = d.year == _now.year && d.month == _now.month && d.day == _now.day;
          return InkWell(
            onTap: () => setState(() => _calDay = d),
            child: Container(
              margin: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? const Color(0xFFD4AF37) : null,
                border: today && !selected
                    ? Border.all(color: const Color(0xFFD4AF37), width: 2)
                    : null,
              ),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Text('$day',
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: selected ? const Color(0xFF1A1207) : null)),
                if (hasReminder(d))
                  Container(
                      width: 6, height: 6,
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: selected ? const Color(0xFF1A1207) : const Color(0xFFD4AF37))),
              ]),
            ),
          );
        },
      ),
      const SizedBox(height: 16),
      Text('Reminders on ${_calDay.day} ${months[_calDay.month - 1]}',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      if (dayReminders.isEmpty)
        const Text('No reminders this day.')
      else
        for (final r in dayReminders) _reminderTile(r),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final pages = [_dashboard(), _allReminders(), _calendar(), _profile()];
    final titles = ['Dashboard', 'My Reminders', 'Calendar', 'Profile'];
    return Scaffold(
      appBar: AppBar(
        title: Text('⏰ 2nd Brain — ${titles[_tab]}'),
        actions: [
          IconButton(
              icon: Icon(widget.dark ? Icons.light_mode : Icons.dark_mode),
              onPressed: () => widget.onDarkChanged(!widget.dark)),
        ],
      ),
      floatingActionButton: _tab == 3
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _addOrEdit(),
              icon: const Icon(Icons.add),
              label: const Text('Add')),
      body: pages[_tab],
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(
              icon: Icon(Icons.dashboard_outlined),
              selectedIcon: Icon(Icons.dashboard),
              label: 'Dashboard'),
          NavigationDestination(
              icon: Icon(Icons.list_alt_outlined),
              selectedIcon: Icon(Icons.list_alt),
              label: 'Reminders'),
          NavigationDestination(
              icon: Icon(Icons.calendar_month_outlined),
              selectedIcon: Icon(Icons.calendar_month),
              label: 'Calendar'),
          NavigationDestination(
              icon: Icon(Icons.person_outline),
              selectedIcon: Icon(Icons.person),
              label: 'Profile'),
        ],
      ),
    );
  }
}
