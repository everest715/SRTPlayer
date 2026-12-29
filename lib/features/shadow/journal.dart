import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../models/audio_file.dart';
import '../../models/sentence.dart';
import 'plan.dart';
import 'training.dart';

class Lesson {
  final AudioFile file;
  final List<Sentence> lines;
  final SharedPreferences prefs;
  Lesson(this.file, this.lines, this.prefs) {
    load();
  }
  String get student => prefs.getString('shadow.student') ?? '默认学生';
  List<String> get students =>
      prefs.getStringList('shadow.students') ?? ['默认学生'];
  String get prefix => 'shadow.${Uri.encodeComponent(student)}.';
  String get key => '${prefix}lesson.${file.id}';
  String get folderKey => '${prefix}folder.${file.folderId}';
  String get signature => jsonEncode([
    file.fileName,
    lines.length,
    lines.first.startTimeMs,
    lines.last.endTimeMs,
    lines.first.text,
    lines.last.text,
  ]);
  Map<int, Record> records = {};
  List<Cue> words = [], phrases = [];
  int historyMs = 0;
  Map<String, DailyTotals> daily = {};
  Map? saved;
  Map<String, Plan> custom = {};
  late Plan selected;
  Set<int> get hard => records.keys.where((i) => records[i]!.hard).toSet();
  void load() {
    custom = {};
    final plans = jsonDecode(prefs.getString('${prefix}plans') ?? '{}') as Map;
    for (final entry in plans.entries) {
      custom[entry.key] = Plan.parse(entry.value);
    }
    final raw = jsonDecode(prefs.getString(key) ?? '{}') as Map;
    records = {};
    words = [];
    phrases = [];
    saved = null;
    historyMs = 0;
    daily = {};
    final fallback =
        prefs.getString(folderKey) ?? prefs.getString('${prefix}default');
    selected = fallback == null
        ? Plan.presets()[1]
        : Plan.parse(jsonDecode(fallback));
    if (raw['lesson'] == signature) _apply(raw);
  }

  Future<void> switchStudent(String name) async {
    if (name.isEmpty) return;
    final list = students;
    if (!list.contains(name)) {
      await prefs.setStringList('shadow.students', [...list, name]);
    }
    await prefs.setString('shadow.student', name);
    load();
  }

  Future<void> savePlan(Plan plan, String scope) async {
    if (scope == '自定义') {
      custom[plan.name] = plan.copy();
      await prefs.setString('${prefix}plans', jsonEncode(custom));
    } else {
      await prefs.setString(
        scope == '文件夹' ? folderKey : '${prefix}default',
        jsonEncode(plan),
      );
    }
  }

  void _apply(Map m) {
    if (m['lesson'] != signature || m['version'] != 1) {
      throw const FormatException('请选择本课同版本的备份');
    }
    final next = <int, Record>{};
    (m['records'] as Map).forEach((k, v) {
      final i = int.parse(k);
      if (i < 0 || i >= lines.length) throw const FormatException('句号超出范围');
      next[i] = Record.parse(v);
    });
    final selectedPlan = Plan.parse(m['selected']);
    final w = Cue.parse(m['words']), ph = Cue.parse(m['phrases']);
    final checkpoint = m['saved'] as Map?;
    if (checkpoint != null) {
      final p = Progress.parse(checkpoint['progress']);
      final steps = buildClips(checkpoint);
      if (p.cursor < 0 ||
          p.cursor >= steps.length ||
          p.partialFrom.entries.any(
            (v) =>
                v.key < 0 ||
                v.key >= steps.length ||
                v.value < steps[v.key].first ||
                v.value > steps[v.key].last,
          ) ||
          p.finished.any((i) => i < 0 || i >= steps.length) ||
          {
            ...p.listened,
            ...p.practiced,
            ...p.normal,
            ...p.hidden,
            ...p.partial,
          }.any((i) => i < 0 || i >= lines.length)) {
        throw const FormatException('训练进度无效');
      }
      final c = steps[p.cursor];
      void checkPosition(RoundPosition pos, {int? loop}) {
        final start = loop ?? pos.startLine ?? c.first;
        if (start < c.first || start > c.last) {
          throw const FormatException('连读起点无效');
        }
        final length = loop != null
            ? lines[loop].endTimeMs - lines[loop].startTimeMs
            : start == c.first
            ? c.length
            : c.end - lines[start].startTimeMs;
        final limit = pos.phase == Phase.answer
            ? (length / (pos.overrideRate ?? c.rule.speed)).ceil()
            : 5000;
        if (length <= 0 ||
            pos.offset < 0 ||
            pos.offset > length ||
            pos.remaining < 0 ||
            pos.remaining > limit ||
            p.elapsed < 0 ||
            p.bonus < 0) {
          throw const FormatException('训练时间或次数无效');
        }
      }

      checkPosition(p, loop: p.loopLine);
      if (p.suspended != null) checkPosition(p.suspended!);
    }
    final history = m['historyMs'] ?? 0;
    if (history is! int || history < 0) throw const FormatException('练习时长无效');
    final days = <String, DailyTotals>{};
    (m['daily'] as Map?)?.forEach((k, v) {
      if (k is! String || k.length != 10 || DateTime.tryParse(k) == null) {
        throw const FormatException('日期无效');
      }
      days[k] = DailyTotals.parse(v);
    });
    daily = days;
    historyMs = history;
    words = w;
    phrases = ph;
    selected = selectedPlan;
    records = next;
    saved = checkpoint;
  }

  String export() => jsonEncode({
    'version': 1,
    'historyMs': historyMs,
    'daily': daily,
    'lesson': signature,
    'records': records.map((i, v) => MapEntry('$i', v)),
    'selected': selected,
    'words': words,
    'phrases': phrases,
    'saved': saved,
  });
  Future<void> restore(String raw) async {
    _apply(jsonDecode(raw));
    await write();
  }

  Future<void> write() async {
    if (!await prefs.setString(key, export())) throw StateError('无法保存跟读记录');
  }

  List<Clip> buildClips(Map setup) => schedule(
    lines,
    Plan.parse(setup['plan']),
    first: setup['first'],
    last: setup['last'],
    duration: file.durationMs,
    phrases: Cue.parse(setup['phrases']),
    only: setup['only'] == null ? null : Set<int>.from(setup['only']),
  );
  Map begin(Plan plan, int first, int last, Set<int>? only) {
    final config = {
      'plan': plan.toJson(),
      'first': first,
      'last': last,
      'only': only?.toList(),
      'progress': Progress().toJson(),
      'phrases': plan.unit == UnitKind.phrase
          ? phrases.map((p) => p.toJson()).toList()
          : [],
    };
    buildClips(config);
    historyMs += (saved?['progress']?['elapsed'] as int?) ?? 0;
    selected = plan.copy();
    return saved = config;
  }
}
