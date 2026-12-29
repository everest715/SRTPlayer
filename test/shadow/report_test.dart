import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:srt_player/features/shadow/journal.dart';
import 'package:srt_player/features/shadow/plan.dart';
import 'package:srt_player/features/shadow/training.dart';
import 'package:srt_player/features/shadow/report.dart';
import 'package:srt_player/core/storage/shadow_cleanup.dart';
import 'package:srt_player/models/audio_file.dart';
import 'package:srt_player/models/sentence.dart';

void main() {
  test(
    'advice prioritizes hard lines and reports count only current student',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final lines = [
        Sentence(
          audioFileId: 1,
          index: 1,
          startTimeMs: 0,
          endTimeMs: 1000,
          text: 'Hello',
        ),
      ];
      final book = Lesson(
        AudioFile(
          id: 1,
          fileName: 'A',
          audioUri: 'a',
          createdAt: DateTime.now(),
        ),
        lines,
        prefs,
      );
      final s = book.begin(Plan.presets()[2], 0, 0, null);
      s['progress'] = (Progress()..elapsed = 3000).toJson();
      book.records[0] = Record()..hard = true;
      expect(Advice.forLesson(book).plan.name, '入门跟读');
      book.records[0]!
        ..normal = 1
        ..count = 1
        ..hard = false;
      expect(Advice.forLesson(book).plan.name, '强化跟读');
      book.begin(Plan.presets()[3], 0, 0, null);
      book.daily['2026-01-02'] = DailyTotals()
        ..practiced = 2
        ..normal = 1;
      await book.write();
      final summary = LessonSummary.all(book).single;
      expect(summary.elapsed, 3000);
      expect(summary.normal, 1);
      expect(
        LessonSummary.trend([summary, summary])['2026-01-02']!.practiced,
        4,
      );
      expect(Lesson(book.file, lines, prefs).daily.values.single.normal, 1);
      await book.switchStudent('B');
      expect(LessonSummary.all(book), isEmpty);
      expect(book.daily, isEmpty);
      await removeTraining([1]);
      await book.switchStudent('默认学生');
      expect(LessonSummary.all(book), isEmpty);
      expect(book.daily, isEmpty);
    },
  );
}
