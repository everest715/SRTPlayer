import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:srt_player/core/parser/srt_parser.dart';
import 'package:srt_player/core/storage/database.dart';
import 'package:srt_player/core/storage/audio_file_repository.dart';
import 'package:srt_player/models/audio_file.dart';

void main() {
  test('subtitle write failure rolls back the entire audio import', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync('srt_tx_');
    databaseFactory.setDatabasesPath(dir.path);
    final db = await AppDatabase.instance;
    addTearDown(() async {
      await db.close();
      dir.deleteSync(recursive: true);
    });
    await db.execute("""CREATE TRIGGER reject_line BEFORE INSERT ON sentences
    WHEN NEW.idx=2 BEGIN SELECT RAISE(ABORT,'bad line'); END""");
    final lines = SrtParser.parse(
      '1\n00:00:00,000 --> 00:00:01,000\na\n\n2\n00:00:02,000 --> 00:00:03,000\nb',
    );
    final file = AudioFile(
      fileName: 'x',
      audioUri: '/x',
      createdAt: DateTime.now(),
    );
    final repo = AudioFileRepository();
    await expectLater(
      repo.createWithSentences(file, lines),
      throwsA(isA<DatabaseException>()),
    );
    expect(await db.query('audio_files'), isEmpty);
    expect(await db.query('sentences'), isEmpty);
    await db.execute('DROP TRIGGER reject_line');
    await repo.createWithSentences(file, lines);
    expect(await db.query('sentences'), hasLength(2));
  });
}
