import 'training_test.dart' show Engine;
import 'package:srt_player/features/shadow/today.dart';
import 'package:flutter/material.dart';
import 'package:srt_player/features/shadow/revision.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:srt_player/features/shadow/study.dart';
import 'package:srt_player/features/shadow/training.dart';
import 'package:srt_player/features/shadow/plan.dart';
import 'package:srt_player/features/shadow/journal.dart';
import 'package:srt_player/models/audio_file.dart';
import 'package:srt_player/models/sentence.dart';

class QueueEngine extends Engine {
  @override
  Future<void> setUrl(String path) async {}
}

void main() {
  late List<Lesson> books;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    books = [
      for (int id = 1; id <= 2; id++)
        Lesson(
          AudioFile(
            id: id,
            fileName: 'A$id',
            folderId: id,
            audioUri: 'x',
            createdAt: DateTime.now(),
          ),
          [
            for (int i = 0; i < 3; i++)
              Sentence(
                audioFileId: id,
                index: i,
                startTimeMs: i * 1000,
                endTimeMs: i * 1000 + 900,
                text: 'entry $i',
              ),
          ],
          prefs,
        ),
    ];
  });
  test(
    'queue joins folders without overwriting regular checkpoints or double counting',
    () async {
      final a = books.first, b = books.last;
      a.records[1] = Record()..hard = true;
      b.records[2] = Record()..hard = true;
      final steps = batches(difficult(books), '难句', Plan.presets()[0]);
      expect(steps.length, 2);
      expect(steps.first.clips.map((c) => c.first).toSet(), {1});
      a.begin(Plan.presets()[2], 0, 2, null)['progress'] =
          (Progress()..cursor = 3).toJson();
      final batch = steps.first;
      batch.checkpoint(
        Progress()
          ..elapsed = 100
          ..cursor = 1,
      );
      await a.write();
      a.load();
      expect(batch.resume().cursor, 1);
      batch.checkpoint(
        Progress()
          ..elapsed = 400
          ..phase = Phase.done,
      );
      expect(a.historyMs, 400);
      expect(a.saved!['progress']['cursor'], 3);
      expect(a.queue, isNull);
      await a.switchStudent('B');
      b.load();
      expect(difficult(books), isEmpty);
    },
  );
  test('review calendar crosses years and only advances once per day', () {
    final d = calendarDay(DateTime(2026, 12, 31, 23, 59));
    final r = Record()..practicedOn(d);
    expect(dayLabel(r.nextReview!), '2027-01-01');
    for (final offset in [1, 3, 7, 14]) {
      expect(r.nextReview, d + offset);
      r.practicedOn(d + offset);
      r.practicedOn(d + offset);
    }
    expect(r.reviews, 4);
    expect(r.nextReview, isNull);
  });
  test(
    'overdue reviews carry forward, mastered lines stop, backups retain progress',
    () async {
      final a = books.first, b = books.last;
      final r = Record()
        ..practicedOn(10)
        ..practicedOn(30);
      a.records[1] = r;
      b.records[0] = Record()..practicedOn(15);
      expect(r.nextReview, 31);
      expect(upcoming(books).first.book, b);
      b.records[0]!.mastered = true;
      expect(upcoming(books).length, 1);
      await a.restore(a.export());
      expect(a.records[1]!.nextReview, 31);
      expect(reviewBatches(upcoming(books)).single.clips.length, 2);
    },
  );
  test(
    'daily plan prioritizes overdue, avoids duplicate hard tasks and scopes new sentences',
    () async {
      final a = books.first, b = books.last;
      a.records[0] = Record()
        ..practicedOn(1)
        ..hard = true;
      a.records[1] = Record()..practicedOn(10);
      a.records[2] = Record()..hard = true;
      await DailyPlan(books, 10).configure(2, 2);
      final plan = DailyPlan(books, 10);
      expect(plan.reviews.single.index, 0);
      expect(plan.hard.single.index, 2);
      expect(plan.fresh.single.book, b);
      expect(plan.completed, 1);
      expect(plan.tasks.map((q) => q.title), ['到期复习', '今日新句', '难句强化']);
      a.records[0]!.practicedOn(10);
      b.records[0] = Record()..practicedOn(10);
      expect(DailyPlan(books, 10).remaining, 1);
      expect(DailyPlan(books, 11).fresh.length, 2);
      await a.switchStudent('B');
      b.load();
      expect(DailyPlan(books, 10).goal, 5);
      expect(DailyPlan(books, 10).course, isNull);
    },
  );
  testWidgets('home shows today and goal settings, including folders', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [TodayCard(load: () async => books, revision: 0)],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('开始今日跟读'), findsOneWidget);
    await tester.tap(find.text('查看安排'));
    await tester.pumpAndSettle();
    expect(find.textContaining('今日新句 · A2'), findsOneWidget);
    await tester.tap(find.byTooltip('每日任务设置'));
    await tester.pumpAndSettle();
    expect(find.text('每天 5 个新句'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });
  test(
    'resume mid-sentence after completed items drop out, keeping hard drills separate',
    () async {
      final a = books.first;
      final plan = Plan.presets()[1];
      final all = StudyBatch(a, {0, 1, 2}, '新句', plan);
      final p = Progress()
        ..cursor = 6
        ..phase = Phase.audio
        ..offset = 300
        ..elapsed = 2300;
      p.finished.addAll([0, 1, 2, 3, 4, 5]);
      all.checkpoint(p);
      final hard = StudyBatch(a, {2}, '难句', plan);
      hard.checkpoint(Progress()..elapsed = 50);
      await a.write();
      a.load();
      final remaining = StudyBatch(a, {1, 2}, '新句', plan);
      final restored = remaining.resume();
      expect(restored.cursor, 2);
      expect(restored.offset, 300);
      expect(restored.finished, {0, 1});
      remaining.checkpoint(restored..elapsed += 150);
      expect(a.historyMs, 2500);
      expect(hard.resume().elapsed, 50);
    },
  );
  testWidgets(
    'automatically advances across files and closes each audio session',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final engines = <QueueEngine>[];
      final plan = Plan(
        '练习',
        [const Round(Practice.shadow, 1)],
        ready: 0,
        tail: 0,
      );
      final queue = [
        for (final b in books) StudyBatch(b, {1}, '连续练习', plan),
      ];
      int? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await playBatches(
                    ctx,
                    queue,
                    createAudio: () {
                      final e = QueueEngine();
                      engines.add(e);
                      return e;
                    },
                  );
                },
                child: const Text('开始'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('开始'));
      await tester.pumpAndSettle();
      for (int i = 0; i < 2; i++) {
        expect(find.textContaining('连续练习 · ${i + 1}/2'), findsOneWidget);
        expect(engines[i].played, [900]);
        engines[i].end.add(null);
        await tester.pumpAndSettle();
        await tester.pumpAndSettle();
        expect(engines[i].end.isClosed, true);
      }
      expect(result, 2);
      for (final b in books) {
        b.load();
        expect(b.records[1]?.practiceDay, calendarDay(DateTime.now()));
      }
    },
  );
}
