import 'dart:math';
import '../../models/sentence.dart';

enum Prompt { full, partial, initials, hidden }

enum Practice { listen, shadow, echo, silent }

enum Review { none, group, cumulative }

enum UnitKind { sentence, phrase, passage }

const speeds = [
  .5,
  .6,
  .7,
  .75,
  .8,
  .85,
  .9,
  .95,
  1.0,
  1.1,
  1.2,
  1.25,
  1.5,
  2.0,
];

class Round {
  final Practice practice;
  final double speed;
  final Prompt prompt;
  final int volume, delay;
  const Round(
    this.practice,
    this.speed, [
    this.prompt = Prompt.full,
    this.volume = 100,
    this.delay = 0,
  ]);
  Round copy({
    Practice? mode,
    double? rate,
    Prompt? hint,
    int? gain,
    int? timing,
  }) => Round(
    mode ?? practice,
    rate ?? speed,
    hint ?? prompt,
    gain ?? volume,
    timing ?? delay,
  );
  Map<String, dynamic> toJson() => {
    'volume': volume,
    'delay': delay,
    'mode': practice.name,
    'speed': speed,
    'prompt': prompt.name,
  };
  factory Round.parse(Map m) {
    final speed = (m['speed'] as num).toDouble();
    if (!speeds.contains(speed)) throw const FormatException('无效速度');
    final volume = m['volume'] ?? 100, delay = m['delay'] ?? 0;
    if (volume is! int ||
        volume < 0 ||
        volume > 100 ||
        delay is! int ||
        delay.abs() > 2000) {
      throw const FormatException('音量或字幕偏移无效');
    }
    return Round(
      Practice.values.byName(m['mode']),
      speed,
      Prompt.values.byName(m['prompt']),
      volume,
      delay,
    );
  }
}

class Plan {
  String name;
  List<Round> rounds;
  int ready, tail, gap, lead, pad, groupSize, cycles;
  bool intro, finale, awake, buildUp, approximate, adaptive;
  Review review;
  UnitKind unit;
  Plan(
    this.name,
    this.rounds, {
    this.ready = 500,
    this.tail = 600,
    this.gap = 1000,
    this.lead = 100,
    this.pad = 150,
    this.groupSize = 5,
    this.cycles = 1,
    this.adaptive = false,
    this.buildUp = false,
    this.approximate = false,
    this.intro = false,
    this.finale = false,
    this.awake = true,
    this.review = Review.none,
    this.unit = UnitKind.sentence,
  });

  static List<Plan> presets() {
    const demo = Practice.listen;
    const follow = Practice.shadow;
    return [
      Plan('入门跟读', [
        const Round(demo, .7),
        for (final s in [.7, .8, .9]) Round(follow, s),
      ], tail: 1000),
      Plan('标准跟读', [
        const Round(demo, .8),
        for (final s in [.8, .9, 1.0]) Round(follow, s),
      ]),
      Plan(
        '强化跟读',
        [
          const Round(demo, .8),
          for (final s in [.8, .9, 1.0, 1.0]) Round(follow, s),
          const Round(follow, 1, Prompt.hidden),
        ],
        review: Review.group,
        tail: 500,
      ),
      Plan(
        '脱稿挑战',
        List.filled(2, const Round(follow, 1, Prompt.hidden), growable: true),
        tail: 500,
        finale: true,
      ),
      Plan(
        '原音全文',
        [const Round(demo, 1)],
        unit: UnitKind.passage,
        ready: 0,
        tail: 0,
        gap: 0,
      ),
      Plan(
        '递进练习',
        [
          const Round(demo, .8),
          const Round(follow, .9, Prompt.partial),
          const Round(follow, 1, Prompt.initials),
          const Round(follow, 1, Prompt.hidden),
        ],
        intro: true,
        finale: true,
        review: Review.group,
      ),
      Plan('渐进脱稿', [
        const Round(demo, .8),
        const Round(follow, .8),
        const Round(follow, .9),
        const Round(follow, 1, Prompt.initials, 80),
        const Round(follow, 1, Prompt.full, 60, 500),
        const Round(follow, 1, Prompt.hidden, 40),
        const Round(Practice.silent, 1, Prompt.hidden, 0),
        const Round(demo, 1),
      ]),
    ];
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'rounds': rounds.map((r) => r.toJson()).toList(),
    'ready': ready,
    'tail': tail,
    'gap': gap,
    'lead': lead,
    'pad': pad,
    'group': groupSize,
    'cycles': cycles,
    'adaptive': adaptive,
    'buildUp': buildUp,
    'approximate': approximate,
    'intro': intro,
    'finale': finale,
    'review': review.name,
    'unit': unit.name,
    'awake': awake,
  };
  Plan copy() => Plan.parse(toJson());
  factory Plan.parse(Map m) {
    int value(String key, [int max = 5000, int min = 0]) {
      final v = m[key] as int;
      if (v < min || v > max) throw FormatException('参数越界 $key');
      return v;
    }

    final rounds = (m['rounds'] as List).map((r) => Round.parse(r)).toList();
    if (rounds.isEmpty || rounds.length > 20) {
      throw const FormatException('无效轮数');
    }
    return Plan(
      m['name'],
      rounds,
      ready: value('ready'),
      tail: value('tail'),
      gap: value('gap'),
      lead: value('lead', 1000),
      pad: value('pad', 1000),
      groupSize: value('group', 10, 2),
      cycles: value('cycles', 10, 1),
      adaptive: m['adaptive'] ?? false,
      buildUp: m['buildUp'] ?? false,
      approximate: m['approximate'] ?? false,
      intro: m['intro'],
      finale: m['finale'],
      awake: m['awake'],
      review: Review.values.byName(m['review']),
      unit: UnitKind.values.byName(m['unit']),
    );
  }
}

class Cue {
  final int start, end;
  final String text;
  const Cue(this.start, this.end, this.text);
  Map<String, dynamic> toJson() => {
    'start': start / 1000,
    'end': end / 1000,
    'word': text,
  };
  static List<Cue> parse(List data) {
    var last = 0;
    return data.map((v) {
      final c = Cue(
        ((v['start'] as num) * 1000).round(),
        ((v['end'] as num) * 1000).round(),
        (v['word'] as String).trim(),
      );
      if (c.start < last || c.end <= c.start || c.text.isEmpty) {
        throw const FormatException('时间轴必须递增且文本不能为空');
      }
      last = c.end;
      return c;
    }).toList();
  }
}

List<Cue> inRange(List<Cue> words, int start, int end) {
  int lo = 0, hi = words.length;
  while (lo < hi) {
    final mid = (lo + hi) ~/ 2;
    if (words[mid].start < start) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return [
    for (int k = lo; k < words.length && words[k].start < end; k++)
      if (words[k].end <= end) words[k],
  ];
}

class Clip {
  final int first, last, start, end, round, cycle;
  final Round rule;
  final String? label, phrase;
  const Clip(
    this.first,
    this.last,
    this.start,
    this.end,
    this.rule,
    this.round,
    this.cycle, {
    this.label,
    this.phrase,
  });
  int get length => end - start;
  bool get review => label != null;
}

// Continuous spans retain the original pauses. Single clips only expand into free space.
List<Clip> schedule(
  List<Sentence> lines,
  Plan plan, {
  int first = 0,
  int? last,
  int? duration,
  List<Cue> phrases = const [],
  Set<int>? only,
}) {
  final end = last ?? lines.length - 1;
  if (first < 0 || end >= lines.length || first > end) {
    throw const FormatException('请选择有效的句子区间');
  }
  final limit = duration != null && duration > 0
      ? duration
      : lines.fold<int>(0, (n, l) => max(n, l.endTimeMs));
  final out = <Clip>[];
  final selected = [
    for (int i = first; i <= end; i++)
      if ((only == null || only.contains(i)) &&
          lines[i].startTimeMs < limit &&
          lines[i].endTimeMs > lines[i].startTimeMs)
        i,
  ];
  if (selected.isEmpty) throw const FormatException('没有可练习的句子');
  void emit(
    int a,
    int b,
    Round rule,
    int r,
    int cycle, {
    String? label,
    Cue? phrase,
    bool whole = false,
  }) {
    final l = lines[a], h = lines[b];
    final left = a == 0 ? 0 : lines[a - 1].endTimeMs;
    final right = b + 1 == lines.length ? limit : lines[b + 1].startTimeMs;
    final start =
        phrase?.start ??
        (whole && a == 0
            ? 0
            : l.startTimeMs - min(plan.lead, max(0, l.startTimeMs - left)));
    final stop =
        phrase?.end ??
        (whole && b == lines.length - 1
            ? limit
            : h.endTimeMs + min(plan.pad, max(0, right - h.endTimeMs)));
    if (start < 0 || start >= min(limit, stop)) {
      throw const FormatException('字幕区间无效');
    }
    if (out.length >= 100000) throw const FormatException('训练过长，请缩小范围');
    out.add(
      Clip(
        a,
        b,
        start,
        min(limit, stop),
        rule,
        r,
        cycle,
        label: label,
        phrase: phrase?.text,
      ),
    );
  }

  if (only == null && plan.intro) {
    emit(
      first,
      end,
      const Round(Practice.listen, 1),
      0,
      0,
      label: '全文示范',
      whole: true,
    );
  }
  for (int cycle = 0; cycle < plan.cycles; cycle++) {
    if (plan.unit == UnitKind.passage && only == null) {
      for (final (r, rule) in plan.rounds.indexed) {
        emit(first, end, rule, r, cycle, whole: true);
      }
      continue;
    }
    int groupStart = selected.first;
    for (final (k, i) in selected.indexed) {
      if (k % plan.groupSize == 0) groupStart = i;
      if (plan.unit == UnitKind.phrase) {
        final pieces = inRange(
          phrases,
          lines[i].startTimeMs,
          lines[i].endTimeMs,
        );
        void drill(Cue cue) {
          for (final (r, rule) in plan.rounds.indexed) {
            emit(i, i, rule, r, cycle, phrase: cue);
          }
        }

        for (final (j, c) in pieces.indexed) {
          drill(c);
          if (plan.buildUp && j > 0 && j + 1 < pieces.length) {
            drill(
              Cue(
                pieces.first.start,
                c.end,
                pieces.take(j + 1).map((v) => v.text).join(' '),
              ),
            );
          }
        }
      }
      for (final (r, rule) in plan.rounds.indexed) {
        emit(i, i, rule, r, cycle);
      }
      final boundary = (k + 1) % plan.groupSize == 0 || i == selected.last;
      if (only == null &&
          i > groupStart &&
          (plan.review == Review.cumulative ||
              (boundary && plan.review == Review.group))) {
        emit(
          groupStart,
          i,
          const Round(Practice.shadow, 1),
          0,
          cycle,
          label: '分组连读',
        );
      }
    }
  }
  if (only == null && plan.finale) {
    emit(
      first,
      end,
      Round(Practice.shadow, 1, plan.rounds.last.prompt),
      0,
      plan.cycles - 1,
      label: '全文跟读',
      whole: true,
    );
  }
  return out;
}

String masked(String text, Prompt mode) {
  if (mode == Prompt.full) return text;
  if (mode == Prompt.hidden) return '•••   •••   •••';
  int word = 0;
  return text.replaceAllMapped(RegExp(r'[\p{L}\p{N}]+', unicode: true), (
    match,
  ) {
    final s = match[0]!;
    if (mode == Prompt.partial) return ++word % 2 == 0 ? '____' : s;
    return '${String.fromCharCode(s.runes.first)}${'_' * (s.runes.length - 1)}';
  });
}
