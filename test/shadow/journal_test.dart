import 'package:srt_player/features/files/data/file_import_service.dart';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:srt_player/features/shadow/journal.dart';
import 'package:srt_player/features/shadow/plan.dart';
import 'package:srt_player/features/shadow/training.dart';
import 'package:srt_player/models/audio_file.dart';
import 'package:srt_player/models/sentence.dart';

void main() {
  test(
    'student isolation, folder defaults and course-specific restore',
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
      final file = AudioFile(
        id: 1,
        folderId: 2,
        fileName: 'A',
        audioUri: 'a',
        createdAt: DateTime.now(),
      );
      await FileImportService.storeCues(
        1,
        '{"words":[{"word":"Hello","start":0,"end":0.8}]}',
      );
      final book = Lesson(file, lines, prefs);
      expect(book.words.single.end, 800);
      await book.savePlan(Plan.presets()[0], '文件夹');
      expect(Lesson(file.copyWith(id: 2), lines, prefs).selected.name, '入门跟读');
      final s = book.begin(Plan.presets()[2], 0, 0, null);
      s['progress'] = (Progress()..cursor = 2).toJson();
      book.records[0] = Record()..hard = true;
      await book.write();
      final backup = book.export();
      await book.switchStudent('小明');
      expect(book.words.single.text, 'Hello');
      expect(book.saved, null);
      expect(book.hard, isEmpty);
      await book.restore(backup);
      expect(book.hard, {0});
      for (final field in ['startLine', 'remaining', 'offset']) {
        final corrupted = jsonDecode(backup);
        corrupted['saved']['progress'][field] = 999999;
        await expectLater(
          book.restore(jsonEncode(corrupted)),
          throwsFormatException,
        );
        expect(book.export(), backup);
      }
      await book.switchStudent('默认学生');
      expect(book.saved!['progress']['cursor'], 2);
      await expectLater(
        Lesson(file.copyWith(fileName: 'B'), lines, prefs).restore(backup),
        throwsFormatException,
      );
    },
  );
}
