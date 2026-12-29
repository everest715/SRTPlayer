import 'package:srt_player/features/shadow/revision.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:srt_player/features/shadow/study.dart';
import 'package:srt_player/features/shadow/training.dart';
import 'package:srt_player/features/shadow/plan.dart';
import 'package:srt_player/features/shadow/journal.dart';
import 'package:srt_player/models/audio_file.dart';
import 'package:srt_player/models/sentence.dart';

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
}
