import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/storage/audio_library.dart';
import '../../core/storage/audio_file_repository.dart';
import '../../core/storage/sentence_repository.dart';
import 'journal.dart';
import 'plan.dart';
import 'studio.dart';
import 'training.dart';

typedef StudyLine = ({Lesson book, int index});

Future<List<Lesson>> loadBooks(
  AudioFileRepository files,
  SentenceRepository sentences,
) async {
  final prefs = await SharedPreferences.getInstance();
  final books = <Lesson>[];
  for (final file in await files.getAll()) {
    final lines = await sentences.getByAudioFileId(file.id!);
    if (lines.isNotEmpty) books.add(Lesson(file, lines, prefs));
  }
  return books;
}

List<StudyLine> difficult(List<Lesson> books) => [
  for (final book in books)
    for (final i in book.hard.toList()..sort()) (book: book, index: i),
];

class StudyBatch {
  final Lesson book;
  final Set<int> indices;
  final String title;
  final Plan plan;
  StudyBatch(this.book, this.indices, this.title, this.plan);
  late final List<Clip> clips = schedule(
    book.lines,
    plan,
    duration: book.file.durationMs,
    only: indices,
  );
  late final String signature = jsonEncode([
    title,
    indices.toList()..sort(),
    plan,
  ]);
  Map? get _saved => book.queue?[title] as Map?;
  Progress resume() {
    final saved = _saved;
    if (saved == null) return Progress();
    final progress = Progress.parse(saved['progress']);
    if (progress.phase == Phase.done) return Progress();
    if (saved['signature'] == signature && progress.cursor < clips.length) {
      return progress;
    }

    // Finished sentences disappear from tomorrow's or today's remaining list.
    // Only remap a checkpoint if the current sentence still starts the batch.
    if (saved['plan'] != jsonEncode(plan) ||
        saved['line'] != clips.first.first) {
      return Progress();
    }
    final round = saved['round'] as int;
    if (round < 0 || round >= clips.length || clips[round].round != round) {
      return Progress();
    }
    final removed = progress.cursor - round;
    if (removed < 0) return Progress();
    final retained = progress.finished
        .where((i) => i >= removed && i <= progress.cursor)
        .map((i) => i - removed)
        .toList();
    progress.finished
      ..clear()
      ..addAll(retained);
    progress.cursor = round;
    // The elapsed time of the old selection is already in historyMs.
    progress.elapsed = 0;
    return progress;
  }

  void checkpoint(Progress p) {
    final saved = _saved;
    final prior = saved?['signature'] == signature
        ? saved!['progress']['elapsed'] as int
        : 0;
    book.historyMs += (p.elapsed - prior).clamp(0, p.elapsed);
    if (p.phase == Phase.done) {
      book.queue?.remove(title);
      if (book.queue?.isEmpty == true) book.queue = null;
      return;
    }
    final clip = clips[p.cursor];
    (book.queue ??= {})[title] = {
      'signature': signature,
      'progress': p.toJson(),
      'line': clip.first,
      'round': clip.round,
      'plan': jsonEncode(plan),
    };
  }
}

List<StudyBatch> batches(List<StudyLine> selection, String title, Plan plan) {
  final grouped = <Lesson, Set<int>>{};
  for (final item in selection) {
    grouped.putIfAbsent(item.book, () => <int>{}).add(item.index);
  }
  return [
    for (final e in grouped.entries) StudyBatch(e.key, e.value, title, plan),
  ];
}

// The regular lesson checkpoint and selected preset are never replaced by a queue.
Future<int> playBatches(
  BuildContext context,
  List<StudyBatch> queue, {
  AudioPlayerService Function() createAudio = AudioPlayerService.new,
}) async {
  int completed = 0;
  for (final (n, batch) in queue.indexed) {
    if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) break;
    final book = batch.book;
    final audio = createAudio();
    Training? task;
    Future<void> pending = Future.value();
    Object? saveError;
    try {
      final audioPath = await AudioLibrary.resolve(book.file.audioUri);
      await audio.setUrl(audioPath);
      if (!context.mounted ||
          ModalRoute.of(context)?.isCurrent != true ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        break;
      }
      final progress = batch.resume();
      task = Training(
        audio,
        book.lines,
        batch.plan,
        batch.clips,
        book.records,
        progress,
        () {
          batch.checkpoint(progress);
          pending = book.write().catchError((Object e) {
            saveError = e;
          });
        },
        daily: book.daily,
        requireRounds: true,
      );
      final active = task;
      final route = MaterialPageRoute<String>(
        builder: (_) => PracticeView(
          active,
          book.words,
          source: audioPath,
          queueTitle:
              '${batch.title} · ${n + 1}/${queue.length} · ${book.file.fileName}',
        ),
      );
      final result = await Navigator.push(context, route);
      await active.close();
      await route.completed;
      completed += active.completed.length;
      if (result != 'next') break;
    } finally {
      if (task == null) {
        await audio.dispose();
      } else {
        await task.close();
        task.dispose();
      }
      await pending;
      if (saveError != null) throw StateError('进度保存失败 $saveError');
    }
  }
  return completed;
}

class HardBook extends StatefulWidget {
  final List<Lesson> books;
  const HardBook(this.books, {super.key});
  @override
  State<HardBook> createState() => _HardBookState();
}

class _HardBookState extends State<HardBook> {
  String query = '';
  Lesson? filter;
  bool busy = false;
  Future<void> action(Future<void> Function() run) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await run();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('操作失败 $e')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void practice(List<StudyLine> entries) => action(() async {
    final done = await playBatches(
      context,
      batches(entries, '难句强化', Plan.presets()[0]),
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('完成 $done / ${entries.length} 个难句')),
      );
    }
  });
  @override
  Widget build(BuildContext context) {
    final all = difficult(widget.books);
    final items = all
        .where(
          (v) =>
              (filter == null || filter == v.book) &&
              v.book.lines[v.index].text.toLowerCase().contains(query),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(title: Text('难句本 · ${widget.books.first.student}')),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton(
            onPressed: busy || items.isEmpty ? null : () => practice(items),
            child: Text(busy ? '正在准备…' : '练习筛选结果 · ${items.length} 句'),
          ),
        ),
      ),
      body: AbsorbPointer(
        absorbing: busy,
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: items.length + 1,
          itemBuilder: (_, idx) {
            if (idx == 0) {
              return Column(
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: '搜索难句',
                    ),
                    onChanged: (v) =>
                        setState(() => query = v.trim().toLowerCase()),
                  ),
                  DropdownButton<Lesson?>(
                    isExpanded: true,
                    value: filter,
                    hint: const Text('全部教材'),
                    items: [
                      const DropdownMenuItem(value: null, child: Text('全部教材')),
                      for (final b in widget.books)
                        DropdownMenuItem(
                          value: b,
                          child: Text(
                            b.file.fileName,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() => filter = v),
                  ),
                  if (items.isEmpty)
                    Text(all.isEmpty ? '训练时点击星标，或累计加练两次，即可加入难句本。' : '没有匹配的难句'),
                ],
              );
            }
            final v = items[idx - 1], b = v.book, i = v.index;
            return ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(b.lines[i].text),
              subtitle: Text(
                '${b.file.fileName} · 第 ${i + 1} 句 · 已练 ${b.records[i]!.count} 遍',
              ),
              leading: IconButton(
                tooltip: '单独练习',
                icon: const Icon(Icons.play_circle_outline),
                onPressed: () => practice([v]),
              ),
              trailing: PopupMenuButton<String>(
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'remove', child: Text('移出难句本')),
                  PopupMenuItem(value: 'master', child: Text('已掌握')),
                ],
                onSelected: (value) => action(() async {
                  final r = b.records[i]!;
                  r.hard = false;
                  if (value == 'master') r.mastered = true;
                  await b.write();
                }),
              ),
            );
          },
        ),
      ),
    );
  }
}
