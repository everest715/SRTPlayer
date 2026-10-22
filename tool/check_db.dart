// 调试脚本：检查本地 debug_db.db 中的文件夹与音频归属情况
// 用法：dart run tool/check_db.dart
// ignore_for_file: avoid_print

import 'dart:io';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    File('debug_db.db').absolute.path,
  );

  print('=== audio_files: folderId distribution ===');
  final dist = await db.rawQuery(
    'SELECT folderId, COUNT(*) as cnt FROM audio_files GROUP BY folderId',
  );
  for (final r in dist) {
    print(r);
  }

  print('\n=== audio_files with folderId=null (shown on home) ===');
  final homeFiles = await db.rawQuery(
    'SELECT id, fileName FROM audio_files WHERE folderId IS NULL LIMIT 10',
  );
  for (final r in homeFiles) {
    print(r);
  }

  print('\n=== audioFileId=4 detail ===');
  final f4 = await db.rawQuery(
    'SELECT id, fileName, folderId FROM audio_files WHERE id = 4',
  );
  for (final r in f4) {
    print(r);
  }

  await db.close();
}
