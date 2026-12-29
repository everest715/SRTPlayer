import 'shadow_cleanup.dart';
import 'package:sqflite/sqflite.dart';
import '../../models/folder.dart';
import 'database.dart';
import 'audio_library.dart';

class FolderRepository {
  Future<Database> _db() => AppDatabase.instance;

  Future<List<Folder>> getAll() async {
    final db = await _db();
    final maps = await db.query(
      'folders',
      orderBy: 'sortOrder ASC, createdAt ASC',
    );
    return maps.map((m) => Folder.fromMap(m)).toList();
  }

  Future<Folder?> getById(int id) async {
    final db = await _db();
    final maps = await db.query('folders', where: 'id = ?', whereArgs: [id]);
    if (maps.isEmpty) return null;
    return Folder.fromMap(maps.first);
  }

  Future<Folder?> getByName(String name) async {
    final db = await _db();
    final maps = await db.query(
      'folders',
      where: 'name = ?',
      whereArgs: [name],
    );
    if (maps.isEmpty) return null;
    return Folder.fromMap(maps.first);
  }

  Future<Folder> create(Folder folder) async {
    final db = await _db();
    final id = await db.insert('folders', folder.toMap());
    return folder.copyWith(id: id);
  }

  Future<void> update(Folder folder) async {
    final db = await _db();
    await db.update(
      'folders',
      folder.toMap(),
      where: 'id = ?',
      whereArgs: [folder.id],
    );
  }

  Future<void> delete(int id) async {
    final db = await _db();
    final files = await db.query(
      'audio_files',
      columns: ['id', 'audioUri'],
      where: 'folderId = ?',
      whereArgs: [id],
    );
    await db.delete('folders', where: 'id = ?', whereArgs: [id]);
    await removeTraining(files.map((f) => f['id'] as int), folder: id);
    for (final file in files) {
      await AudioLibrary.remove(file['audioUri'] as String);
    }
  }

  Future<int> getAudioCount(int folderId) async {
    final db = await _db();
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM audio_files WHERE folderId = ?',
      [folderId],
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }
}
