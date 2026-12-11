import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

// ─── Constants ────────────────────────────────────────────────────────────────

const String _scheduleUrl =
    'https://www.uz.gov.ua/about/activity/electropostachannia/'
    'electro_consumers/temporary_shutdown/grafikiobmezhen/622296/';

const String _releasesApi =
    'https://api.github.com/repos/shaytan4/svitlo/releases/latest';

const MethodChannel _updater = MethodChannel('svitlo/updater');

// ─── Palette ──────────────────────────────────────────────────────────────────

class AppColors extends ThemeExtension<AppColors> {
  final Color background, card, primary, primaryBg, green, greenBg, red, redBg,
      text, subtext, border;

  const AppColors({
    required this.background,
    required this.card,
    required this.primary,
    required this.primaryBg,
    required this.green,
    required this.greenBg,
    required this.red,
    required this.redBg,
    required this.text,
    required this.subtext,
    required this.border,
  });

  // Light theme palette — inspired by modern iOS tracker apps
  static const light = AppColors(
    background: Color(0xFFF2F4FB),
    card: Color(0xFFFFFFFF),
    primary: Color(0xFF6C5ECF), // violet
    primaryBg: Color(0xFFEEEAFB), // light violet tint
    green: Color(0xFF34C77B),
    greenBg: Color(0xFFE8F9F0),
    red: Color(0xFFF05C5C),
    redBg: Color(0xFFFFECEC),
    text: Color(0xFF1A1640),
    subtext: Color(0xFF9491B4),
    border: Color(0xFFE8E8F0),
  );

  static const dark = AppColors(
    background: Color(0xFF12111F),
    card: Color(0xFF1E1C33),
    primary: Color(0xFF9F8FEF),
    primaryBg: Color(0xFF2C2850),
    green: Color(0xFF3DD68C),
    greenBg: Color(0xFF16322A),
    red: Color(0xFFF26B6B),
    redBg: Color(0xFF3A1F27),
    text: Color(0xFFECEAF8),
    subtext: Color(0xFF8F8CB0),
    border: Color(0xFF2E2B48),
  );

  static AppColors of(BuildContext context) =>
      Theme.of(context).extension<AppColors>()!;

  @override
  AppColors copyWith() => this;

  @override
  AppColors lerp(covariant AppColors? other, double t) =>
      t < 0.5 ? this : (other ?? this);
}

// ─── Data types ───────────────────────────────────────────────────────────────

enum PowerStatus { light, off }

class ScheduleRow {
  final String hours;
  final List<String> queues;
  const ScheduleRow({required this.hours, required this.queues});
}

// ─── Parsing ──────────────────────────────────────────────────────────────────

/// Cell text with whitespace collapsed; <p> blocks are separated by a space.
String _cellText(dom.Element td) =>
    _cellQueues(td).join(' ').split(RegExp(r'\s+')).join(' ');

List<String> _cellQueues(dom.Element cell) {
  final pTags = cell.querySelectorAll('p');
  if (pTags.isNotEmpty) {
    return pTags.map((p) => p.text.trim()).where((s) => s.isNotEmpty).toList();
  }
  return cell.text.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
}

/// Builds schedule rows from a table: row 0 — time intervals, row 1 — queues.
/// [skip] — number of leading label cells to ignore in each row.
List<ScheduleRow> _tableRows(List<dom.Element> rows, int skip) {
  final hours = rows[0].querySelectorAll('td').skip(skip).map(_cellText).toList();
  final queues = rows[1].querySelectorAll('td').skip(skip).map(_cellQueues).toList();
  return List.generate(hours.length, (i) {
    return ScheduleRow(
      hours: hours[i],
      queues: i < queues.length ? queues[i] : [],
    );
  });
}

/// Returns every schedule table in [html], in page order
/// (first — today, second — tomorrow, if published).
///
/// Method 1: tables whose first cell is "Години відключення".
/// Method 2 (fallback): tables without the label, whose first row consists
/// only of time intervals like "14-30 16-00".
List<List<ScheduleRow>> parseScheduleTables(String html) {
  final tables = html_parser.parse(html).querySelectorAll('table');

  final labeled = <List<ScheduleRow>>[];
  final unlabeled = <List<ScheduleRow>>[];

  for (final table in tables) {
    final rows = table.querySelectorAll('tr');
    if (rows.length < 2) continue;
    final tds0 = rows[0].querySelectorAll('td');
    if (tds0.isEmpty) continue;

    if (tds0[0].text.contains('Години відключення')) {
      final parsed = _tableRows(rows, 1);
      if (parsed.isNotEmpty) labeled.add(parsed);
    } else if (tds0.every((td) => parseHourRange(_cellText(td)) != null)) {
      unlabeled.add(_tableRows(rows, 0));
    }
  }

  return labeled.isNotEmpty ? labeled : unlabeled;
}

/// Downloads the page and returns its schedule tables (see [parseScheduleTables]).
Future<List<List<ScheduleRow>>> parseUZSchedule() async {
  final client = http.Client();
  try {
    final request = http.Request('GET', Uri.parse(_scheduleUrl));
    request.headers.addAll({
      'User-Agent':
          'Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0',
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'uk-UA,uk;q=0.9,en-US;q=0.8,en;q=0.7',
      'Connection': 'keep-alive',
      'Upgrade-Insecure-Requests': '1',
      'DNT': '1',
    });

    final response = await client.send(request);
    if (response.statusCode != 200) {
      throw Exception('HTTP error: ${response.statusCode}');
    }

    final body = await response.stream.bytesToString();
    final result = parseScheduleTables(body);

    if (result.isEmpty) {
      throw Exception(tr('Не вдалося знайти таблицю з розкладом відключень',
          'Не удалось найти таблицу с графиком отключений'));
    }

    return result;
  } finally {
    client.close();
  }
}

// ─── Logic helpers ────────────────────────────────────────────────────────────

/// Parses "09-00 11-00" or "9:00 11:00" → (startMin, endMin) or null.
(int, int)? parseHourRange(String s) {
  final parts = s.trim().split(RegExp(r'\s+'));
  if (parts.length < 2) return null;

  int? parse(String t) {
    t = t.replaceAll(':', '-');
    final m = RegExp(r'^(\d+)-(\d+)$').firstMatch(t);
    if (m == null) return null;
    final h = int.tryParse(m.group(1)!);
    final min = int.tryParse(m.group(2)!);
    if (h == null || min == null) return null;
    return h * 60 + min;
  }

  final start = parse(parts.first);
  final end = parse(parts.last);
  if (start == null || end == null) return null;
  return (start, end);
}

bool isCurrentTimeInRange(String hours) {
  final range = parseHourRange(hours);
  if (range == null) return false;
  final now = DateTime.now();
  final cur = now.hour * 60 + now.minute;
  return cur >= range.$1 && cur < range.$2;
}

final _queueRe = RegExp(r'^(\d+)\(([\d,\s]+)\)$');

/// "1(1,2)" → (queue: "1", subs: {"1", "2"}), or null if not in that form.
({String queue, Set<String> subs})? _splitQueue(String q) {
  final m = _queueRe.firstMatch(q.trim());
  if (m == null) return null;
  final subs = m.group(2)!.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty);
  return (queue: m.group(1)!, subs: subs.toSet());
}

/// Exact match, or — with [mergeSub] — same queue number with at least one
/// common subqueue: "1(1,2)" matches "1(1)", "1(2)" and "1(1,2)".
bool queueMatches(String selected, String q, {bool mergeSub = false}) {
  if (q == selected) return true;
  if (!mergeSub) return false;
  final a = _splitQueue(selected);
  final b = _splitQueue(q);
  return a != null &&
      b != null &&
      a.queue == b.queue &&
      a.subs.intersection(b.subs).isNotEmpty;
}

PowerStatus slotStatus(String selected, List<String> queues,
    {bool mergeSub = false}) {
  return queues.any((q) => queueMatches(selected, q, mergeSub: mergeSub))
      ? PowerStatus.off
      : PowerStatus.light;
}

({PowerStatus status, int remainingSec, bool found}) currentSlotInfo(
    String selected, List<ScheduleRow> rows,
    {bool mergeSub = false}) {
  final now = DateTime.now();
  final curMin = now.hour * 60 + now.minute;
  final curSec = now.second;

  for (final row in rows) {
    final range = parseHourRange(row.hours);
    if (range == null) continue;
    if (curMin >= range.$1 && curMin < range.$2) {
      final remaining = (range.$2 - curMin) * 60 - curSec;
      return (
        status: slotStatus(selected, row.queues, mergeSub: mergeSub),
        remainingSec: remaining,
        found: true,
      );
    }
  }
  return (status: PowerStatus.light, remainingSec: 0, found: false);
}

/// Merges adjacent slots (end of one == start of next) that have the same
/// status for [selected] into a single slot.
List<ScheduleRow> groupRows(String selected, List<ScheduleRow> rows,
    {bool mergeSub = false}) {
  final result = <ScheduleRow>[];
  for (final row in rows) {
    if (result.isNotEmpty) {
      final prev = result.last;
      final a = parseHourRange(prev.hours);
      final b = parseHourRange(row.hours);
      if (a != null &&
          b != null &&
          a.$2 == b.$1 &&
          slotStatus(selected, prev.queues, mergeSub: mergeSub) ==
              slotStatus(selected, row.queues, mergeSub: mergeSub)) {
        final start = prev.hours.trim().split(RegExp(r'\s+')).first;
        final end = row.hours.trim().split(RegExp(r'\s+')).last;
        result.last = ScheduleRow(hours: '$start $end', queues: prev.queues);
        continue;
      }
    }
    result.add(row);
  }
  return result;
}

List<String> collectQueues(List<ScheduleRow> rows) {
  final seen = <String>{};
  final result = <String>[];
  for (final row in rows) {
    for (final q in row.queues) {
      if (q.isNotEmpty && seen.add(q)) result.add(q);
    }
  }
  return result;
}

bool isNetworkError(Object err) {
  if (err is SocketException) return true;
  final s = err.toString().toLowerCase();
  return s.contains('no such host') ||
      s.contains('connection refused') ||
      s.contains('network is unreachable') ||
      s.contains('failed host lookup');
}

String formatDuration(int seconds) {
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  return '${h.toString().padLeft(2, '0')}:'
      '${m.toString().padLeft(2, '0')}:'
      '${s.toString().padLeft(2, '0')}';
}

// ─── Updates (GitHub Releases) ────────────────────────────────────────────────

class ReleaseInfo {
  final String version;
  final String apkUrl;
  const ReleaseInfo({required this.version, required this.apkUrl});
}

/// True if [latest] ("1.2.10") is a higher version than [current] ("1.2.9").
bool isNewerVersion(String latest, String current) {
  List<int> parts(String v) => v
      .split('+')
      .first
      .split('.')
      .map((p) => int.tryParse(p) ?? 0)
      .toList();
  final a = parts(latest), b = parts(current);
  for (int i = 0; i < a.length || i < b.length; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

/// Latest release and its APK for the first matching device ABI.
Future<ReleaseInfo> fetchLatestRelease(List<String> abis) async {
  final resp = await http.get(Uri.parse(_releasesApi),
      headers: {'Accept': 'application/vnd.github+json'});
  if (resp.statusCode != 200) {
    throw Exception('HTTP error: ${resp.statusCode}');
  }
  final json = jsonDecode(resp.body) as Map<String, dynamic>;
  final version = (json['tag_name'] as String).replaceFirst(RegExp('^v'), '');
  final assets = (json['assets'] as List).cast<Map<String, dynamic>>();
  for (final abi in abis) {
    for (final a in assets) {
      if ((a['name'] as String).endsWith('-$abi.apk')) {
        return ReleaseInfo(
            version: version, apkUrl: a['browser_download_url'] as String);
      }
    }
  }
  throw Exception(tr('У релізі $version немає APK для цього пристрою',
      'В релизе $version нет APK для этого устройства'));
}

/// Downloads [url] to [path], reporting progress 0..1 (null if size unknown).
Future<void> downloadFile(
    String url, String path, void Function(double?) onProgress) async {
  final client = http.Client();
  try {
    final resp = await client.send(http.Request('GET', Uri.parse(url)));
    if (resp.statusCode != 200) {
      throw Exception('HTTP error: ${resp.statusCode}');
    }
    final file = File(path);
    await file.parent.create(recursive: true);
    final sink = file.openWrite();
    final total = resp.contentLength;
    int received = 0;
    try {
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress(total != null && total > 0 ? received / total : null);
      }
    } finally {
      await sink.close();
    }
  } finally {
    client.close();
  }
}

// ─── Entry point ──────────────────────────────────────────────────────────────

const String _prefsDarkKey = 'darkTheme';
const String _prefsLangKey = 'language';

/// Current theme; changed from the settings tab and saved to prefs.
final ValueNotifier<ThemeMode> themeMode = ValueNotifier(ThemeMode.light);

enum AppLang { uk, ru }

/// Current UI language; changed from the settings tab and saved to prefs.
final ValueNotifier<AppLang> appLang = ValueNotifier(AppLang.uk);

/// Picks the string for the current language.
String tr(String uk, String ru) => appLang.value == AppLang.ru ? ru : uk;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  if (prefs.getBool(_prefsDarkKey) ?? false) themeMode.value = ThemeMode.dark;
  if (prefs.getString(_prefsLangKey) == AppLang.ru.name) {
    appLang.value = AppLang.ru;
  }
  runApp(const SvitloApp());
}

void setDarkTheme(bool dark) {
  themeMode.value = dark ? ThemeMode.dark : ThemeMode.light;
  SharedPreferences.getInstance()
      .then((prefs) => prefs.setBool(_prefsDarkKey, dark));
}

void setLanguage(AppLang lang) {
  appLang.value = lang;
  SharedPreferences.getInstance()
      .then((prefs) => prefs.setString(_prefsLangKey, lang.name));
}

ThemeData _buildTheme(AppColors c, Brightness brightness) {
  return ThemeData(
    brightness: brightness,
    scaffoldBackgroundColor: c.background,
    colorScheme: brightness == Brightness.dark
        ? ColorScheme.dark(
            surface: c.background, primary: c.primary, secondary: c.green)
        : ColorScheme.light(
            surface: c.background, primary: c.primary, secondary: c.green),
    cardColor: c.card,
    extensions: [c],
    textTheme: TextTheme(
      bodyMedium: TextStyle(color: c.text, fontSize: 16),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: c.primary,
        foregroundColor: Color(0xFFFFFFFF),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
        ),
      ),
    ),
  );
}

class SvitloApp extends StatelessWidget {
  const SvitloApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeMode,
      builder: (context, mode, child) => MaterialApp(
        title: '⚡ Svitlo',
        debugShowCheckedModeBanner: false,
        theme: _buildTheme(AppColors.light, Brightness.light),
        darkTheme: _buildTheme(AppColors.dark, Brightness.dark),
        themeMode: mode,
        home: const HomePage(),
      ),
    );
  }
}

// ─── Home page ────────────────────────────────────────────────────────────────

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

enum _Tab { today, tomorrow, settings }

class _HomePageState extends State<HomePage> {
  static const String _prefsQueueKey = 'selectedQueue';
  static const String _prefsGroupKey = 'groupSlots';
  static const String _prefsMergeSubKey = 'mergeSubqueues';

  List<ScheduleRow> _rows = [];
  List<ScheduleRow> _tomorrowRows = [];
  List<String> _queues = [];
  String _selectedQueue = '1(1,2)';
  String _updatedTime = '';
  Object? _loadError;
  bool _loading = false;
  bool _groupSlots = false;
  bool _mergeSub = false;
  _Tab _tab = _Tab.today;

  // Countdown state
  PowerStatus? _countdownStatus;
  int _remainingSec = 0;
  bool _countdownFound = false;

  Timer? _ticker;

  // Update state
  String? _appVersion;
  List<String> _abis = [];
  String _cacheDir = '';
  bool _checkingUpdate = false;
  bool _downloading = false;
  double? _downloadProgress;

  AppColors get c => AppColors.of(context);

  @override
  void initState() {
    super.initState();
    appLang.addListener(_onLangChanged);
    _startTicker();
    _restoreQueue().then((_) => _load());
    _loadAppInfo();
  }

  Future<void> _loadAppInfo() async {
    try {
      final info = await _updater.invokeMapMethod<String, dynamic>('appInfo');
      if (info == null || !mounted) return;
      setState(() {
        _appVersion = info['version'] as String?;
        _abis = (info['abis'] as List).cast<String>();
        _cacheDir = info['cacheDir'] as String;
      });
    } on MissingPluginException {
      // Not Android — no version info / updates.
    }
  }

  void _showSnack(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _checkUpdate() async {
    final current = _appVersion;
    if (current == null || _checkingUpdate || _downloading) return;
    setState(() => _checkingUpdate = true);
    ReleaseInfo release;
    try {
      release = await fetchLatestRelease(_abis);
    } catch (err) {
      if (!mounted) return;
      setState(() => _checkingUpdate = false);
      _showSnack(isNetworkError(err)
          ? tr('❌ Немає підключення до інтернету',
              '❌ Нет подключения к интернету')
          : tr('❌ Не вдалося перевірити оновлення: $err',
              '❌ Не удалось проверить обновления: $err'));
      return;
    }
    if (!mounted) return;
    setState(() => _checkingUpdate = false);

    if (!isNewerVersion(release.version, current)) {
      _showSnack(tr('У вас остання версія ($current)',
          'У вас последняя версия ($current)'));
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Доступна версія ${release.version}',
            'Доступна версия ${release.version}')),
        content: Text(tr(
            'Поточна версія: $current.\n'
                'Завантажити та встановити оновлення?',
            'Текущая версия: $current.\n'
                'Скачать и установить обновление?')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Пізніше', 'Позже')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Оновити', 'Обновить')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _downloading = true;
      _downloadProgress = 0;
    });
    try {
      final path = '$_cacheDir/updates/svitlo-${release.version}.apk';
      await downloadFile(release.apkUrl, path, (p) {
        if (mounted) setState(() => _downloadProgress = p);
      });
      await _updater.invokeMethod('installApk', {'path': path});
    } catch (err) {
      if (mounted) _showSnack(tr('❌ Не вдалося завантажити оновлення: $err',
          '❌ Не удалось скачать обновление: $err'));
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _restoreQueue() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_prefsQueueKey);
    final group = prefs.getBool(_prefsGroupKey) ?? false;
    final mergeSub = prefs.getBool(_prefsMergeSubKey) ?? false;
    if (!mounted) return;
    setState(() {
      if (saved != null) _selectedQueue = saved;
      _groupSlots = group;
      _mergeSub = mergeSub;
    });
  }

  /// Rows as shown: merged into blocks when grouping is on.
  List<ScheduleRow> _view(List<ScheduleRow> rows) =>
      _groupSlots ? groupRows(_selectedQueue, rows, mergeSub: _mergeSub) : rows;

  void _setGroupSlots(bool value) {
    setState(() {
      _groupSlots = value;
      final info = currentSlotInfo(_selectedQueue, _view(_rows),
          mergeSub: _mergeSub);
      _countdownFound = info.found;
      _countdownStatus = info.found ? info.status : null;
      _remainingSec = info.remainingSec;
    });
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setBool(_prefsGroupKey, value));
  }

  void _setMergeSub(bool value) {
    setState(() {
      _mergeSub = value;
      final info = currentSlotInfo(_selectedQueue, _view(_rows),
          mergeSub: _mergeSub);
      _countdownFound = info.found;
      _countdownStatus = info.found ? info.status : null;
      _remainingSec = info.remainingSec;
    });
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setBool(_prefsMergeSubKey, value));
  }

  @override
  void dispose() {
    appLang.removeListener(_onLangChanged);
    _ticker?.cancel();
    super.dispose();
  }

  void _onLangChanged() => setState(() {});

  String get _statusText {
    if (_loading) return tr('Завантаження...', 'Загрузка...');
    final err = _loadError;
    if (err != null) {
      return isNetworkError(err)
          ? tr('❌ Немає підключення до інтернету',
              '❌ Нет подключения к интернету')
          : tr('❌ Помилка: $err', '❌ Ошибка: $err');
    }
    if (_updatedTime.isEmpty) return '';
    return tr('Оновлено: $_updatedTime', 'Обновлено: $_updatedTime');
  }

  void _startTicker() {
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_rows.isEmpty) return;
      final info = currentSlotInfo(_selectedQueue, _view(_rows),
          mergeSub: _mergeSub);
      setState(() {
        _countdownFound = info.found;
        _countdownStatus = info.found ? info.status : null;
        _remainingSec = info.remainingSec;
      });
    });
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _loadError = null;
      _rows = [];
      _tomorrowRows = [];
      _countdownFound = false;
    });

    try {
      final tables = await parseUZSchedule();
      final rows = tables.first;
      final tomorrowRows = tables.length > 1 ? tables[1] : <ScheduleRow>[];
      final queues = collectQueues([...rows, ...tomorrowRows]);

      final info = currentSlotInfo(_selectedQueue, _view(rows),
          mergeSub: _mergeSub);

      if (!mounted) return;
      setState(() {
        _rows = rows;
        _tomorrowRows = tomorrowRows;
        _queues = queues;
        _updatedTime = _nowTime();
        _loading = false;
        _countdownFound = info.found;
        _countdownStatus = info.found ? info.status : null;
        _remainingSec = info.remainingSec;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = err;
      });
    }
  }

  String _nowTime() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}';
  }

  void _selectQueue(String q) {
    setState(() {
      _selectedQueue = q;
      final info = currentSlotInfo(q, _view(_rows),
          mergeSub: _mergeSub);
      _countdownFound = info.found;
      _countdownStatus = info.found ? info.status : null;
      _remainingSec = info.remainingSec;
    });
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setString(_prefsQueueKey, q));
  }

  Future<void> _openSite() async {
    final ok = await launchUrl(Uri.parse(_scheduleUrl),
        mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                tr('Не вдалося відкрити сайт', 'Не удалось открыть сайт'))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    // Status bar icons must contrast with the background in both themes.
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: c.background,
        extendBody: true,
        body: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(),
              ...switch (_tab) {
                _Tab.today => [
                    _buildCountdownCard(),
                    _buildStatusBar(),
                    Expanded(child: _buildScheduleList()),
                  ],
                _Tab.tomorrow => [
                    _buildStatusBar(),
                    Expanded(child: _buildTomorrowList()),
                  ],
                _Tab.settings => [
                    Expanded(child: _buildSettings()),
                  ],
              },
            ],
          ),
        ),
        bottomNavigationBar: _buildBottomBar(),
      ),
    );
  }

  // ── Bottom bar ──

  Widget _buildBottomBar() {
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
              color: Color(0xFF000000).withAlpha(25),
              blurRadius: 20,
              offset: Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          children: [
            _bottomItem(Icons.today_rounded, tr('Сьогодні', 'Сегодня'),
                _tab == _Tab.today, () => setState(() => _tab = _Tab.today)),
            _bottomItem(Icons.event_rounded, 'Завтра',
                _tab == _Tab.tomorrow, () => setState(() => _tab = _Tab.tomorrow)),
            _bottomItem(Icons.tune_rounded, tr('Налаштування', 'Настройки'),
                _tab == _Tab.settings, () => setState(() => _tab = _Tab.settings)),
            _bottomItem(Icons.open_in_new_rounded, 'Сайт', false, _openSite),
          ],
        ),
      ),
    );
  }

  Widget _bottomItem(
      IconData icon, String label, bool selected, VoidCallback onTap) {
    final color = selected ? c.primary : c.subtext;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: selected ? c.primaryBg : Color(0x00000000),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(height: 3),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Header ──

  Widget _buildHeader() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF7B6ADE), Color(0xFF9F8FEF)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Color(0xFF6C5ECF).withAlpha(70),
            blurRadius: 18,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('⚡', style: TextStyle(fontSize: 22)),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'UZ Hodosivka · Svitlo',
                  style: TextStyle(
                    color: Color(0xFFFFFFFF),
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
              GestureDetector(
                onTap: _load,
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: Color(0x30FFFFFF),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: _loading
                      ? const Padding(
                          padding: EdgeInsets.all(8),
                          child: CircularProgressIndicator(
                            color: Color(0xFFFFFFFF),
                            strokeWidth: 2,
                          ),
                        )
                      : const Icon(Icons.refresh_rounded,
                          color: Color(0xFFFFFFFF), size: 20),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          GestureDetector(
            onTap: () => setState(() => _tab = _Tab.settings),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: Color(0x28FFFFFF),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                tr('Група $_selectedQueue', 'Группа $_selectedQueue'),
                style: const TextStyle(
                  color: Color(0xFFFFFFFF),
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Settings ──

  Widget _buildSettings() {
    final options = {..._queues, _selectedQueue}.toList()..sort();
    final dark = themeMode.value == ThemeMode.dark;
    final ru = appLang.value == AppLang.ru;
    // Builder: context below the Scaffold, so the bottom padding includes the
    // floating bottom bar (extendBody) and the last card isn't hidden by it.
    return Builder(builder: (context) => SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
          16, 14, 16, 16 + MediaQuery.paddingOf(context).bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _settingsCard(tr('Оберіть групу', 'Выберите группу'), [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: options
                  .map((q) =>
                      _chip(q, q == _selectedQueue, () => _selectQueue(q)))
                  .toList(),
            ),
          ]),
          const SizedBox(height: 12),
          _settingsCard(tr('Групувати час', 'Группировать время'), [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _chip(tr('Увімк.', 'Вкл.'), _groupSlots,
                    () => _setGroupSlots(true)),
                _chip(tr('Вимк.', 'Выкл.'), !_groupSlots,
                    () => _setGroupSlots(false)),
              ],
            ),
          ]),
          const SizedBox(height: 12),
          _settingsCard(tr("Об'єднувати час підчерги",
              'Объединять время подочереди'), [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _chip(tr('Увімк.', 'Вкл.'), _mergeSub,
                    () => _setMergeSub(true)),
                _chip(tr('Вимк.', 'Выкл.'), !_mergeSub,
                    () => _setMergeSub(false)),
              ],
            ),
          ]),
          const SizedBox(height: 12),
          _settingsCard('Тема', [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _chip(tr('☀️ Світла', '☀️ Светлая'), !dark,
                    () => setDarkTheme(false)),
                _chip(tr('🌙 Темна', '🌙 Тёмная'), dark,
                    () => setDarkTheme(true)),
              ],
            ),
          ]),
          const SizedBox(height: 12),
          _settingsCard(tr('Мова', 'Язык'), [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _chip('УКР', !ru, () => setLanguage(AppLang.uk)),
                _chip('РУ', ru, () => setLanguage(AppLang.ru)),
              ],
            ),
          ]),
          const SizedBox(height: 12),
          _settingsCard(tr('Оновлення', 'Обновления'), [
            Text(
              tr('Поточна версія: ${_appVersion ?? '—'}',
                  'Текущая версия: ${_appVersion ?? '—'}'),
              style: TextStyle(color: c.subtext, fontSize: 14),
            ),
            const SizedBox(height: 12),
            if (_downloading) ...[
              LinearProgressIndicator(
                value: _downloadProgress,
                color: c.primary,
                backgroundColor: c.primaryBg,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 6),
              Text(
                _downloadProgress == null
                    ? tr('Завантаження...', 'Загрузка...')
                    : tr('Завантаження ${(_downloadProgress! * 100).round()}%',
                        'Загрузка ${(_downloadProgress! * 100).round()}%'),
                style: TextStyle(color: c.subtext, fontSize: 12),
              ),
            ] else
              ElevatedButton.icon(
                onPressed: _appVersion == null || _checkingUpdate
                    ? null
                    : _checkUpdate,
                icon: _checkingUpdate
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            color: c.primary, strokeWidth: 2),
                      )
                    : const Icon(Icons.system_update_rounded),
                label: Text(tr('Перевірити оновлення', 'Проверить обновления')),
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size.fromHeight(52),
                  textStyle: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
          ]),
        ],
      ),
    ));
  }

  Widget _settingsCard(String title, List<Widget> children) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: TextStyle(
              color: c.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  Widget _chip(String label, bool isSelected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? c.primary : c.primaryBg,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? Color(0xFFFFFFFF) : c.primary,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
            fontSize: 13,
          ),
        ),
      ),
    );
  }

  // ── Countdown card ──

  Widget _buildCountdownCard() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        child: _countdownFound && _countdownStatus != null
            ? _countdownActive(_countdownStatus!, _remainingSec)
            : _countdownEmpty(),
      ),
    );
  }

  Widget _countdownEmpty() {
    return Container(
      key: const ValueKey('empty'),
      height: 110,
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Color(0xFF000000).withAlpha(12),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Center(
        child: _loading
            ? SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(
                    color: c.primary, strokeWidth: 2.5))
            : Text('—',
                style: TextStyle(color: c.subtext, fontSize: 36)),
      ),
    );
  }

  Widget _countdownActive(PowerStatus status, int remaining) {
    final isLight = status == PowerStatus.light;
    final accent = isLight ? c.green : c.red;
    final bgColor = isLight ? c.greenBg : c.redBg;
    final label = isLight
        ? tr('Є світло ще', 'Свет есть ещё')
        : tr('Відключення ще', 'Отключение ещё');
    final icon = isLight ? '💡' : '🚫';

    return Container(
      key: ValueKey(status),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: accent.withAlpha(60),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: accent.withAlpha(30),
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: Row(
        children: [
          // Timer section
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text(icon, style: const TextStyle(fontSize: 16)),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: TextStyle(
                        color: accent,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  formatDuration(remaining),
                  style: TextStyle(
                    color: accent,
                    fontSize: 42,
                    fontWeight: FontWeight.w800,
                    fontFeatures: [const FontFeature.tabularFigures()],
                    height: 1.1,
                  ),
                ),
              ],
            ),
          ),
          // Refresh button
          GestureDetector(
            onTap: _load,
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: accent.withAlpha(25),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: accent.withAlpha(60), width: 1),
              ),
              child: Icon(Icons.refresh_rounded, color: accent, size: 22),
            ),
          ),
        ],
      ),
    );
  }

  // ── Status bar ──

  Widget _buildStatusBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
      child: Text(
        _statusText,
        style: TextStyle(color: c.subtext, fontSize: 11),
        textAlign: TextAlign.center,
      ),
    );
  }

  // ── Schedule list ──

  Widget _buildScheduleList() {
    if (_rows.isEmpty) {
      return const SizedBox.shrink();
    }

    final rows = _view(_rows);
    final currentIdx = rows.indexWhere((r) => isCurrentTimeInRange(r.hours));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
          child: Text(
            tr('Розклад відключень', 'График отключений'),
            style: TextStyle(
              color: c.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Expanded(
          child: _ScheduleListView(
            rows: rows,
            selectedQueue: _selectedQueue,
            mergeSub: _mergeSub,
            currentIdx: currentIdx,
          ),
        ),
      ],
    );
  }

  Widget _buildTomorrowList() {
    if (_rows.isEmpty) {
      return const SizedBox.shrink();
    }

    if (_tomorrowRows.isEmpty) {
      return Padding(
        padding: EdgeInsets.fromLTRB(20, 40, 20, 0),
        child: Text(
          tr('Графік на завтра ще не опубліковано',
              'График на завтра ещё не опубликован'),
          textAlign: TextAlign.center,
          style: TextStyle(color: c.subtext, fontSize: 15),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
          child: Text(
            tr('Розклад на завтра', 'График на завтра'),
            style: TextStyle(
              color: c.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Expanded(
          child: _ScheduleListView(
            rows: _view(_tomorrowRows),
            selectedQueue: _selectedQueue,
            mergeSub: _mergeSub,
            currentIdx: -1,
            highlightCurrent: false,
          ),
        ),
      ],
    );
  }
}

// ─── Schedule list view with auto-scroll ─────────────────────────────────────

class _ScheduleListView extends StatefulWidget {
  final List<ScheduleRow> rows;
  final String selectedQueue;
  final bool mergeSub;
  final int currentIdx;
  final bool highlightCurrent;

  const _ScheduleListView({
    required this.rows,
    required this.selectedQueue,
    required this.mergeSub,
    required this.currentIdx,
    this.highlightCurrent = true,
  });

  @override
  State<_ScheduleListView> createState() => _ScheduleListViewState();
}

class _ScheduleListViewState extends State<_ScheduleListView> {
  final ScrollController _scrollCtrl = ScrollController();
  static const double _cardHeight = 76.0;

  @override
  void initState() {
    super.initState();
    _scrollToCurrentSlot();
  }

  @override
  void didUpdateWidget(_ScheduleListView old) {
    super.didUpdateWidget(old);
    if (old.currentIdx != widget.currentIdx ||
        old.rows.length != widget.rows.length) {
      _scrollToCurrentSlot();
    }
  }

  void _scrollToCurrentSlot() {
    if (widget.currentIdx < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          widget.currentIdx * _cardHeight,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      controller: _scrollCtrl,
      // Extra bottom padding so the last card isn't hidden by the floating bar.
      padding: EdgeInsets.fromLTRB(
          16, 0, 16, 16 + MediaQuery.paddingOf(context).bottom),
      itemCount: widget.rows.length,
      itemExtent: _cardHeight,
      itemBuilder: (_, i) {
        final row = widget.rows[i];
        final status = slotStatus(widget.selectedQueue, row.queues,
            mergeSub: widget.mergeSub);
        final isCurrent =
            widget.highlightCurrent && isCurrentTimeInRange(row.hours);
        return _TimeCard(hours: row.hours, status: status, isCurrent: isCurrent);
      },
    );
  }
}

// ─── Time card widget ─────────────────────────────────────────────────────────

class _TimeCard extends StatelessWidget {
  final String hours;
  final PowerStatus status;
  final bool isCurrent;

  const _TimeCard({
    required this.hours,
    required this.status,
    required this.isCurrent,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final isLight = status == PowerStatus.light;
    final accent = isLight ? c.green : c.red;
    final statusText =
        isLight ? tr('Є світло', 'Есть свет') : tr('Відключення', 'Отключение');
    final statusIcon = isLight ? '💡' : '🚫';

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        height: 68,
        decoration: BoxDecoration(
          color: isCurrent
              ? (isLight ? c.greenBg : c.redBg)
              : c.card,
          borderRadius: BorderRadius.circular(16),
          border: isCurrent
              ? Border.all(color: accent.withAlpha(100), width: 1.5)
              : Border.all(color: c.border, width: 1),
          boxShadow: isCurrent
              ? [
                  BoxShadow(
                    color: accent.withAlpha(30),
                    blurRadius: 10,
                    offset: Offset(0, 4),
                  ),
                ]
              : [
                  BoxShadow(
                    color: Color(0xFF000000).withAlpha(8),
                    blurRadius: 6,
                    offset: Offset(0, 2),
                  ),
                ],
        ),
        child: Row(
          children: [
            // Left accent pill
            Container(
              width: 5,
              margin: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.only(
                  topRight: Radius.circular(4),
                  bottomRight: Radius.circular(4),
                ),
              ),
            ),
            const SizedBox(width: 14),
            // Hours
            SizedBox(
              width: 108,
              child: Text(
                hours,
                style: TextStyle(
                  color: c.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            // Status
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(statusIcon, style: const TextStyle(fontSize: 14)),
                  const SizedBox(width: 5),
                  Text(
                    statusText,
                    style: TextStyle(
                      color: accent,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            // Dot badge
            Container(
              width: 10,
              height: 10,
              margin: const EdgeInsets.only(right: 16),
              decoration: BoxDecoration(
                color: accent,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: accent.withAlpha(80),
                    blurRadius: 6,
                    spreadRadius: 1,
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
