import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../shadow/plan.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import '../../../core/parser/srt_parser.dart';
import '../../../core/storage/audio_file_repository.dart';
import '../../../core/storage/audio_library.dart';
import '../../../models/audio_file.dart';

class FileImportResult {
  final AudioFile? audioFile;
  final List<SrtParseError> errors;
  final String? duplicateName, warning;
  FileImportResult({
    this.audioFile,
    this.errors = const [],
    this.duplicateName,
    this.warning,
  });
  bool get isDuplicate => duplicateName != null;
}

class FileImportService {
  final AudioFileRepository repo;
  FileImportService(this.repo);

  Future<FileImportResult?> importAudioWithSrt() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.any,
      allowMultiple: true,
    );
    if (picked == null || picked.files.isEmpty) return null;
    final audio = picked.files.where(
      (f) => f.extension?.toLowerCase() == 'mp3',
    );
    if (audio.length != 1) throw const FormatException('请选择一个 MP3，可同时选择同名 SRT');
    final path = audio.single.path!;
    final name = p.basenameWithoutExtension(audio.single.name);
    if ((await repo.getAll()).any((f) => f.fileName == name)) {
      return FileImportResult(duplicateName: name);
    }
    final selected = matchingSubtitle(picked.files, name);
    String? sub = selected?.path;
    if (sub == null && !Platform.isAndroid && !Platform.isIOS) {
      final sibling = p.join(p.dirname(path), '$name.srt');
      if (await File(sibling).exists()) sub = sibling;
    }
    if (sub == null) {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        dialogTitle: '选择 SRT 字幕',
      );
      if (result == null || result.files.isEmpty) return null;
      if (result.files.first.extension?.toLowerCase() != 'srt') {
        throw const FormatException('请选择 SRT 文件');
      }
      sub = result.files.first.path!;
    }
    final sidecar = picked.files
        .where((f) => f.name.toLowerCase() == '$name.words.json'.toLowerCase())
        .firstOrNull
        ?.path;
    return importPair(
      path,
      sub,
      name,
      sidecar:
          sidecar ??
          (Platform.isAndroid || Platform.isIOS
              ? null
              : p.join(p.dirname(path), '$name.words.json')),
    );
  }

  static Future<void> storeCues(int id, String raw) async {
    final data = jsonDecode(raw) as Map;
    final w = Cue.parse(data['words'] ?? []);
    final ph = Cue.parse(data['phrases'] ?? []);
    if (w.isEmpty && ph.isEmpty) throw const FormatException('空时间轴');
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(
      'shadow.media.words.$id',
      jsonEncode({'words': w, 'phrases': ph}),
    )) {
      throw StateError('无法保存时间轴');
    }
  }

  static PlatformFile? matchingSubtitle(
    List<PlatformFile> files,
    String name,
  ) => files
      .where(
        (f) =>
            f.extension?.toLowerCase() == 'srt' &&
            p.basenameWithoutExtension(f.name) == name,
      )
      .firstOrNull;

  Future<FileImportResult> importPair(
    String audio,
    String srt,
    String name, {
    int? folderId,
    String? sidecar,
  }) async {
    final parsed = SrtParser.parseWithErrors(await File(srt).readAsString());
    if (parsed.entries.isEmpty) {
      throw FormatException(
        parsed.errors.isEmpty ? '字幕为空' : parsed.errors.join('\n'),
      );
    }
    final player = AudioPlayer();
    int? duration;
    try {
      duration = (await player.setFilePath(audio))?.inMilliseconds;
    } finally {
      await player.dispose();
    }
    final uri = await AudioLibrary.store(audio);
    try {
      final file = await repo.createWithSentences(
        AudioFile(
          fileName: name,
          audioUri: uri,
          folderId: folderId,
          createdAt: DateTime.now(),
          durationMs: duration,
        ),
        parsed.entries,
      );
      String? warning;
      if (sidecar != null) {
        try {
          if (await File(sidecar).exists()) {
            await storeCues(file.id!, await File(sidecar).readAsString());
          }
        } catch (_) {
          warning = '词级时间轴读取失败，仍可使用 SRT 跟读';
        }
      }
      return FileImportResult(
        audioFile: file,
        errors: parsed.errors,
        warning: warning,
      );
    } catch (_) {
      await AudioLibrary.remove(uri);
      rethrow;
    }
  }
}
