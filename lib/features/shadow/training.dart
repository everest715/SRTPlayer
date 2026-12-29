import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import '../../core/audio/audio_player_service.dart';
import '../../models/sentence.dart';
import 'plan.dart';

enum Phase { ready, audio, answer, tail, gap, done }

// Completed, whole-sentence attempts, grouped by local calendar day.
class DailyTotals {
  int heard = 0, practiced = 0, normal = 0, hidden = 0;
  DailyTotals();
  DailyTotals.parse(Map m) {
    heard = m['heard'];
    practiced = m['practiced'];
    normal = m['normal'];
    hidden = m['hidden'];
    if (heard < 0 ||
        practiced < 0 ||
        normal < 0 ||
        hidden < 0 ||
        normal > practiced ||
        hidden > practiced) {
      throw const FormatException('每日练习次数无效');
    }
  }
  void add(DailyTotals other) {
    heard += other.heard;
    practiced += other.practiced;
    normal += other.normal;
    hidden += other.hidden;
  }

  Map<String, int> toJson() => {
    'heard': heard,
    'practiced': practiced,
    'normal': normal,
    'hidden': hidden,
  };
}

enum ResponseLevel { fast, missed, followed, fluent }

final adaptiveRates = [for (int i = 10; i <= 40; i++) i / 20];

// Use local calendar dates, independent of daylight saving transitions.
int calendarDay(DateTime time) =>
    DateTime.utc(time.year, time.month, time.day).millisecondsSinceEpoch ~/
    Duration.millisecondsPerDay;
String dayLabel(int day) => DateTime.fromMillisecondsSinceEpoch(
  day * Duration.millisecondsPerDay,
  isUtc: true,
).toIso8601String().substring(0, 10);

class Record {
  static const offsets = [1, 3, 7, 14];
  int? firstDay, practiceDay;
  int reviews = 0;
  int? get nextReview {
    if (firstDay == null || mastered || reviews >= offsets.length) return null;
    return max(firstDay! + offsets[reviews], (practiceDay ?? firstDay!) + 1);
  }

  void practicedOn(int day) {
    if (practiceDay != null && day <= practiceDay!) return;
    final due = nextReview;
    if (due != null && day >= due) reviews++;
    firstDay ??= day;
    practiceDay = day;
  }

  double? preferred;

  int listens = 0, unclassified = 0;
  int count = 0, extra = 0, hidden = 0, normal = 0, last = 0;
  double fastest = 0;
  bool hard = false, mastered = false;
  Record();
  Record.parse(Map m) {
    preferred = (m['preferred'] as num?)?.toDouble();
    if (preferred != null && !adaptiveRates.contains(preferred)) {
      throw const FormatException('无效练习速度');
    }
    count = m['count'];
    listens = m['listens'] ?? 0;
    unclassified = m['unclassified'] ?? 0;
    extra = m['extra'];
    hidden = m['hidden'];
    normal = m['normal'];
    fastest = (m['fastest'] as num).toDouble();
    if (!m.containsKey('listens')) {
      // Prior versions included demonstrations in count and fastest.
      final known = max(normal, hidden);
      unclassified = max(0, count - known);
      count = known;
      fastest = normal > 0 ? 1 : 0;
    }
    last = m['last'];
    firstDay = m['firstDay'];
    practiceDay = m['practiceDay'];
    reviews = m['reviews'] ?? 0;
    // Older records only have a last activity time. Do not infer any completed reviews.
    if (!m.containsKey('firstDay') && count > 0 && last > 0) {
      firstDay = practiceDay = calendarDay(
        DateTime.fromMillisecondsSinceEpoch(last),
      );
    }
    if (reviews < 0 ||
        reviews > offsets.length ||
        (firstDay == null) != (practiceDay == null) ||
        (firstDay != null &&
            (firstDay! < 0 ||
                practiceDay! < firstDay! ||
                practiceDay! > 3000000))) {
      throw const FormatException('复习日期或次数无效');
    }
    hard = m['hard'];
    mastered = m['mastered'];
  }
  Map<String, dynamic> toJson() => {
    'preferred': preferred,
    'count': count,
    'listens': listens,
    'unclassified': unclassified,
    'extra': extra,
    'hidden': hidden,
    'normal': normal,
    'firstDay': firstDay,
    'practiceDay': practiceDay,
    'reviews': reviews,
    'last': last,
    'fastest': fastest,
    'hard': hard,
    'mastered': mastered,
  };
}

class RoundPosition {
  int offset = 0, remaining = 0;
  Phase phase = Phase.ready;
  bool repeat = false, legacyHint = false;
  final hints = <int>{};
  final rates = <int, double>{};
  void rememberRate(int line, double rate) {
    rates[line] = min(rate, rates[line] ?? rate);
  }

  bool get assisted => legacyHint || hints.isNotEmpty;
  void resetEvidence() {
    hints.clear();
    rates.clear();
    legacyHint = false;
  }

  int? startLine;
  double? overrideRate, lowestRate;
  void restorePosition(Map m) {
    offset = m['offset'];
    remaining = m['remaining'];
    phase = Phase.values.byName(m['phase']);
    repeat = m['repeat'];
    startLine = m['startLine'];
    overrideRate = (m['overrideRate'] as num?)?.toDouble();
    lowestRate = (m['lowestRate'] as num?)?.toDouble();
    rates.clear();
    (m['rates'] as Map?)?.forEach(
      (k, v) => rates[int.parse(k)] = (v as num).toDouble(),
    );
    for (final rate in [overrideRate, lowestRate, ...rates.values]) {
      if (rate != null && !adaptiveRates.contains(rate)) {
        throw const FormatException('无效播放速度');
      }
    }
    legacyHint = m['assisted'] ?? false;
    hints
      ..clear()
      ..addAll(List<int>.from(m['hints'] ?? []));
  }

  Map<String, dynamic> positionJson() => {
    'offset': offset,
    'remaining': remaining,
    'phase': phase.name,
    'repeat': repeat,
    'startLine': startLine,
    'overrideRate': overrideRate,
    'lowestRate': lowestRate,
    'rates': rates.map((k, v) => MapEntry('$k', v)),
    'assisted': legacyHint,
    'hints': hints.toList(),
  };
}

class Progress extends RoundPosition {
  int cursor = 0, elapsed = 0, bonus = 0, loops = 0;
  int? loopLine;
  final partialFrom = <int, int>{};
  final listened = <int>{}, practiced = <int>{};
  RoundPosition? suspended;
  Prompt? promptOverride;
  final finished = <int>{},
      normal = <int>{},
      hidden = <int>{},
      partial = <int>{};
  Progress();
  Progress.parse(Map m) {
    restorePosition(m);
    cursor = m['cursor'];
    elapsed = m['elapsed'];
    bonus = m['bonus'];
    loops = m['loops'] ?? 0;
    loopLine = m['loopLine'];
    if (loopLine != null) {
      suspended = RoundPosition()..restorePosition(m['suspended']);
      if (loops < 0 || suspended!.phase == Phase.done) {
        throw const FormatException('循环记录无效');
      }
    }
    if (m['promptOverride'] != null) {
      promptOverride = Prompt.values.byName(m['promptOverride']);
    }
    (m['partialFrom'] as Map?)?.forEach(
      (k, v) => partialFrom[int.parse(k)] = v,
    );
    listened.addAll(List<int>.from(m['listened'] ?? []));
    practiced.addAll(List<int>.from(m['practiced'] ?? []));
    finished.addAll(List<int>.from(m['finished']));
    partial.addAll(List<int>.from(m['partial'] ?? []));
    normal.addAll(List<int>.from(m['normal']));
    hidden.addAll(List<int>.from(m['hidden']));
  }
  Map<String, dynamic> toJson() => {
    ...positionJson(),
    'cursor': cursor,
    'elapsed': elapsed,
    'bonus': bonus,
    'loops': loops,
    'loopLine': loopLine,
    'suspended': suspended?.positionJson(),
    'promptOverride': promptOverride?.name,
    'partialFrom': partialFrom.map((k, v) => MapEntry('$k', v)),
    'listened': listened.toList(),
    'practiced': practiced.toList(),
    'finished': finished.toList(),
    'partial': partial.toList(),
    'normal': normal.toList(),
    'hidden': hidden.toList(),
  };
}

bool canAdaptClip(Plan plan, Clip clip) =>
    plan.adaptive &&
    clip.first == clip.last &&
    !clip.review &&
    clip.phrase == null &&
    clip.rule.practice == Practice.shadow;

double plannedSpeed(Plan plan, Clip clip, Map<int, Record> records) =>
    (canAdaptClip(plan, clip) ? records[clip.first]?.preferred : null) ??
    clip.rule.speed;

int estimateTraining(Plan plan, List<Clip> clips, Map<int, Record> records) {
  int total = 0;
  for (final (i, c) in clips.indexed) {
    final changed = i > 0 && clips[i - 1].first != c.first;
    final prepare = i == 0 || changed ? plan.ready : 0;
    final ms = (c.length / plannedSpeed(plan, c, records)).ceil();
    total +=
        max(prepare, -c.rule.delay) +
        (changed ? plan.gap : 0) +
        plan.tail +
        ms * (c.rule.practice == Practice.echo ? 2 : 1);
  }
  return total;
}

class Training extends ChangeNotifier {
  Training(
    this.audio,
    this.lines,
    this.plan,
    this.clips,
    this.records,
    this.p,
    this.persist, {
    this.daily,
    this.requireRounds = false,
  }) {
    if (p.cursor < 0 || p.cursor >= clips.length) {
      throw const FormatException('训练记录超出范围');
    }
    // Interruptions must also pause the countdown while the player is silent.
    _interruption = audio.interruptions.listen((_) => pause());
  }
  late final StreamSubscription<void> _interruption;
  final AudioPlayerService audio;
  final List<Sentence> lines;
  final Plan plan;
  final List<Clip> clips;
  final Map<int, Record> records;
  final Progress p;
  final void Function() persist;
  final Map<String, DailyTotals>? daily;
  final bool requireRounds;
  Clip get scheduled => clips[p.cursor];
  late Clip _clip = _activeClip();
  Clip get clip => _clip;

  Clip _activeClip() {
    final c = scheduled, first = p.startLine;
    final loop = p.loopLine;
    if (loop != null) {
      final line = lines[loop];
      return Clip(
        loop,
        loop,
        line.startTimeMs,
        c.phrase == null ? min(line.endTimeMs, c.end) : line.endTimeMs,
        Round(Practice.shadow, c.rule.speed, c.rule.prompt),
        c.round,
        c.cycle,
      );
    }
    if (first == null || first == c.first) return c;
    return Clip(
      first,
      c.last,
      lines[first].startTimeMs,
      c.end,
      c.rule,
      c.round,
      c.cycle,
      label: c.label,
    );
  }

  bool get canAdapt => !continuous && !looping && canAdaptClip(plan, clip);
  double get speed =>
      p.overrideRate ??
      (canAdapt ? plannedSpeed(plan, clip, records) : clip.rule.speed);
  List<double> get options => plan.adaptive ? adaptiveRates : speeds;
  int get speedIndex => options.indexOf(speed);

  void respond(ResponseLevel level) {
    if (!canAdapt || done || _closed) return;
    final current = speed;
    final r = record(sentence);
    if (level == ResponseLevel.fluent) {
      r.preferred = 1;
      next();
      return;
    }
    final delta = switch (level) {
      ResponseLevel.fast => -2,
      ResponseLevel.followed => 1,
      _ => 0,
    };
    r.preferred = ((current * 20).round() + delta).clamp(10, 40) / 20;
    p.overrideRate = null;
    if (level == ResponseLevel.fast || level == ResponseLevel.missed) {
      again();
    } else {
      _move(p.cursor, Phase.ready, plan.ready, repeat: true);
    }
  }

  void changeSpeed(double? rate) {
    if (_closed || done || (rate != null && !adaptiveRates.contains(rate))) {
      return;
    }
    final previous = speed;
    p.overrideRate = rate;
    if (p.phase == Phase.audio || p.phase == Phase.answer) {
      if (position > lines[sentence].startTimeMs &&
          position < lines[sentence].endTimeMs) {
        p.rememberRate(sentence, previous);
      }
      if (p.phase == Phase.answer) {
        final left = ((clip.length - p.offset) / speed).ceil();
        p.remaining = max(1, left);
        if (running) {
          _wait(Phase.answer, p.remaining);
          return;
        }
      } else if (running) {
        _command((_) => audio.setSpeed(speed));
      }
    }
    _update();
  }

  bool get done => p.phase == Phase.done;
  bool running = false;
  String? error;
  bool _reveal = false;
  Prompt get prompt =>
      _reveal ? Prompt.full : p.promptOverride ?? clip.rule.prompt;
  int get captionPosition {
    final delay = clip.rule.delay;
    if (p.phase == Phase.ready || p.phase == Phase.gap) {
      return max(clip.start, lines[clip.first].startTimeMs) -
          ((p.remaining + delay) * speed).round();
    }
    if (p.phase == Phase.tail) return clip.end;
    return position - (delay * speed).round();
  }

  int get captionLine {
    if (_reveal || clip.rule.delay == 0) return sentence;
    final ms = captionPosition;
    for (int i = clip.last; i > clip.first; i--) {
      if (lines[i].startTimeMs <= ms) return i;
    }
    return clip.first;
  }

  bool get waitingForCaption =>
      !_reveal &&
      clip.rule.delay != 0 &&
      (p.phase == Phase.gap ||
          captionPosition < max(lines[clip.first].startTimeMs, clip.start));

  void changePrompt(Prompt? value) {
    p.promptOverride = value;
    _update();
  }

  void reveal(bool value) {
    if (_closed || _reveal == value) return;
    _reveal = value;
    _update();
  }

  final _clock = Stopwatch();
  int get elapsed => p.elapsed + _clock.elapsedMilliseconds;
  int get position => clip.start + p.offset;
  int get sentence {
    for (var i = clip.last; i > clip.first; i--) {
      if (lines[i].startTimeMs <= position) return i;
    }
    return clip.first;
  }

  Record record(int i) => records.putIfAbsent(i, Record.new);
  int _epoch = 0;
  final _subscriptions = <StreamSubscription>[];
  Future<void> _queue = Future.value();
  Timer? _timer;
  bool _closed = false;
  int _lastSave = 0;
  int get roundCount => p.finished.length + p.bonus;

  Set<int> get completed {
    final eligible = <int>{}, incomplete = <int>{};
    for (final (k, c) in clips.indexed) {
      if (c.review) continue;
      final from = p.finished.contains(k)
          ? c.first
          : p.partialFrom[k] ?? c.last + 1;
      for (int i = c.first; i <= c.last; i++) {
        if (c.phrase == null && c.rule.practice != Practice.listen) {
          eligible.add(i);
        }
        if (i < from) incomplete.add(i);
      }
    }
    return eligible.difference(incomplete);
  }

  void _update({bool checkpoint = true}) {
    if (_closed) return;
    if (prompt != Prompt.hidden && p.phase != Phase.tail && !done) {
      p.hints.add(captionLine);
    }
    if (checkpoint || elapsed - _lastSave >= 5000) {
      p.elapsed = elapsed;
      _clock.reset();
      _lastSave = elapsed;
      persist();
    }
    notifyListeners();
  }

  void _cancel() {
    _epoch++;
    _timer?.cancel();
    for (final sub in _subscriptions) {
      unawaited(sub.cancel());
    }
    _subscriptions.clear();
  }

  void _command(Future<void> Function(int id) run) {
    final id = _epoch;
    _queue = _queue.then((_) async {
      if (id != _epoch) return;
      try {
        await run(id);
      } catch (e) {
        _fail(id, e);
      }
    });
  }

  void _fail(int id, Object e) {
    if (_closed || id != _epoch) return;
    error = '播放失败 $e';
    running = false;
    _clock.stop();
    _cancel();
    _update();
  }

  void pause() {
    if (!running || _closed) return;
    _cancel();
    running = false;
    _clock.stop();
    _command((_) => audio.pause());
    _update();
  }

  void resume() {
    if (done || running || _closed) return;
    running = true;
    error = null;
    _clock.start();
    if (p.phase == Phase.audio) {
      _play();
    } else {
      _wait(p.phase, p.remaining > 0 ? p.remaining : preparation);
    }
  }

  int get preparation => max(plan.ready, -clip.rule.delay);
  void _wait(Phase phase, int ms) {
    _cancel();
    p.phase = phase;
    p.remaining = ms;
    _command((_) => audio.pause());
    if (ms <= 0) {
      _completeWait();
      return;
    }
    if (phase == Phase.answer) {
      p.offset = clip.length - (ms * speed).round().clamp(0, clip.length);
    }
    final clock = Stopwatch()..start();
    _timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      p.remaining = max(0, ms - clock.elapsedMilliseconds);
      if (phase == Phase.answer) {
        _setOffset(
          (clip.length - (p.remaining * speed).round()).clamp(0, clip.length),
        );
      }
      if (p.remaining == 0) {
        _completeWait();
      } else {
        _update(checkpoint: false);
      }
    });
    _update();
  }

  void skipWait() {
    if (running && p.phase == Phase.answer) {
      _advance();
      return;
    }
    _completeWait();
  }

  void _completeWait() {
    if (!running) return;
    final phase = p.phase;
    if (phase == Phase.audio || done) return;
    _cancel();
    p.remaining = 0;
    switch (phase) {
      case Phase.ready:
        if (clip.rule.practice == Practice.silent) {
          _wait(Phase.answer, _readTime);
        } else {
          _play();
        }
      case Phase.answer:
        _finishRound();
      case Phase.tail:
        _advance();
      case Phase.gap:
        _wait(Phase.ready, preparation);
      default:
        break;
    }
  }

  int get _readTime => (clip.length / speed).ceil();
  void _setOffset(int offset) {
    final from = sentence, previous = position;
    p.offset = offset;
    final to = sentence;
    for (int i = from; i <= to; i++) {
      if (prompt != Prompt.hidden) p.hints.add(i);
      // Only include speeds used during the actual sentence, not the gap.
      if (position > previous &&
          previous < lines[i].endTimeMs &&
          position > lines[i].startTimeMs) {
        p.rememberRate(i, speed);
      }
    }
  }

  void _play() {
    _cancel();
    p.phase = Phase.audio;
    final c = clip;
    final from = c.start + p.offset.clamp(0, c.length - 1);
    _command((id) async {
      await audio.setVolume(c.rule.volume / 100);
      if (id != _epoch) return;
      await audio.setSpeed(speed);
      if (id != _epoch) return;
      await audio.playSegment(c.start, c.end, fromMs: from);
      if (id != _epoch) return;
      _subscriptions.add(
        audio.positionStream.listen((v) {
          if (id != _epoch) return;
          _setOffset((v.inMilliseconds - c.start).clamp(0, c.length));
          _update(checkpoint: false);
        }, onError: (Object e) => _fail(id, e)),
      );
      _subscriptions.add(
        audio.playerCompleteStream.listen((_) {
          if (id != _epoch) return;
          _setOffset(c.length);
          if (c.rule.practice == Practice.echo) {
            _wait(Phase.answer, _readTime);
          } else {
            _finishRound();
          }
        }),
      );
      _subscriptions.add(
        audio.playingStream.listen((value) {
          if (id == _epoch && !value) pause();
        }),
      );
    });
    _update();
  }

  void _finishRound() {
    final c = clip;
    if (p.repeat) {
      p.bonus++;
      if (looping) p.loops++;
    } else if (c.first == scheduled.first) {
      p.finished.add(p.cursor);
    } else if (!c.review) {
      p.partialFrom[p.cursor] = min(
        p.partialFrom[p.cursor] ?? c.first,
        c.first,
      );
      for (int i = c.first; i <= c.last; i++) {
        p.partial.add(i);
      }
    }
    if (c.phrase == null) {
      final now = DateTime.now();
      final day = daily?.putIfAbsent(
        now.toIso8601String().substring(0, 10),
        DailyTotals.new,
      );
      for (int i = c.first; i <= c.last; i++) {
        final stat = record(i);
        stat.last = now.millisecondsSinceEpoch;
        if (c.rule.practice == Practice.listen) {
          stat.listens++;
          p.listened.add(i);
          if (day != null) day.heard++;
          continue;
        }
        // Queued study uses complete per-sentence plans. A demo, bonus
        // or interrupted step cannot consume today's assignment.
        final complete =
            !p.repeat &&
            c.round == plan.rounds.length - 1 &&
            List.generate(
              plan.rounds.length,
              (k) => p.cursor - k,
            ).every(p.finished.contains);
        if (!requireRounds || complete) stat.practicedOn(calendarDay(now));
        stat.count++;
        p.practiced.add(i);
        if (day != null) day.practiced++;
        final rate = p.rates[i] ?? speed;
        final sustained = min(rate, p.lowestRate ?? rate);
        stat.fastest = max(stat.fastest, sustained);
        if (sustained >= 1) {
          stat.normal++;
          p.normal.add(i);
          if (day != null) day.normal++;
        }
        if (!p.legacyHint && !p.hints.contains(i)) {
          stat.hidden++;
          p.hidden.add(i);
          if (day != null) day.hidden++;
        }
      }
    }
    _wait(Phase.tail, plan.tail);
  }

  bool get looping => p.loopLine != null;

  void toggleLoop() {
    if (done || _closed) return;
    final play = running;
    _cancel();
    if (looping) {
      _leaveLoop();
    } else {
      p.suspended = RoundPosition()..restorePosition(p.positionJson());
      p.loopLine = sentence;
      p.loops = 0;
      p.repeat = true;
      p.phase = Phase.ready;
      p.remaining = plan.ready;
      p.offset = 0;
      p.lowestRate = null;
      p.resetEvidence();
      _clip = _activeClip();
    }
    running = false;
    if (play) {
      resume();
    } else {
      _command((_) => audio.pause());
      _update();
    }
  }

  void _leaveLoop() {
    if (!looping) return;
    p.restorePosition(p.suspended!.positionJson());
    p.suspended = null;
    p.loopLine = null;
    p.loops = 0;
    _clip = _activeClip();
  }

  void _advance() {
    if (looping) {
      _move(p.cursor, Phase.ready, plan.ready, repeat: true);
      return;
    }
    if (p.repeat && !p.finished.contains(p.cursor)) {
      _move(p.cursor, Phase.ready, 0, startLine: p.startLine);
      return;
    }
    if (p.cursor + 1 == clips.length) {
      _end();
      return;
    }
    final gap = clips[p.cursor + 1].first != clip.first;
    _move(p.cursor + 1, gap ? Phase.gap : Phase.ready, gap ? plan.gap : 0);
  }

  void _move(
    int index,
    Phase phase,
    int delay, {
    bool repeat = false,
    int? startLine,
  }) {
    _cancel();
    if (p.cursor != index) p.overrideRate = null;
    p.lowestRate = null;
    p.cursor = index;
    p.startLine = startLine;
    _clip = _activeClip();
    p.offset = 0;
    p.repeat = repeat;
    p.resetEvidence();
    running = true;
    error = null;
    _clock.start();
    _wait(phase, phase == Phase.ready ? max(delay, -clip.rule.delay) : delay);
  }

  void _end() {
    _cancel();
    running = false;
    _clock.stop();
    p.phase = Phase.done;
    p.repeat = false;
    _command((_) => audio.pause());
    _update();
  }

  bool get continuous => scheduled.first != scheduled.last;

  void next() {
    _leaveLoop();
    if (continuous && sentence < scheduled.last) {
      _move(p.cursor, Phase.ready, plan.ready, startLine: sentence + 1);
      return;
    }
    // Leaving a demonstration or review should not skip the first drill.
    final i = continuous || scheduled.review
        ? p.cursor + 1
        : clips.indexWhere(
            (c) =>
                !c.review &&
                (c.first != scheduled.first || c.cycle != scheduled.cycle),
            p.cursor + 1,
          );
    if (i < 0 || i >= clips.length) {
      _end();
    } else {
      _move(i, Phase.ready, plan.ready);
    }
  }

  void restart({bool previous = false}) {
    _leaveLoop();
    if (continuous) {
      final line = max(scheduled.first, sentence - (previous ? 1 : 0));
      _move(p.cursor, Phase.ready, plan.ready, startLine: line);
      return;
    }
    int beginning(int i) {
      final target = clips[i];
      while (i > 0 &&
          !clips[i - 1].review &&
          clips[i - 1].first == target.first &&
          clips[i - 1].cycle == target.cycle) {
        i--;
      }
      return i;
    }

    var i = beginning(p.cursor);
    if (previous && i > 0) {
      final before = clips.lastIndexWhere((c) => !c.review, i - 1);
      if (before >= 0) i = beginning(before);
    }
    _move(i, Phase.ready, plan.ready);
  }

  void again() {
    final r = record(sentence);
    if (++r.extra >= 2 && !r.mastered) r.hard = true;
    // An unfinished round is replayed as an extra before the scheduled round.

    _move(p.cursor, Phase.ready, 0, repeat: true, startLine: p.startLine);
  }

  void master() {
    record(sentence)
      ..mastered = true
      ..hard = false;
    next();
  }

  void toggleHard(int index) {
    final r = record(index);
    r.hard = !r.hard;
    if (r.hard) r.mastered = false;
    _update();
  }

  Future<void> close() async {
    if (_closed) return;
    pause();
    _closed = true;
    _cancel();
    unawaited(_interruption.cancel());
    await _queue;
    await audio.dispose();
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}
