import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

class AudioLibrary {
  static const _prefix = 'library:';
  static Future<String> resolve(String uri) async {
    if (!uri.startsWith(_prefix)) return uri;
    final name = uri.substring(_prefix.length);
    if (!RegExp(r'^[a-f0-9-]{36}\.mp3$').hasMatch(name)) {
      throw const FormatException('无效音频路径');
    }
    return p.join((await getApplicationSupportDirectory()).path, 'audio', name);
  }

  static Future<String> store(String source) async {
    final uri = '$_prefix${const Uuid().v4()}.mp3';
    final file = File(await resolve(uri));
    await file.parent.create(recursive: true);
    try {
      await File(source).copy(file.path);
    } catch (_) {
      await remove(uri);
      rethrow;
    }
    return uri;
  }

  static Future<void> remove(String uri) async {
    if (!uri.startsWith(_prefix)) return;
    final file = File(await resolve(uri));
    if (await file.exists()) await file.delete();
  }
}
