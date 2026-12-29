import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:srt_player/features/shadow/journal.dart';
import 'package:srt_player/features/shadow/plan.dart';
import 'package:srt_player/features/shadow/training.dart';
import 'package:srt_player/features/shadow/timeline.dart';
import 'package:srt_player/features/shadow/report.dart';
import 'package:srt_player/features/shadow/studio.dart';
import 'package:srt_player/models/audio_file.dart';
import 'package:srt_player/models/sentence.dart';

void main() {
  final lines = [
    Sentence(
      audioFileId: 1,
      index: 0,
      startTimeMs: 100,
      endTimeMs: 1100,
      text: 'Good morning',
    ),
    Sentence(
      audioFileId: 1,
      index: 1,
      startTimeMs: 1200,
      endTimeMs: 2200,
      text: 'Good morning',
    ),
  ];
  final file = AudioFile(
    id: 1,
    fileName: 'demo',
    audioUri: 'demo',
    durationMs: 2300,
    createdAt: DateTime.now(),
  );
  late Lesson book;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    book = Lesson(file, lines, await SharedPreferences.getInstance());
    book.words = [const Cue(120, 420, 'Good')];
    book.phrases = [const Cue(120, 1000, 'Good morning')];
  });

  test(
    'bounds and overlapping edits rejected, whole offset moves associated timelines',
    () async {
      final draft = book.timeline;
      expect(() => draft.adjust(0, -1, 500), throwsFormatException);
      expect(() => draft.adjust(0, 100, 1250), throwsFormatException);
      expect(() => draft.adjust(1, 1000, 2050), throwsFormatException);
      expect(() => draft.adjust(1, 1500, 2450), throwsFormatException);
      expect(() => draft.split(0, 4, 1100), throwsFormatException);
      expect(() => draft.merge(1), throwsFormatException);
      expect(() => draft.shift(-1600), throwsFormatException);
      final moved = draft.shift(-110);
      expect(moved.lines.first.startTimeMs, 0);
      expect(moved.words.single.start, 10);
      expect(moved.phrases.single.end, 890);
      await book.calibrate(moved);
      expect(book.lines.last.startTimeMs, 1090);
      expect(lines.first.startTimeMs, 100);
      final restored = Lesson(file, lines, book.prefs);
      expect(restored.words.single.start, 10);
      expect(restored.lines.first.startTimeMs, 0);
    },
  );
  test(
    'split and merge preserve unaffected records, duration, backups and other students',
    () async {
      final session = book.begin(Plan.presets()[1], 0, 1, null);
      session['progress'] = (Progress()..elapsed = 1234).toJson();
      book.records[0] = Record()..count = 3;
      book.records[1] = Record()..hard = true;
      await book.calibrate(book.timeline.split(0, 4, 480));
      expect(book.saved, isNull);
      expect(book.historyMs, 1234);
      expect(book.lines.map((e) => e.text), [
        'Good',
        'morning',
        'Good morning',
      ]);
      expect(book.hard, {2});
      expect(book.records[0], isNull);
      expect(Timeline.corresponding(lines, 1, book.lines), 2);
      expect(LessonSummary.all(book).single.length, 3);
      final backup = book.export();
      await book.switchStudent('B');
      expect(book.lines.length, 2);
      expect(book.archived, isEmpty);
      await book.restore(backup);
      await book.calibrate(book.timeline.merge(0));
      expect(book.lines.length, 2);
      expect(book.hard, {1});
      expect(book.records[0]!.count, 3);
      await book.switchStudent('默认学生');
      expect(book.lines.length, 3);
      final invalid = jsonDecode(backup);
      invalid['timeline'][0]['text'] = 'Other';
      await expectLater(
        book.restore(jsonEncode(invalid)),
        throwsFormatException,
      );
      expect(book.export(), backup);
    },
  );
  test(
    'shortening an active clip restores a valid cursor without dropping earlier rounds',
    () async {
      final setup = book.begin(Plan.presets()[1], 0, 1, null);
      setup['progress'] =
          (Progress()
                ..cursor = 1
                ..phase = Phase.audio
                ..offset = 980
                ..finished.add(0))
              .toJson();
      await book.calibrate(book.timeline.adjust(0, 200, 650));
      final pos = Progress.parse(book.saved!['progress']);
      expect(pos.offset, 0);
      expect(pos.cursor, 1);
      expect(pos.finished, {0});
      expect(pos.phase, Phase.ready);
      expect(book.buildClips(book.saved!).first.end, 800);
    },
  );
  test(
    'splitting during phrase training archives elapsed time when the sequence changes',
    () async {
      final plan = Plan.presets()[0]..unit = UnitKind.phrase;
      final setup = book.begin(plan, 0, 1, null);
      setup['progress'] =
          (Progress()
                ..cursor = 11
                ..elapsed = 500
                ..phase = Phase.tail)
              .toJson();
      await book.calibrate(book.timeline.adjust(0, 400, 1100));
      expect(book.saved, isNull);
      expect(book.historyMs, 500);
    },
  );
  testWidgets(
    'calibration requires confirmation and supports undo before saving',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(home: Studio(book, 0)));
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.byType(PopupMenuButton<String>));
      await tap(find.text('字幕校准'));
      await tap(find.byTooltip('起点延后 50 ms'));
      expect(find.text('00:00.150'), findsOneWidget);
      await tap(find.byTooltip('撤销修改'));
      expect(find.text('00:00.100'), findsOneWidget);
      await tap(find.text('拆分本句'));
      await tap(find.text('拆分'));
      expect(find.text('第 1 / 3 句'), findsOneWidget);
      await tap(find.text('保存'));
      await tap(find.text('取消'));
      expect(book.lines.length, 2);
      await tap(find.text('保存'));
      await tap(find.text('确认保存'));
      expect(book.lines.length, 3);
      expect(find.text('影子跟读'), findsOneWidget);
    },
  );
  test(
    'restoring after saving a clipped shift returns original auxiliary cues',
    () async {
      await book.calibrate(book.timeline.shift(-180));
      expect(book.words.first.start, 0);
      final reopened = Lesson(file, lines, book.prefs);
      await reopened.calibrate(reopened.originalTimeline);
      expect(reopened.lines.first.startTimeMs, 100);
      expect(reopened.words.first.start, 120);
      expect(reopened.phrases.first.start, 120);
      expect(reopened.words.first.end, 420);
    },
  );
  test('editing another sentence does not exit the current loop', () async {
    final setup = book.begin(Plan.presets()[1], 0, 1, null);
    setup['progress'] =
        (Progress()
              ..loopLine = 0
              ..suspended = RoundPosition()
              ..loops = 5
              ..phase = Phase.audio
              ..repeat = true
              ..offset = 200)
            .toJson();
    await book.calibrate(book.timeline.adjust(1, 1300, 2100));
    final progress = Progress.parse(book.saved!['progress']);
    expect(progress.loopLine, 0);
    expect(progress.loops, 5);
    expect(progress.offset, 200);
  });
  test('auto phrase resume is rebuilt after calibration and reload', () async {
    final source = [lines.first.copyWith(text: 'Good, morning')];
    final lesson = Lesson(file, source, book.prefs);
    final plan = Plan.presets()[1]..unit = UnitKind.phrase;
    final setup = lesson.begin(plan, 0, 0, null);
    setup['progress'] =
        (Progress()
              ..cursor = 2
              ..phase = Phase.audio
              ..offset = 150)
            .toJson();
    expect(lesson.buildClips(setup).length, 12);
    await lesson.calibrate(lesson.timeline.shift(50));
    final loaded = Lesson(file, source, book.prefs);
    expect(loaded.saved!['progress']['cursor'], 2);
    expect(loaded.buildClips(loaded.saved!).first.start, 150);
    expect(loaded.buildClips(loaded.saved!).length, 12);
  });
}
