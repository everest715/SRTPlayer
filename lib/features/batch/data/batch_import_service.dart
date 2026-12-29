import 'dart:io';
import 'package:path/path.dart' as p;
import '../../files/data/file_import_service.dart';
import '../../../core/storage/audio_file_repository.dart';

class BatchImportResult {
  final int successCount;
  final int failCount;
  final int skippedCount;
  final List<String> errors;

  BatchImportResult({
    required this.successCount,
    required this.failCount,
    required this.errors,
    this.skippedCount = 0,
  });
}

class BatchImportService {
  final AudioFileRepository _audioFileRepo;
  BatchImportService(this._audioFileRepo);

  Future<BatchImportResult> importFolder(
    String folderPath, {
    int? folderId,
  }) async {
    int success = 0;
    int fail = 0;
    int skipped = 0;
    final errors = <String>[];

    final dir = Directory(folderPath);
    if (!dir.existsSync()) {
      return BatchImportResult(
        successCount: 0,
        failCount: 0,
        errors: ['目录不存在'],
      );
    }

    final files = await dir.list().where((f) => f is File).toList();
    final sidecars = {
      for (final f in files)
        if (f.path.toLowerCase().endsWith('.words.json'))
          p.basename(f.path).toLowerCase(): f.path,
    };
    final subtitles = {
      for (final file in files)
        if (p.extension(file.path).toLowerCase() == '.srt')
          p.basenameWithoutExtension(file.path): file.path,
    };
    final mp3Files = files.where(
      (f) => p.extension(f.path).toLowerCase() == '.mp3',
    );
    final importer = FileImportService(_audioFileRepo);
    if (mp3Files.isEmpty) {
      return BatchImportResult(
        successCount: 0,
        failCount: 0,
        errors: ['目录中没有 MP3 文件'],
      );
    }

    final existingNames = (await _audioFileRepo.getAll())
        .map((f) => f.fileName)
        .toSet();

    for (final mp3File in mp3Files) {
      try {
        final fileName = p.basenameWithoutExtension(mp3File.path);

        if (existingNames.contains(fileName)) {
          skipped++;
          continue;
        }

        final srtPath = subtitles[fileName];
        if (srtPath == null) throw const FormatException('未找到匹配的 SRT 文件');
        final result = await importer.importPair(
          mp3File.path,
          srtPath,
          fileName,
          folderId: folderId,
          sidecar: sidecars['$fileName.words.json'.toLowerCase()],
        );
        if (result.warning != null) errors.add('$fileName ${result.warning}');
        errors.addAll(result.errors.map((e) => '$fileName $e'));
        existingNames.add(fileName);
        success++;
      } catch (e) {
        errors.add('${p.basename(mp3File.path)}: $e');
        fail++;
      }
    }

    return BatchImportResult(
      successCount: success,
      failCount: fail,
      errors: errors,
      skippedCount: skipped,
    );
  }
}
