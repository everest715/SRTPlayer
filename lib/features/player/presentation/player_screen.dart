import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fluttertoast/fluttertoast.dart';
import '../../../models/sentence.dart';
import '../../../providers/app_providers.dart';
import '../../shadow/studio.dart';
import 'package:go_router/go_router.dart';
import '../domain/player_notifier.dart';
import 'sentence_card.dart';
import 'control_bar.dart';
import 'speed_bottom_sheet.dart';
import '../../favorites/presentation/mark_bottom_sheet.dart';

class PlayerScreen extends ConsumerStatefulWidget {
  final int audioFileId;

  const PlayerScreen({super.key, required this.audioFileId});

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen>
    with WidgetsBindingObserver {
  final ScrollController _scrollController = ScrollController();
  int _lastSentenceIndex = -1;
  double _extent = 132;
  late final PlayerNotifier _notifier;
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notifier.leavePlayer(widget.audioFileId);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _notifier.saveProgress();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _notifier = ref.read(playerProvider.notifier);
    Future.microtask(() async {
      if (mounted) await _notifier.loadFile(widget.audioFileId);
    });
    // 监听当前句子索引变化，自动滚动
    ref.listenManual(playerProvider, (prev, next) {
      final idx = next.valueOrNull?.currentSentenceIndex ?? -1;
      if (idx >= 0 && idx != _lastSentenceIndex) {
        _lastSentenceIndex = idx;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToSentence(idx);
        });
      }
    });
  }

  void _scrollToSentence(int index) {
    if (!mounted || !_scrollController.hasClients) return;
    final view = _scrollController.position;
    final target = ((index + 0.5) * _extent - view.viewportDimension / 2).clamp(
      0.0,
      view.maxScrollExtent,
    );
    if ((view.pixels - target).abs() > view.viewportDimension) {
      _scrollController.jumpTo(target);
    } else {
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    _extent = 44 + MediaQuery.textScalerOf(context).scale(96);
    final playerAsync = ref.watch(playerProvider);
    final notifier = ref.read(playerProvider.notifier);

    return Scaffold(
      appBar: AppBar(
        title: Text(playerAsync.valueOrNull?.fileName ?? ''),
        actions: [
          if (playerAsync.valueOrNull?.currentSentence != null)
            FilledButton.tonalIcon(
              icon: const Icon(Icons.record_voice_over),
              label: const Text('跟读'),
              onPressed: () async {
                final player = playerAsync.requireValue;
                final repo = ref.read(audioFileRepositoryProvider);
                await notifier.pause();
                final file = await repo.getById(player.audioFileId);
                if (context.mounted && file != null) {
                  await openStudio(
                    context,
                    file,
                    player.sentences,
                    player.currentSentenceIndex,
                  );
                }
              },
            ),
        ],
      ),
      body: playerAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('加载失败：$e')),
        data: (player) {
          return Column(
            children: [
              Expanded(
                child: ListView.builder(
                  controller: _scrollController,
                  itemExtent: _extent,
                  itemCount: player.sentences.length,
                  itemBuilder: (context, index) {
                    final sentence = player.sentences[index];
                    final isCurrent = index == player.currentSentenceIndex;
                    return SentenceCard(
                      key: ValueKey(sentence.id),
                      sentence: sentence,
                      isCurrent: isCurrent,
                      isLooping: isCurrent && player.looping,
                      onTap: () {
                        notifier.playSentence(index);
                      },
                      onDoubleTap: () => notifier.toggleLooping(index),
                      onLongPress: () =>
                          _showSentenceMenu(context, sentence, index),
                    );
                  },
                ),
              ),
              _SentenceProgressBar(
                sentence: player.currentSentence,
                positionMs: player.positionMs,
                onSeek: (ms) => notifier.seekTo(ms),
              ),
              ControlBar(
                status: player.status,
                looping: player.looping,
                continuousPlay: player.continuousPlay,
                speed: player.speed,
                onPlayPause: () => notifier.togglePlayPause(),
                onPrev: () => notifier.prevSentence(),
                onNext: () => notifier.nextSentence(),
                onToggleLoop: () => notifier.toggleLooping(),
                onToggleContinuousPlay: () {
                  notifier.toggleContinuousPlay();
                  final cp =
                      ref.read(playerProvider).value?.continuousPlay ?? true;
                  Fluttertoast.showToast(msg: cp ? '连续播放：开' : '连续播放：关');
                },
                onSpeedTap: () => _showSpeedSheet(context),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showSpeedSheet(BuildContext context) {
    final currentSpeed = ref.read(playerProvider).value?.speed ?? 1.0;
    showModalBottomSheet(
      context: context,
      builder: (_) => SpeedBottomSheet(
        currentSpeed: currentSpeed,
        onSpeedSelected: (speed) {
          ref.read(playerProvider.notifier).setSpeed(speed);
          Navigator.pop(context);
        },
      ),
    );
  }

  Future<void> _showSentenceMenu(
    BuildContext context,
    Sentence line,
    int index,
  ) async {
    if (line.id == null) return;
    final dictate = await showModalBottomSheet<bool>(
      context: context,
      builder: (_) =>
          MarkBottomSheet(sentenceId: line.id!, initial: line.markStatus),
    );
    if (dictate == true && context.mounted) {
      _notifier.dictating = true;
      try {
        await _notifier.playSentence(index);
        if (context.mounted) {
          await context.push('/player/${widget.audioFileId}/dictation');
        }
      } finally {
        _notifier.dictating = false;
      }
    }
  }
}

class _SentenceProgressBar extends StatelessWidget {
  final Sentence? sentence;
  final int positionMs;
  final ValueChanged<int> onSeek;

  const _SentenceProgressBar({
    required this.sentence,
    required this.positionMs,
    required this.onSeek,
  });

  @override
  Widget build(BuildContext context) {
    final line = sentence;
    if (line == null || line.endTimeMs <= line.startTimeMs) {
      return const SizedBox.shrink();
    }
    final startMs = line.startTimeMs;
    final durationMs = line.endTimeMs - startMs;
    final relativePos = (positionMs - startMs).clamp(0, durationMs);
    final progress = relativePos / durationMs;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: [
          Text(
            '${(relativePos ~/ 1000)}s',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          Expanded(
            child: Slider(
              value: progress.clamp(0.0, 1.0),
              onChanged: (v) => onSeek(startMs + (v * durationMs).round()),
            ),
          ),
          Text(
            '${(durationMs ~/ 1000)}s',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
