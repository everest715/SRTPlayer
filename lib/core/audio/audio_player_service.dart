import 'dart:async';
import 'dart:io';
import 'package:just_audio/just_audio.dart';
import 'package:audio_session/audio_session.dart';

class AudioPlayerService {
  final _player = AudioPlayer(handleInterruptions: false);
  final _subscriptions = <StreamSubscription>[];
  Duration _offset = Duration.zero;
  final _interruptions = StreamController<void>.broadcast();
  Stream<void> get interruptions => _interruptions.stream;
  int _interruptionId = 0;

  void _interrupt() {
    _interruptionId++;
    _interruptions.add(null);
    unawaited(pause());
  }

  // The engine reports clip-relative positions. The UI and DB use file time.
  Stream<Duration> get positionStream =>
      _player.positionStream.map((p) => p + _offset);
  Stream<bool> get playingStream => _player.playingStream;
  Stream<void> get playerCompleteStream => _player.processingStateStream.where(
    (s) => s == ProcessingState.completed,
  );
  Duration get position => _player.position + _offset;

  Future<void> setUrl(String path) async {
    if (_subscriptions.isEmpty && !Platform.isWindows && !Platform.isLinux) {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.speech());
      _subscriptions.add(
        session.interruptionEventStream.listen((e) {
          if (e.begin) _interrupt();
        }),
      );
      _subscriptions.add(
        session.becomingNoisyEventStream.listen((_) => _interrupt()),
      );
    }
    _offset = Duration.zero;
    await _player.setFilePath(path);
  }

  Future<void> playSegment(int startMs, int endMs, {int? fromMs}) async {
    final id = _interruptionId;
    await pause();
    _offset = Duration(milliseconds: startMs);
    await _player.setClip(
      start: _offset,
      end: Duration(milliseconds: endMs),
    );
    if (fromMs != null && fromMs > startMs) await seekTo(fromMs);
    // play completes only at pause or EOF.
    if (id == _interruptionId) unawaited(_player.play());
  }

  Future<void> pause() => _player.pause();
  Future<void> seekTo(int ms) =>
      _player.seek(Duration(milliseconds: ms) - _offset);
  Future<void> setVolume(double volume) => _player.setVolume(volume);
  Future<void> setSpeed(double speed) => _player.setSpeed(speed);
  Future<void> dispose() async {
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    await _interruptions.close();
    await _player.dispose();
  }
}
