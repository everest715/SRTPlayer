import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:srt_player/core/storage/database.dart';

void main() {
  test('新建数据库时创建完整的 v5 表结构', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync('srt_db_fresh_');
    databaseFactory.setDatabasesPath(dir.path);

    final db = await AppDatabase.instance;

    expect(await db.getVersion(), 5);
    expect(await _tableNames(db), containsAll([
      'folders',
      'audio_files',
      'sentences',
      'play_progress',
      'speed_settings',
      'word_notes',
    ]));
    expect(await _columns(db, 'audio_files'), containsAll(['folderId', 'durationMs']));
    expect(await _columns(db, 'sentences'), contains('completed'));

    // 外键级联：删除文件夹应清空其下音频及字幕
    await db.insert('folders', {'name': 'f', 'createdAt': 'now'});
    await db.insert('audio_files', {
      'fileName': 'a',
      'audioUri': '/a',
      'createdAt': 'now',
      'folderId': 1,
    });
    await db.insert('sentences', {
      'audioFileId': 1,
      'idx': 1,
      'startTimeMs': 0,
      'endTimeMs': 1,
      'text': 't',
    });
    await db.delete('folders', where: 'id = ?', whereArgs: [1]);
    expect(await db.query('audio_files'), isEmpty);
    expect(await db.query('sentences'), isEmpty);

    await db.close();
    dir.deleteSync(recursive: true);
  });
}

Future<List<String>> _tableNames(Database db) async {
  final rows = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
  );
  return rows.map((r) => r['name'] as String).toList();
}

Future<List<String>> _columns(Database db, String table) async {
  final rows = await db.rawQuery('PRAGMA table_info($table)');
  return rows.map((r) => r['name'] as String).toList();
}
