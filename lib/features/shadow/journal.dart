import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../models/audio_file.dart';
import '../../models/sentence.dart';
import 'plan.dart';
import 'training.dart';
import 'timeline.dart';
import 'groups.dart';

class Lesson {
  final AudioFile file;
  final List<Sentence> original;
  late List<Sentence> lines;
  Map<String, Record> archived = {};
  bool manual = false;
  List<Cue>? _importedWords, _importedPhrases;
  Timeline get originalTimeline => Timeline(
    original,
    _importedWords ?? words,
    _importedPhrases ?? phrases,
    file.durationMs,
  );

  void replaceCues({List<Cue>? newWords, List<Cue>? newPhrases}) {
    if (newWords != null) {
      words = newWords;
      _importedWords = null;
    }
    if (newPhrases != null) {
      manual = false;
      phrases = newPhrases;
      _importedPhrases = null;
    }
  }

  Timeline get timeline => Timeline(lines, words, phrases, file.durationMs);
  final SharedPreferences prefs;
  Lesson(this.file, this.original, this.prefs) {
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
    original.length,
    original.first.startTimeMs,
    original.last.endTimeMs,
    original.first.text,
    original.last.text,
  ]);
  Map<int, Record> records = {};
  List<Cue> words = [], phrases = [];
  int historyMs = 0;
  Map<String, DailyTotals> daily = {};
  Map? saved, queue;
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
    manual = false;
    lines = original;
    _importedWords = null;
    _importedPhrases = null;
    archived = {};
    records = {};
    words = [];
    phrases = [];
    saved = null;
    queue = null;
    historyMs = 0;
    daily = {};
    final fallback =
        prefs.getString(folderKey) ?? prefs.getString('${prefix}default');
    selected = fallback == null
        ? Plan.presets()[1]
        : Plan.parse(jsonDecode(fallback));
    if (raw['lesson'] == signature) {
      _apply(raw);
      queue = raw['queue'] as Map?;
    } else {
      final rawCues = prefs.getString('shadow.media.words.${file.id}');
      if (rawCues != null) {
        final data = jsonDecode(rawCues);
        words = Cue.parse(data['words']);
        phrases = Cue.parse(data['phrases']);
      }
    }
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
    final lines = m['timeline'] == null
        ? original
        : Timeline.decode(m['timeline'], original, file.durationMs);
    final archive = <String, Record>{};
    (m['archived'] as Map?)?.forEach((k, v) => archive[k] = Record.parse(v));
    final next = <int, Record>{};
    (m['records'] as Map).forEach((k, v) {
      final i = int.parse(k);
      if (i < 0 || i >= lines.length) throw const FormatException('句号超出范围');
      next[i] = Record.parse(v);
    });
    final selectedPlan = Plan.parse(m['selected']);
    final w = Cue.parse(m['words']), ph = Cue.parse(m['phrases']);
    final baseWords = m['importedWords'] == null
        ? null
        : Cue.parse(m['importedWords']);
    final basePhrases = m['importedPhrases'] == null
        ? null
        : Cue.parse(m['importedPhrases']);
    final checkpoint = m['saved'] as Map?;
    if (checkpoint != null) {
      final p = Progress.parse(checkpoint['progress']);
      final steps = buildClips(checkpoint, source: lines);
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
    manual = m['manual'] == true;
    this.lines = lines;
    archived = archive;
    daily = days;
    historyMs = history;
    _importedWords = baseWords;
    _importedPhrases = basePhrases;
    words = w;
    phrases = ph;
    selected = selectedPlan;
    records = next;
    saved = checkpoint;
    queue = null;
  }

  String export({bool local = false}) => jsonEncode({
    if (local && queue != null) 'queue': queue,
    'version': 1,
    'manual': manual,
    if (!identical(original, lines)) 'timeline': Timeline.encode(lines),
    if (_importedWords != null) 'importedWords': _importedWords,
    if (_importedPhrases != null) 'importedPhrases': _importedPhrases,
    'archived': archived,
    'historyMs': historyMs,
    'daily': daily,
    'lesson': signature,
    'records': records.map((i, v) => MapEntry('$i', v)),
    'selected': selected,
    'words': words,
    'phrases': phrases,
    'saved': saved,
  });
  // Match by text boundaries, not sentence number: splitting one line must
  // never transfer its completion count to the following sentence.
  Future<void> calibrate(Timeline edited) async {
    final before = export();
    final data = jsonDecode(before) as Map;
    final oldSpans = Timeline.spans(lines),
        newSpans = Timeline.spans(edited.lines);
    final pool = Map<String, Record>.of(archived);
    for (final entry in records.entries) {
      pool[oldSpans[entry.key].toString()] = entry.value;
    }
    final next = <String, Record>{};
    for (final (i, span) in newSpans.indexed) {
      final existing = pool.remove(span.toString());
      if (existing != null) next['$i'] = existing;
    }
    data['archived'] = pool;
    data['records'] = next;
    data['timeline'] = identical(edited.lines, original)
        ? null
        : Timeline.encode(edited.lines);
    // Keep the imported cue positions so restoring after a clipped shift is lossless.
    final base = originalTimeline;
    data['importedWords'] = jsonEncode(base.words) == jsonEncode(edited.words)
        ? null
        : base.words;
    data['importedPhrases'] =
        jsonEncode(base.phrases) == jsonEncode(edited.phrases)
        ? null
        : base.phrases;
    data['words'] = edited.words;
    data['phrases'] = edited.phrases;
    final setup = data['saved'] as Map?;
    if (setup != null) {
      final p = Progress.parse(setup['progress']);
      var compatible =
          oldSpans.length == newSpans.length &&
          oldSpans.indexed.every((e) => e.$2 == newSpans[e.$1]);
      if (compatible) {
        final prior = buildClips(setup);
        if (Plan.parse(setup['plan']).unit == UnitKind.phrase) {
          setup['phrases'] = _drills(edited).map((c) => c.toJson()).toList();
        }
        final revised = buildClips(setup, source: edited.lines);
        compatible =
            prior.length == revised.length &&
            prior.indexed.every(
              (e) =>
                  e.$2.first == revised[e.$1].first &&
                  e.$2.phrase == revised[e.$1].phrase,
            );
        if (compatible && p.phase != Phase.done) {
          final c = prior[p.cursor], updated = revised[p.cursor];
          bool lineChanged(int? index) =>
              index != null &&
              (lines[index].startTimeMs != edited.lines[index].startTimeMs ||
                  lines[index].endTimeMs != edited.lines[index].endTimeMs);
          // A neighbouring edit may only change the scheduled padding.
          // Keep its resume point separate from the exact, unpadded loop.
          void restart(RoundPosition position, int length) {
            if (position.phase == Phase.tail) {
              position.offset = length;
              return;
            }
            position.phase = Phase.ready;
            position.remaining = 0;
            position.offset = 0;
            position.lowestRate = null;
            position.resetEvidence();
          }

          final scheduled = p.suspended ?? p;
          if (c.start != updated.start ||
              c.end != updated.end ||
              lineChanged(scheduled.startLine)) {
            final start = scheduled.startLine;
            restart(
              scheduled,
              start == null || start == updated.first
                  ? updated.length
                  : updated.end - edited.lines[start].startTimeMs,
            );
          }
          if (lineChanged(p.loopLine)) {
            final loop = edited.lines[p.loopLine!];
            restart(p, loop.endTimeMs - loop.startTimeMs);
          }
          setup['progress'] = p.toJson();
        }
        if (p.phase == Phase.done) compatible = false;
      }
      if (!compatible) {
        data['historyMs'] = historyMs + p.elapsed;
        data['saved'] = null;
      }
    }
    final updated = jsonEncode(data);
    _apply(jsonDecode(updated));
    try {
      await write();
    } catch (_) {
      _apply(jsonDecode(before));
      rethrow;
    }
  }

  Future<void> restore(String raw) async {
    _apply(jsonDecode(raw));
    await write();
  }

  Future<void> write() async {
    if (!await prefs.setString(key, export(local: true))) {
      throw StateError('无法保存跟读记录');
    }
  }

  List<Clip> buildClips(Map setup, {List<Sentence>? source}) => schedule(
    source ?? lines,
    Plan.parse(setup['plan']),
    first: setup['first'],
    last: setup['last'],
    duration: file.durationMs,
    phrases: Cue.parse(setup['phrases']),
    only: setup['only'] == null ? null : Set<int>.from(setup['only']),
  );
  List<Cue> get drills => _drills(timeline);
  List<Cue> _drills(Timeline source) {
    if (manual || source.phrases.isNotEmpty) return source.phrases;
    final out = <Cue>[];
    for (final line in source.lines) {
      final parts = Groups(line, source.words).phrases;
      if (parts.isNotEmpty &&
          (out.isEmpty || out.last.end <= parts.first.start)) {
        out.addAll(parts);
      }
    }
    return out;
  }

  Map begin(Plan plan, int first, int last, Set<int>? only) {
    final config = {
      'plan': plan.toJson(),
      'first': first,
      'last': last,
      'only': only?.toList(),
      'progress': Progress().toJson(),
      'phrases': plan.unit == UnitKind.phrase
          ? drills.map((p) => p.toJson()).toList()
          : [],
    };
    buildClips(config);
    historyMs += (saved?['progress']?['elapsed'] as int?) ?? 0;
    selected = plan.copy();
    return saved = config;
  }
}
