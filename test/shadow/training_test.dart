import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:srt_player/features/shadow/training.dart';
import 'package:srt_player/features/shadow/plan.dart';
import 'package:srt_player/core/audio/audio_player_service.dart';
import 'package:srt_player/models/sentence.dart';

class Engine extends Fake implements AudioPlayerService {
  final volumes = <double>[];
  @override
  Future<void> setVolume(double volume) async {
    volumes.add(volume);
  }

  final played = <int>[], rates = <double>[];
  final interrupted = StreamController<void>.broadcast();
  @override
  Stream<void> get interruptions => interrupted.stream;
  final end = StreamController<void>.broadcast(),
      pos = StreamController<Duration>.broadcast(),
      playing = StreamController<bool>.broadcast();
  @override
  Stream<void> get playerCompleteStream => end.stream;
  @override
  Stream<Duration> get positionStream => pos.stream;
  @override
  Stream<bool> get playingStream => playing.stream;
  @override
  Future<void> pause() async {}
  @override
  Future<void> dispose() async {
    await interrupted.close();
    await end.close();
    await pos.close();
    await playing.close();
  }

  @override
  Future<void> setSpeed(double speed) async {
    rates.add(speed);
  }

  @override
  Future<void> playSegment(int startMs, int endMs, {int? fromMs}) async {
    played.add(fromMs!);
  }
}

void main() {
  final lines = List.generate(
    2,
    (i) => Sentence(
      audioFileId: 1,
      index: i,
      text: 'abc',
      startTimeMs: 1000 * i,
      endTimeMs: 1000 * i + 1000,
    ),
  );
  late Engine e;
  late Training t;
  late Plan plan;
  Future<void> tick() => Future.delayed(Duration.zero);
  setUp(() {
    e = Engine();
    plan = Plan(
      'test',
      [
        const Round(Practice.listen, .8),
        const Round(Practice.shadow, 1, Prompt.hidden),
      ],
      ready: 0,
      tail: 0,
      gap: 0,
    );
    t = Training(e, lines, plan, schedule(lines, plan), {}, Progress(), () {});
  });
  tearDown(() async {
    await t.close();
    t.dispose();
  });
  test('plays each round, stops and tracks progress', () async {
    t.resume();
    await tick();
    for (int i = 0; i < 4; i++) {
      e.end.add(null);
      await tick();
    }
    expect(e.played, [0, 0, 1000, 1000]);
    expect(e.rates, [.8, 1, .8, 1]);
    expect(t.done, true);
    expect(t.p.hidden, {0, 1});
    expect(t.roundCount, 4);
  });
  test('countdown cancel and skip; no stale timers', () async {
    plan.ready = 500;
    t.resume();
    t.pause();
    expect(t.running, false);
    t.resume();
    t.skipWait();
    await tick();
    expect(e.played, [0]);
    e.pos.add(const Duration(milliseconds: 275));
    await tick();
    e.playing.add(false);
    await tick();
    expect(t.running, false);
    expect(Progress.parse(t.p.toJson()).offset, 275);
    t.resume();
    await tick();
    expect(e.played.last, 275);
  });
  test('extra does not consume a scheduled round, restart and skip', () async {
    t.resume();
    await tick();
    t.again();
    await tick();
    e.end.add(null);
    await tick();
    expect(t.p.cursor, 0);
    expect(t.p.bonus, 1);
    expect(t.p.finished, isEmpty);
    t.again();
    expect(t.record(0).hard, true);
    t.master();
    await tick();
    expect(t.record(0).mastered, true);
    expect(t.clip.first, 1);
    t.restart(previous: true);
    await tick();
    expect(t.p.cursor, 0);
  });
  test('tail and gap can be skipped independently', () async {
    plan.tail = 500;
    plan.gap = 1000;
    t.resume();
    await tick();
    e.end.add(null);
    await tick();
    expect(t.p.phase, Phase.tail);
    t.skipWait();
    await tick();
    e.end.add(null);
    await tick();
    t.skipWait();
    expect(t.p.phase, Phase.gap);
    t.skipWait();
    await tick();
    expect(e.played.last, 1000);
  });
  test('using a hint survives pause and applies to this round only', () async {
    t.resume();
    await tick();
    e.end.add(null);
    await tick();
    t.changePrompt(Prompt.initials);
    t.changePrompt(null);
    t.pause();
    expect(Progress.parse(t.p.toJson()).assisted, isTrue);
    t.resume();
    await tick();
    for (int i = 0; i < 3; i++) {
      e.end.add(null);
      await tick();
    }
    expect(t.p.hidden, {1});
    expect(t.p.normal, {0, 1});
  });
  test(
    'skipping independent reading and completing a phrase do not credit a sentence',
    () async {
      plan.unit = UnitKind.phrase;
      plan.rounds = [
        const Round(Practice.shadow, 1, Prompt.hidden),
        const Round(Practice.echo, 1, Prompt.hidden),
      ];
      final task = Training(
        e,
        lines,
        plan,
        schedule(lines, plan, phrases: [const Cue(0, 500, 'a')]),
        {},
        Progress(),
        () {},
      );
      task.resume();
      await tick();
      e.end.add(null);
      await tick();
      expect(task.roundCount, 1);
      expect(task.p.normal, isEmpty);
      e.end.add(null);
      await tick();
      expect(task.p.phase, Phase.answer);
      expect(task.position, 0);
      task.skipWait();
      await tick();
      expect(task.roundCount, 1);
      expect(task.p.normal, isEmpty);
      expect(task.clip.phrase, isNull);
      await task.close();
      task.dispose();
    },
  );
  test(
    'continuous playback seeks within the passage and credits only the played suffix',
    () async {
      final passage = Plan(
        '全文',
        [const Round(Practice.shadow, 1)],
        unit: UnitKind.passage,
        ready: 0,
        tail: 0,
      );
      final task = Training(
        e,
        lines,
        passage,
        schedule(lines, passage),
        {},
        Progress(),
        () {},
      );
      task.resume();
      await tick();
      task.next();
      await tick();
      expect(e.played.last, 1000);
      expect(Progress.parse(task.p.toJson()).startLine, 1);
      task.restart(previous: true);
      await tick();
      expect(e.played.last, 0);
      task.next();
      await tick();
      e.end.add(null);
      await tick();
      expect(task.p.normal, {1});
      expect(task.p.partial, {1});
      expect(task.p.finished, isEmpty);
      expect(task.done, isTrue);
      await task.close();
      task.dispose();
    },
  );
  test('intro and review navigation retain first sentence and cycle', () async {
    plan.intro = true;
    plan.cycles = 2;
    plan.review = Review.group;
    final task = Training(
      e,
      lines,
      plan,
      schedule(lines, plan),
      {},
      Progress(),
      () {},
    );
    task.resume();
    task.next();
    task.next();
    await tick();
    expect(task.p.cursor, 1);
    task.next();
    task.next();
    task.restart();
    await tick();
    expect(task.clip.cycle, 1);
    task.restart(previous: true);
    expect(task.clip.cycle, 0);
    expect(task.sentence, 1);
    await task.close();
    task.dispose();
  });
  test(
    'headset disconnection pauses a silent countdown until explicit resume',
    () async {
      plan.ready = 2000;
      t.resume();
      e.interrupted.add(null);
      await tick();
      expect(t.running, isFalse);
      expect(t.p.phase, Phase.ready);
      t.skipWait();
      await tick();
      expect(e.played, isEmpty);
      t.resume();
      t.skipWait();
      await tick();
      expect(e.played, [0]);
    },
  );
  test(
    'speed updates live without replay, survives pause and resets next round',
    () async {
      t.resume();
      await tick();
      t.changeSpeed(.9);
      await tick();
      expect(e.rates.last, .9);
      expect(e.played, [0]);
      t.pause();
      t.changeSpeed(.6);
      expect(Progress.parse(t.p.toJson()).overrideRate, .6);
      t.resume();
      await tick();
      expect(e.rates.last, .6);
      e.end.add(null);
      await tick();
      expect(t.speed, 1);
      expect(t.p.overrideRate, isNull);
      e.pos.add(const Duration(milliseconds: 300));
      await tick();
      t.changeSpeed(.7);
      t.changeSpeed(null);
      e.end.add(null);
      await tick();
      expect(t.p.normal, isEmpty);
    },
  );
  test(
    'speed rescales the remaining independent reading time while paused',
    () async {
      plan.rounds = [const Round(Practice.silent, 1)];
      final task = Training(
        e,
        lines,
        plan,
        schedule(lines, plan),
        {},
        Progress(),
        () {},
      );
      task.resume();
      task.pause();
      task.changeSpeed(.5);
      expect(task.p.remaining, 2000);
      task.resume();
      task.changeSpeed(2);
      expect(task.p.remaining, 500);
      await task.close();
      task.dispose();
    },
  );
  test(
    'loops beyond 20 repetitions, then restores the interrupted step',
    () async {
      t.resume();
      await tick();
      e.pos.add(const Duration(milliseconds: 245));
      await tick();
      t.toggleLoop();
      await tick();
      expect(t.clip.rule.practice, Practice.shadow);
      for (int i = 0; i < 22; i++) {
        e.end.add(null);
        await tick();
      }
      t.pause();
      final snapshot = Progress.parse(t.p.toJson());
      expect(snapshot.loops, 22);
      expect(snapshot.suspended!.offset, 245);
      expect(t.p.finished, isEmpty);
      t.toggleLoop();
      expect(t.running, isFalse);
      t.resume();
      await tick();
      expect(e.played.last, 245);
      expect(t.clip.rule.practice, Practice.listen);
      t.toggleLoop();
      t.next();
      await tick();
      expect(t.looping, isFalse);
      expect(t.sentence, 1);
    },
  );
  test('loops only the active line of continuous playback', () async {
    final plan = Plan.presets()[4];
    final task = Training(
      e,
      lines,
      plan,
      schedule(lines, plan),
      {},
      Progress(),
      () {},
    );
    task.resume();
    await tick();
    e.pos.add(const Duration(milliseconds: 1240));
    await tick();
    task.toggleLoop();
    await tick();
    expect(task.clip.start, 1000);
    expect(task.clip.end, 2000);
    task.toggleLoop();
    await tick();
    expect(e.played.last, 1240);
    await task.close();
    task.dispose();
  });
  test(
    'demos are separate and skipping an answer cannot complete all scheduled rounds',
    () async {
      plan.rounds = [
        const Round(Practice.listen, 1),
        const Round(Practice.echo, 1),
        const Round(Practice.shadow, 1),
      ];
      final days = <String, DailyTotals>{};
      final task = Training(
        e,
        lines,
        plan,
        schedule(lines, plan, last: 0),
        {},
        Progress(),
        () {},
        daily: days,
      );
      task.resume();
      await tick();
      e.end.add(null);
      await tick();
      expect(task.record(0).count, 0);
      expect(task.record(0).listens, 1);
      expect(task.p.practiced, isEmpty);
      e.end.add(null);
      await tick();
      task.skipWait();
      await tick();
      e.end.add(null);
      await tick();
      expect(task.p.practiced, {0});
      expect(task.completed, isEmpty);
      expect(days.values.single.practiced, 1);
      expect(days.values.single.heard, 1);
      expect(days.values.single.hidden, 0);
      await task.close();
      task.dispose();
    },
  );
  test(
    'revealing one sentence in a hidden passage leaves the other sentence unassisted',
    () async {
      final passage = Plan(
        '脱稿',
        [const Round(Practice.shadow, 1, Prompt.hidden)],
        unit: UnitKind.passage,
        ready: 0,
        tail: 0,
      );
      final task = Training(
        e,
        lines,
        passage,
        schedule(lines, passage),
        {},
        Progress(),
        () {},
      );
      task.resume();
      await tick();
      task.reveal(true);
      task.reveal(false);
      expect(Progress.parse(task.p.toJson()).hints, {0});
      e.pos.add(const Duration(milliseconds: 1200));
      await tick();
      e.end.add(null);
      await tick();
      expect(task.p.hidden, {1});
      expect(task.completed, {0, 1});
      await task.close();
      task.dispose();
    },
  );
  test(
    'slowing down during sentence two preserves normal speed for sentence one',
    () async {
      final plan = Plan(
        '连读',
        [const Round(Practice.shadow, 1)],
        unit: UnitKind.passage,
        ready: 0,
        tail: 0,
      );
      final task = Training(
        e,
        lines,
        plan,
        schedule(lines, plan),
        {},
        Progress(),
        () {},
      );
      task.resume();
      await tick();
      e.pos.add(const Duration(milliseconds: 1200));
      await tick();
      task.changeSpeed(.7);
      await tick();
      expect(Progress.parse(task.p.toJson()).rates[0], 1);
      e.end.add(null);
      await tick();
      expect(task.p.normal, {0});
      expect(task.record(1).fastest, .7);
      await task.close();
      task.dispose();
    },
  );
  test(
    'graduated prompt timing and volume are independently applied',
    () async {
      final preset = Plan.presets().last.copy();
      expect(preset.rounds.map((r) => r.volume), [
        100,
        100,
        100,
        80,
        60,
        40,
        0,
        100,
      ]);
      final plan = Plan(
        '延迟',
        [preset.rounds[4], preset.rounds[7]],
        ready: 0,
        tail: 0,
      );
      final task = Training(
        e,
        lines,
        plan,
        schedule(lines, plan),
        {},
        Progress(),
        () {},
      );
      task.resume();
      await tick();
      expect(e.volumes.last, .6);
      expect(task.waitingForCaption, true);
      e.pos.add(const Duration(milliseconds: 700));
      await tick();
      expect(task.captionPosition, 200);
      expect(task.waitingForCaption, false);
      e.end.add(null);
      await tick();
      expect(e.volumes.last, 1);
      await task.close();
      task.dispose();
    },
  );
  test(
    'adaptive feedback repeats without consuming a step and is scoped to each sentence',
    () async {
      plan.adaptive = true;
      t.resume();
      await tick();
      e.end.add(null);
      await tick();
      expect(t.canAdapt, true);
      t.respond(ResponseLevel.fast);
      await tick();
      expect(t.speed, .9);
      expect(t.p.repeat, true);
      t.respond(ResponseLevel.followed);
      await tick();
      expect(t.speed, .95);
      expect(Record.parse(t.record(0).toJson()).preferred, .95);
      t.respond(ResponseLevel.missed);
      expect(t.record(0).hard, true);
      t.respond(ResponseLevel.fluent);
      await tick();
      expect(t.sentence, 1);
      expect(t.speed, .8);
      expect(t.record(1).preferred, isNull);
    },
  );
  test('preview includes echo time, preparation, gaps and learned speeds', () {
    final plan = Plan(
      '时长',
      [const Round(Practice.echo, 1), const Round(Practice.shadow, 1)],
      adaptive: true,
      ready: 500,
      tail: 200,
      gap: 300,
    );
    expect(
      estimateTraining(plan, schedule(lines, plan), {
        0: Record()..preferred = .5,
      }),
      9100,
    );
  });
  test(
    'advance caption provides a real lead even when preparation is off',
    () async {
      final plan = Plan('提前', [
        const Round(Practice.shadow, 1, Prompt.full, 100, -500),
      ], ready: 0);
      final task = Training(
        e,
        lines,
        plan,
        schedule(lines, plan),
        {},
        Progress(),
        () {},
      );
      task.resume();
      expect(task.p.phase, Phase.ready);
      expect(task.p.remaining, 500);
      expect(task.waitingForCaption, false);
      task.skipWait();
      await tick();
      expect(task.captionPosition, 500);
      await task.close();
      task.dispose();
    },
  );
  test(
    'queued reviews advance only at the end of a complete practice plan',
    () async {
      final prior = Record()..practicedOn(calendarDay(DateTime.now()) - 1);
      final plan = Plan(
        '复习',
        [const Round(Practice.shadow, .9), const Round(Practice.shadow, 1)],
        ready: 0,
        tail: 0,
      );
      final task = Training(
        e,
        lines,
        plan,
        schedule(lines, plan),
        {0: prior},
        Progress(),
        () {},
        requireRounds: true,
      );
      task.resume();
      await tick();
      e.end.add(null);
      await tick();
      expect(prior.reviews, 0);
      task.again();
      await tick();
      e.end.add(null);
      await tick();
      expect(prior.reviews, 0);
      e.end.add(null);
      await tick();
      expect(prior.reviews, 1);
      task.next();
      expect(task.records[1]?.firstDay, isNull);
      await task.close();
      task.dispose();
    },
  );
}
