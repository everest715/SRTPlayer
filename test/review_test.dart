import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:srt_player/features/files/data/file_import_service.dart';
import 'package:srt_player/features/batch/presentation/batch_import_screen.dart';
import 'package:srt_player/core/router/app_router.dart';
import 'package:srt_player/app.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:srt_player/models/audio_file.dart';
import 'package:srt_player/models/sentence.dart';
import 'package:srt_player/models/play_progress.dart';
import 'package:srt_player/core/storage/audio_file_repository.dart';
import 'package:srt_player/core/storage/database.dart';
import 'package:srt_player/core/storage/audio_library.dart';
import 'package:srt_player/core/storage/sentence_repository.dart';
import 'package:srt_player/core/storage/speed_setting_repository.dart';
import 'package:srt_player/core/storage/play_progress_repository.dart';
import 'package:srt_player/core/audio/audio_player_service.dart';
import 'package:srt_player/core/parser/srt_parser.dart';
import 'package:srt_player/providers/app_providers.dart';
import 'package:srt_player/features/player/domain/player_notifier.dart';
import 'package:srt_player/features/player/domain/player_state.dart';
import 'package:srt_player/features/player/presentation/player_screen.dart';
import 'package:srt_player/features/dictation/domain/dictation_notifier.dart';
import 'package:srt_player/features/favorites/domain/favorites_notifier.dart';

class Sound extends Fake implements AudioPlayerService {
  final pos = StreamController<Duration>.broadcast(sync: true);
  final playing = StreamController<bool>.broadcast(sync: true);
  final starts = <int>[];
  @override
  Duration position = Duration.zero;
  final completed = StreamController<void>.broadcast(sync: true);
  @override
  Stream<void> get playerCompleteStream => completed.stream;
  @override
  Stream<Duration> get positionStream => pos.stream;
  @override
  Stream<bool> get playingStream => playing.stream;
  @override
  Future<void> setUrl(String uri) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> playSegment(int startMs, int endMs, {int? fromMs}) async {
    position = Duration(milliseconds: fromMs ?? startMs);
    starts.add(fromMs ?? startMs);
    playing.add(true);
  }

  @override
  Future<void> pause() async {
    playing.add(false);
  }

  @override
  Future<void> seekTo(int ms) async {
    emitPosition(ms);
  }

  @override
  Future<void> dispose() async {}
  void emitPosition(int ms) {
    position = Duration(milliseconds: ms);
    pos.add(position);
  }
}

class Files extends Fake implements AudioFileRepository {
  @override
  Future<List<AudioFile>> getAll() async => [];

  @override
  Future<AudioFile?> getById(int id) async => AudioFile(
    id: id,
    fileName: 'file$id',
    audioUri: '/a',
    createdAt: DateTime.now(),
  );
}

class Lines extends Fake implements SentenceRepository {
  final marked = <int>[];
  Completer<void>? gate;
  int? end;
  MarkStatus mark = MarkStatus.none;
  @override
  Future<List<Sentence>> getByAudioFileId(int id) async => List.generate(
    100,
    (i) => Sentence(
      id: 100 * id + i,
      index: i + 1,
      audioFileId: id,
      startTimeMs: i * 2000,
      endTimeMs: end ?? (i * 2000 + 1000),
      text: 'line$i',
      markStatus: mark,
    ),
  );
  @override
  Future<void> markCompleted(int id) async {
    marked.add(id);
    if (gate != null) await gate!.future;
  }

  @override
  Future<void> updateMarkStatus(int id, MarkStatus m) async {
    mark = m;
  }
}

class Speeds extends Fake implements SpeedSettingRepository {
  @override
  Future<double> getSpeed(int id) async => 1.0;
}

class Prog extends Fake implements PlayProgressRepository {
  PlayProgress? last;
  @override
  Future<PlayProgress?> getByAudioFileId(int id) async =>
      last?.audioFileId == id ? last : null;
  @override
  Future<void> upsert(int id, int idx, int pos) async {
    last = PlayProgress(audioFileId: id, sentenceIdx: idx, positionMs: pos);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer c;
  late Sound sound;
  late Prog progress;
  late Lines lines;
  PlayerState getState() => c.read(playerProvider).requireValue;
  PlayerNotifier n() => c.read(playerProvider.notifier);
  Future<void> load() async {
    await c.read(playerProvider.future);
    await n().loadFile(1);
  }

  Future<void> page(WidgetTester t) async {
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: PlayerScreen(audioFileId: 1)),
      ),
    );
    await t.pumpAndSettle();
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    sound = Sound();
    progress = Prog();
    lines = Lines();
    c = ProviderContainer(
      overrides: [
        audioPlayerServiceProvider.overrideWithValue(sound),
        audioFileRepositoryProvider.overrideWithValue(Files()),
        playProgressRepositoryProvider.overrideWithValue(progress),
        sentenceRepositoryProvider.overrideWithValue(lines),
        speedSettingRepositoryProvider.overrideWithValue(Speeds()),
      ],
    );
  });
  tearDown(() {
    c.dispose();
  });
  testWidgets('B01 double tap loops selected sentence', (t) async {
    await page(t);
    await t.tap(find.text('line1'));
    await t.pump(const Duration(milliseconds: 80));
    await t.tap(find.text('line1'));
    await t.pumpAndSettle();
    expect(getState().currentSentenceIndex, 1);
    expect(getState().status, PlayerPlaybackStatus.looping);
    expect(sound.starts, [2000]);
  });
  testWidgets('B02 restores sentence 81 and its position', (t) async {
    await progress.upsert(1, 80, 160700);
    await page(t);
    expect(getState().currentSentenceIndex, 80);
    expect(getState().positionMs, 160700);
    expect(find.text('line80').hitTestable(), findsOneWidget);
    await n().togglePlayPause();
    expect(sound.starts, [160700]);
  });
  test('B03 pause checkpoints current position', () async {
    await load();
    await n().playSentence(1);
    sound.emitPosition(2500);
    await n().togglePlayPause();
    expect(getState().positionMs, 2500);
    expect(progress.last!.positionMs, 2500);
  });
  test('B04 seek near end stays paused', () async {
    await load();
    await n().playSentence(0);
    await n().togglePlayPause();
    expect(getState().status, PlayerPlaybackStatus.paused);
    await n().seekTo(950);
    await Future<void>.delayed(Duration.zero);
    expect(lines.marked, isEmpty);
    expect(getState().positionMs, 950);
    expect(sound.starts, [0]);
  });
  test('B05 manual selection wins over pending completion', () async {
    await load();
    lines.gate = Completer();
    await n().playSentence(0);
    sound.completed.add(null);
    await n().playSentence(4);
    expect(getState().currentSentenceIndex, 4);
    lines.gate!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(getState().currentSentenceIndex, 4);
    expect(lines.marked, [100]);
    expect(sound.starts.last, 8000);
  });
  test('B06 switching files cancels old subscriptions', () async {
    await load();
    await n().playSentence(0);
    await n().loadFile(2);
    expect(getState().status, PlayerPlaybackStatus.idle);
    sound.emitPosition(1000);
    await Future<void>.delayed(Duration.zero);
    expect(lines.marked, isEmpty);
    expect(sound.starts, [0]);
    expect(sound.pos.hasListener, isFalse);
  });
  test('B09 marker updates player model', () async {
    await load();
    await c
        .read(favoritesProvider.notifier)
        .setMarkStatus(100, MarkStatus.focus);
    expect(lines.mark, MarkStatus.focus);
    expect(getState().currentSentence!.markStatus, MarkStatus.focus);
  });
  test('B10 dictation reset and switch', () {
    final d = c.read(dictationProvider.notifier);
    d.setOriginalText('abc');
    d.updateUserInput('ab');
    d.submit();
    d.setOriginalText('next');
    expect(c.read(dictationProvider).userInput, isEmpty);
    expect(c.read(dictationProvider).diffResult, isNull);
    d.reset();
    expect(c.read(dictationProvider).originalText, 'next');
  });
  test('B11 rejects invalid blocks with absolute line numbers', () {
    final r = SrtParser.parseWithErrors(
      '1\n00:00:03,000 --> 00:00:01,000\na\n\n2\n00:00:00,000 --> 00:00:00,000\nb\n\n3\n00:00:02,000 --> 00:00:03,000\n<i></i>\n\n4\ninvalid\nc',
    );
    expect(r.entries, isEmpty);
    expect(r.errors.map((e) => e.lineNumber), [2, 6, 11, 14]);
  });
  testWidgets('B07 invalid duration renders safely', (t) async {
    lines.end = 0;
    await page(t);
    expect(find.byType(Slider), findsNothing);
  });
  testWidgets('B12 narrow controls fit', (t) async {
    await t.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await page(t);
    expect(t.takeException(), isNull);
  });
  testWidgets('B13 batch page returns to home', (t) async {
    final scope = ProviderContainer(
      overrides: [
        folderListProvider.overrideWith((ref) async => []),
        audioFileListProvider.overrideWith((ref) async => []),
      ],
    );
    addTearDown(scope.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(container: scope, child: const SrtPlayerApp()),
    );
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.more_vert));
    await t.pumpAndSettle();
    await t.tap(find.text('批量导入'));
    await t.pumpAndSettle();
    expect(find.text('选择文件夹'), findsOneWidget);
    expect(appRouter.canPop(), isTrue);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('选择文件夹'), findsNothing);
  });
  testWidgets('B14 directory picker without storage permissions', (t) async {
    int calls = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('srt_player/folders'),
      (call) async {
        expect(call.method, 'pick');
        calls++;
        return null;
      },
    );
    final requests = <int>[];
    messenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/permissions/methods'),
      (call) async {
        if (call.method == 'checkPermissionStatus') return 0;
        if (call.method == 'requestPermissions') {
          final ids = List<int>.from(call.arguments as List);
          requests.addAll(ids);
          return {for (final id in ids) id: 0};
        }
        throw StateError(call.method);
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('PonnamKarthik/fluttertoast'),
      (c) async => true,
    );
    await t.pumpWidget(
      const ProviderScope(child: MaterialApp(home: BatchImportScreen())),
    );
    await t.tap(find.text('选择文件夹'));
    await t.pumpAndSettle();
    expect(requests, isEmpty);
    expect(calls, 1);
  });
  test('B15 pair by name across picker cache paths', () {
    final files = [
      PlatformFile(name: 'a.mp3', path: '/cache/1/a.mp3', size: 0),
      PlatformFile(name: 'b.srt', path: '/cache/2/b.srt', size: 0),
      PlatformFile(name: 'a.SRT', path: '/cache/3/a.SRT', size: 0),
    ];
    expect(
      FileImportService.matchingSubtitle(files, 'a')?.path,
      '/cache/3/a.SRT',
    );
    expect(FileImportService.matchingSubtitle(files, 'c'), isNull);
  });
  test(
    'natural completion advances, manual loop repeats, disabling continuous stops',
    () async {
      await load();
      await n().playSentence(0);
      sound.completed.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(sound.starts, [0, 2000]);
      n().toggleLooping();
      sound.completed.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(sound.starts, [0, 2000, 2000]);
      n().toggleLooping();
      n().toggleContinuousPlay();
      sound.completed.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(getState().status, PlayerPlaybackStatus.idle);
      expect(lines.marked, [100, 101]);
    },
  );
  test(
    'interruption checkpoints engine position and toggling loop keeps paused',
    () async {
      await load();
      await n().playSentence(1);
      sound.position = const Duration(milliseconds: 2730);
      sound.playing.add(false);
      await Future<void>.delayed(Duration.zero);
      n().toggleLooping();
      expect(getState().status, PlayerPlaybackStatus.paused);
      expect(progress.last!.positionMs, 2730);
      await n().togglePlayPause();
      expect(sound.starts.last, 2730);
    },
  );
  test('dictation waits for manual advance', () async {
    await load();
    n().dictating = true;
    await n().playSentence(1);
    sound.completed.add(null);
    await Future<void>.delayed(Duration.zero);
    expect(getState().status, PlayerPlaybackStatus.idle);
    expect(sound.starts, [2000]);
  });
  test(
    'B15 durable audio survives cache loss and cleanup protects source files',
    () async {
      final root = Directory.systemTemp.createTempSync('srt_library_');
      addTearDown(() => root.deleteSync(recursive: true));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => root.path,
          );
      final original = File('${root.path}/lesson.mp3')
        ..writeAsBytesSync([1, 2, 3]);
      final cached = original.copySync('${root.path}/cache.mp3');
      final uri = await AudioLibrary.store(cached.path);
      cached.deleteSync();
      final managed = File(await AudioLibrary.resolve(uri));
      expect(managed.readAsBytesSync(), [1, 2, 3]);
      await AudioLibrary.remove(uri);
      await AudioLibrary.remove(original.path);
      expect(managed.existsSync(), isFalse);
      expect(original.existsSync(), isTrue);
    },
  );
  test('B08 concurrent inserts and empty file', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync('srtcheck_');
    databaseFactory.setDatabasesPath(dir.path);
    final db = await AppDatabase.instance;
    final id = await db.insert('audio_files', {
      'fileName': 'x',
      'audioUri': '/x',
      'createdAt': 'now',
    });
    expect(await SentenceRepository().isAllCompleted(id), false);
    final repo = PlayProgressRepository();
    await Future.wait([repo.upsert(id, 0, 0), repo.upsert(id, 1, 1000)]);
    expect((await db.query('play_progress')).length, 1);
    await db.delete('audio_files');
    await repo.upsert(id, 2, 2000);
    expect(await db.query('play_progress'), isEmpty);
    await db.close();
    dir.deleteSync(recursive: true);
  });
}
