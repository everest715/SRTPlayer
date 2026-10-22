import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:srt_player/core/storage/database.dart';

void main() {
  test('打开旧版本数据库时整体重建表结构', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync('srt_db_recreate_');
    databaseFactory.setDatabasesPath(dir.path);

    // 模拟一个结构不一致、版本号为 4 的旧库
    final old = await databaseFactoryFfi.openDatabase(
      '${dir.path}/srt_player.db',
      options: OpenDatabaseOptions(
        version: 4,
        onCreate: (db, v) async {
          await db.execute('CREATE TABLE audio_files (id INTEGER PRIMARY KEY)');
          await db.execute('CREATE TABLE sentences (id INTEGER PRIMARY KEY, text TEXT)');
          await db.insert('audio_files', {'id': 1});
          await db.insert('sentences', {'id': 1, 'text': 'old'});
        },
      ),
    );
    await old.close();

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
