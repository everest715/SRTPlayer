import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../../core/storage/audio_library.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/audio/audio_player_service.dart';
import '../../../models/sentence.dart';
import '../../../providers/app_providers.dart';
import '../../favorites/domain/favorites_notifier.dart';
import 'player_state.dart';

final playerProvider = AsyncNotifierProvider<PlayerNotifier, PlayerState>(
  PlayerNotifier.new,
);

class PlayerNotifier extends AsyncNotifier<PlayerState> {
  late AudioPlayerService _audio;
  final _subs = <StreamSubscription>[];
  int _generation = 0;
  Future<void> _tail = Future.value();
  bool _disposed = false;
  bool dictating = false;
  int? _activeClip;
  void leavePlayer(int file) {
    scheduleMicrotask(() {
      if (!_disposed && state.valueOrNull?.audioFileId == file) pause();
    });
  }

  @override
  Future<PlayerState> build() async {
    _audio = ref.read(audioPlayerServiceProvider);
    ref.onDispose(() {
      _disposed = true;
      _generation++;
      _detach();
    });
    ref.listen(favoritesProvider, (_, marks) {
      final s = state.valueOrNull;
      if (s == null) return;
      state = AsyncData(
        s.copyWith(
          sentences: [
            for (final line in s.sentences)
              if (marks.containsKey(line.id))
                line.copyWith(markStatus: marks[line.id])
              else
                line,
          ],
        ),
      );
    });
    return const PlayerState(audioFileId: -1);
  }

  void _detach() {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs.clear();
  }

  // Serialize native commands, discarding work superseded by another selection.
  Future<void> _command(int id, Future<void> Function() action) {
    _tail = _tail.then((_) async {
      if (id != _generation) return;
      try {
        await action();
      } catch (e, st) {
        if (id == _generation) {
          _detach();
          state = AsyncError(e, st);
        }
      }
    });
    return _tail;
  }

  Future<void> loadFile(int audioFileId) {
    final saved = saveProgress();
    final id = ++_generation;
    _detach();
    dictating = false;
    state = const AsyncLoading();
    return _command(id, () async {
      await _audio.pause();
      await saved;
      if (id != _generation) return;
      final file = await ref
          .read(audioFileRepositoryProvider)
          .getById(audioFileId);
      if (file == null) throw Exception('音频文件不存在');
      final lines = await ref
          .read(sentenceRepositoryProvider)
          .getByAudioFileId(audioFileId);
      if (lines.isEmpty) throw Exception('没有字幕数据');
      final speed = await ref
          .read(speedSettingRepositoryProvider)
          .getSpeed(audioFileId);
      final progress = await ref
          .read(playProgressRepositoryProvider)
          .getByAudioFileId(audioFileId);
      final idx = (progress?.sentenceIdx ?? 0).clamp(0, lines.length - 1);
      final line = lines[idx];
      final pos = progress?.positionMs ?? 0;
      final prefs = await SharedPreferences.getInstance();
      if (id != _generation) return;
      await _audio.setUrl(await AudioLibrary.resolve(file.audioUri));
      await _audio.setSpeed(speed);
      if (id != _generation) return;
      state = AsyncData(
        PlayerState(
          audioFileId: audioFileId,
          fileName: file.fileName,
          sentences: lines,
          currentSentenceIndex: idx,
          speed: speed,
          positionMs: pos >= line.startTimeMs && pos < line.endTimeMs
              ? pos
              : line.startTimeMs,
          continuousPlay: prefs.getBool('continuous_play') ?? true,
        ),
      );
    });
  }

  void _listen(int id, Sentence line) {
    _subs.add(
      _audio.positionStream.listen((p) {
        if (id != _generation) return;
        final ms = p.inMilliseconds;
        if (ms >= line.startTimeMs && ms <= line.endTimeMs) {
          state = AsyncData(state.requireValue.copyWith(positionMs: ms));
        }
      }),
    );
    _subs.add(
      _audio.playerCompleteStream.listen((_) {
        if (id == _generation) _complete();
      }),
    );
    _subs.add(
      _audio.playingStream.listen((playing) {
        if (!playing && id == _generation) pause();
      }),
    );
  }

  Future<void> playSentence(int index, {int? fromMs}) async {
    final s = state.valueOrNull;
    if (s == null || index < 0 || index >= s.sentences.length) return;
    final line = s.sentences[index];
    if (line.endTimeMs <= line.startTimeMs) return;
    final start =
        fromMs != null && fromMs >= line.startTimeMs && fromMs < line.endTimeMs
        ? fromMs
        : line.startTimeMs;
    final id = ++_generation;
    _detach();
    state = AsyncData(
      s.copyWith(
        currentSentenceIndex: index,
        positionMs: start,
        status: s.looping
            ? PlayerPlaybackStatus.looping
            : PlayerPlaybackStatus.playing,
      ),
    );
    await _command(id, () async {
      await _audio.playSegment(line.startTimeMs, line.endTimeMs, fromMs: start);
      if (id != _generation) return;
      _activeClip = id;
      _listen(id, line);
      unawaited(saveProgress());
    });
  }

  void _complete() {
    final s = state.requireValue;
    final line = s.currentSentence!;
    final id = ++_generation;
    _detach();
    if (!line.completed) {
      final lines = List<Sentence>.of(s.sentences);
      lines[s.currentSentenceIndex] = line.copyWith(completed: true);
      state = AsyncData(s.copyWith(sentences: lines));
      unawaited(_markCompleted(s.audioFileId, line.id!));
    }
    if (s.looping) {
      playSentence(s.currentSentenceIndex);
    } else if (!dictating &&
        s.continuousPlay &&
        s.currentSentenceIndex + 1 < s.sentences.length) {
      playSentence(s.currentSentenceIndex + 1);
    } else {
      state = AsyncData(
        state.requireValue.copyWith(
          status: PlayerPlaybackStatus.idle,
          positionMs: line.startTimeMs,
        ),
      );
      _command(id, _audio.pause);
      unawaited(saveProgress());
    }
  }

  Future<void> _markCompleted(int file, int line) async {
    try {
      await ref.read(sentenceRepositoryProvider).markCompleted(line);
      if (!_disposed) ref.invalidate(audioCompletedProvider(file));
    } catch (e, st) {
      if (!_disposed && state.valueOrNull?.audioFileId == file) {
        state = AsyncData(
          state.requireValue.copyWith(
            sentences: [
              for (final l in state.requireValue.sentences)
                l.id == line ? l.copyWith(completed: false) : l,
            ],
          ),
        );
      }
      debugPrint('保存完成状态失败 $e\n$st');
    }
  }

  Future<void> pause() async {
    final s = state.valueOrNull;
    if (s == null || !s.isPlaying) return;
    final pos = _playhead(s);
    final id = ++_generation;
    _detach();
    state = AsyncData(
      s.copyWith(status: PlayerPlaybackStatus.paused, positionMs: pos),
    );
    await _command(id, _audio.pause);
    if (id == _generation) await saveProgress();
  }

  int _playhead(PlayerState s) {
    if (s.isPlaying && _activeClip == _generation) {
      final line = s.currentSentence!;
      final ms = _audio.position.inMilliseconds;
      if (ms >= line.startTimeMs && ms < line.endTimeMs) return ms;
    }
    return s.positionMs;
  }

  Future<void> togglePlayPause() async {
    final s = state.valueOrNull;
    if (s == null) return;
    if (s.isPlaying) {
      await pause();
    } else {
      await playSentence(s.currentSentenceIndex, fromMs: s.positionMs);
    }
  }

  Future<void> nextSentence() =>
      playSentence(state.requireValue.currentSentenceIndex + 1);
  Future<void> prevSentence() =>
      playSentence(state.requireValue.currentSentenceIndex - 1);

  void toggleLooping([int? index]) {
    final s = state.requireValue;
    final other = index != null && index != s.currentSentenceIndex;
    final loop = other || !s.looping;
    state = AsyncData(
      s.copyWith(
        looping: loop,
        status: !s.isPlaying
            ? s.status
            : loop
            ? PlayerPlaybackStatus.looping
            : PlayerPlaybackStatus.playing,
      ),
    );
    if (other || (index != null && loop && !s.isPlaying)) playSentence(index);
  }

  void toggleContinuousPlay() {
    final s = state.requireValue;
    state = AsyncData(s.copyWith(continuousPlay: !s.continuousPlay));
    ref.read(continuousPlayProvider.notifier).set(!s.continuousPlay);
  }

  Future<void> setSpeed(double speed) async {
    final s = state.requireValue;
    state = AsyncData(s.copyWith(speed: speed));
    await _audio.setSpeed(speed);
    await ref
        .read(speedSettingRepositoryProvider)
        .setSpeed(s.audioFileId, speed);
  }

  Future<void> seekTo(int ms) async {
    final s = state.requireValue;
    final line = s.currentSentence!;
    if (line.endTimeMs <= line.startTimeMs) return;
    final target = ms.clamp(line.startTimeMs, line.endTimeMs - 1);
    state = AsyncData(s.copyWith(positionMs: target));
    if (s.isPlaying) {
      await _command(_generation, () => _audio.seekTo(target));
    } else {
      await saveProgress();
    }
  }

  Future<void> saveProgress() async {
    if (_disposed) return;
    final s = state.valueOrNull;
    if (s == null || s.currentSentence == null) return;
    try {
      await ref
          .read(playProgressRepositoryProvider)
          .upsert(s.audioFileId, s.currentSentenceIndex, _playhead(s));
    } catch (e) {
      debugPrint('保存进度失败 $e');
    }
  }
}
