import 'package:sqflite/sqflite.dart';
import '../../models/play_progress.dart';
import 'database.dart';

class PlayProgressRepository {
  Future<Database> _db() => AppDatabase.instance;

  Future<PlayProgress?> getByAudioFileId(int audioFileId) async {
    final db = await _db();
    final maps = await db.query(
      'play_progress',
      where: 'audioFileId = ?',
      whereArgs: [audioFileId],
    );
    if (maps.isEmpty) return null;
    return PlayProgress.fromMap(maps.first);
  }

  Future<void> upsert(int audioFileId, int sentenceIdx, int positionMs) async {
    final db = await _db();
    // A file may have been deleted while the last playback event was queued.
    await db.rawInsert(
      '''
      INSERT OR REPLACE INTO play_progress(audioFileId, sentenceIdx, positionMs)
      SELECT id, ?, ? FROM audio_files WHERE id = ?
    ''',
      [sentenceIdx, positionMs, audioFileId],
    );
  }
}
