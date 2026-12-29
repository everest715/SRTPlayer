import 'package:flutter_test/flutter_test.dart';
import 'package:srt_player/features/shadow/plan.dart';
import 'package:srt_player/models/sentence.dart';

void main() {
  final lines = List.generate(
    4,
    (i) => Sentence(
      audioFileId: 1,
      index: i,
      text: 'word',
      startTimeMs: i * 1100,
      endTimeMs: i * 1100 + 1000,
    ),
  );
  test('presets serialize and preserve speed progression', () {
    for (final p in Plan.presets()) {
      expect(p.copy().toJson(), p.toJson());
    }
    final steps = schedule(lines, Plan.presets()[1]);
    expect(steps.length, 16);
    expect(steps.take(4).map((c) => c.rule.speed), [.8, .8, .9, 1]);
    expect(steps.first.end, 1100);
    expect(steps[4].start, 1000);
  });
  test('cumulative groups, range and full original audio', () {
    final p = Plan.presets()[1]
      ..review = Review.cumulative
      ..groupSize = 3
      ..cycles = 2;
    expect(schedule(lines, p).where((c) => c.review).map((c) => c.last), [
      1,
      2,
      1,
      2,
    ]);
    expect(schedule(lines, p, first: 1, last: 1).length, 8);
    expect(schedule(lines, Plan.presets()[4], duration: 6000).single.end, 6000);
    expect(schedule(lines, p, only: {1, 3}).map((c) => c.first).toSet(), {
      1,
      3,
    });
  });
  test('phrase precedes sentence and hints respect hidden mode', () {
    final p = Plan.presets()[1]..unit = UnitKind.phrase;
    final clips = schedule(lines, p, phrases: [const Cue(100, 400, 'hey')]);
    expect(clips.first.phrase, 'hey');
    expect(clips[4].phrase, null);
    expect(masked('The dog', Prompt.initials), 'T__ d__');
    expect(masked('secret', Prompt.hidden), isNot(contains('secret')));
  });
}
