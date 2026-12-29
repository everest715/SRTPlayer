import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/storage/audio_library.dart';
import '../../core/utils/format_utils.dart';
import '../../models/sentence.dart';
import 'journal.dart';
import 'timeline.dart';

class Calibration extends StatefulWidget {
  const Calibration(this.book, this.initial, {super.key});
  final Lesson book;
  final int initial;
  @override
  State<Calibration> createState() => _CalibrationState();
}

class _CalibrationState extends State<Calibration> with WidgetsBindingObserver {
  late Timeline draft = widget.book.timeline;
  late int i = widget.initial;
  Sentence get line => draft.lines[i];
  final undo = <(Timeline, int)>[];
  AudioPlayerService? player;
  bool saving = false, loading = false, loaded = false;
  int epoch = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) stop();
  }

  void stop() {
    epoch++;
    unawaited(player?.pause());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    epoch++;
    unawaited(player?.dispose());
    super.dispose();
  }

  void notice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> listen() async {
    if (loading) return;
    final id = ++epoch;
    setState(() => loading = true);
    try {
      final path = await AudioLibrary.resolve(widget.book.file.audioUri);
      if (!mounted || id != epoch) return;
      final audio = player ??= AudioPlayerService();
      if (!loaded) {
        await audio.setUrl(path);
        loaded = true;
      }
      if (!mounted || id != epoch) return;
      await audio.playSegment(line.startTimeMs, line.endTimeMs);
      if (id != epoch && mounted) await audio.pause();
    } catch (e) {
      notice('试听失败 $e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void edit(Timeline Function() change, {int? target}) {
    stop();
    try {
      final next = change();
      setState(() {
        undo.add((draft, i));
        draft = next;
        i = (target ?? i).clamp(0, draft.lines.length - 1);
      });
    } on FormatException catch (e) {
      notice(e.message);
    }
  }

  Future<int?> ask(String title, int value, {bool signed = false}) async {
    stop();
    String input = '$value';
    return showDialog<int>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, refresh) {
          final n = int.tryParse(input.trim());
          return AlertDialog(
            title: Text(title),
            content: TextFormField(
              initialValue: input,
              autofocus: true,
              keyboardType: TextInputType.numberWithOptions(signed: signed),
              decoration: InputDecoration(
                suffixText: 'ms',
                helperText: signed ? '负数提前，正数延后。首尾按音频边界截断。' : null,
                helperMaxLines: 3,
              ),
              onChanged: (v) => refresh(() => input = v),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: n == null ? null : () => Navigator.pop(c, n),
                child: const Text('应用'),
              ),
            ],
          );
        },
      ),
    );
  }

  String time(int ms) =>
      '${formatDuration(ms)}.${(ms % 1000).toString().padLeft(3, '0')}';

  Widget edge(bool start) {
    final title = start ? '起点' : '终点';
    final ms = start ? line.startTimeMs : line.endTimeMs;
    void update(int t) => edit(
      () => draft.adjust(
        i,
        start ? t : line.startTimeMs,
        start ? line.endTimeMs : t,
      ),
    );
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(title),
        IconButton(
          tooltip: '$title提前 50 ms',
          onPressed: () => update(ms - 50),
          icon: const Icon(Icons.remove),
        ),
        TextButton(
          onPressed: () async {
            final n = await ask('设置$title', ms);
            if (n != null && mounted) update(n);
          },
          child: Text(time(ms)),
        ),
        IconButton(
          tooltip: '$title延后 50 ms',
          onPressed: () => update(ms + 50),
          icon: const Icon(Icons.add),
        ),
      ],
    );
  }

  Future<void> split() async {
    stop();
    final text = line.text, duration = line.endTimeMs - line.startTimeMs;
    final cuts = <int>[];
    var offset = 0;
    for (final char in text.characters) {
      offset += char.length;
      if (text.substring(0, offset).trim().isNotEmpty &&
          text.substring(offset).trim().isNotEmpty) {
        cuts.add(offset);
      }
    }
    if (cuts.isEmpty || duration < 2) {
      notice('本句太短，无法拆分');
      return;
    }
    final spaces = cuts.where((n) => text[n].trim().isEmpty).toList();
    var choice = spaces.isEmpty
        ? cuts.length ~/ 2
        : cuts.indexOf(spaces[spaces.length ~/ 2]);
    final min = line.startTimeMs + 1, max = line.endTimeMs - 1;
    int at = (min + max) ~/ 2;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, refresh) {
          final cut = cuts[choice];
          return AlertDialog(
            title: const Text('拆分本句'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(text.substring(0, cut).trim()),
                  const Divider(),
                  Text(text.substring(cut).trim()),
                  const SizedBox(height: 12),
                  const Text('拖动选择文字分界'),
                  if (cuts.length > 1)
                    Slider(
                      value: choice.toDouble(),
                      max: cuts.length - 1.0,
                      divisions: cuts.length - 1,
                      onChanged: (v) => refresh(() => choice = v.round()),
                    ),
                  Text('音频分界  ${time(at)}'),
                  if (max > min)
                    Slider(
                      min: min.toDouble(),
                      max: max.toDouble(),
                      value: at.toDouble(),
                      onChanged: (v) => refresh(() => at = v.round()),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('拆分'),
              ),
            ],
          );
        },
      ),
    );
    if (ok == true && mounted) edit(() => draft.split(i, cuts[choice], at));
  }

  Future<void> save() async {
    stop();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('保存字幕校准？'),
        content: Text(
          '仅修改「${widget.book.student}」的本课跟读字幕。调整时间可能需要重练当前遍。拆合句后，变动句的记录将归档，原续练位置可能失效，累计时长保留。跨越新句界的意群将跳过。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('确认保存'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    setState(() => saving = true);
    try {
      await widget.book.calibrate(draft);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => saving = false);
      notice('保存失败 $e');
    }
  }

  void select(int index) {
    stop();
    setState(() => i = index);
  }

  @override
  Widget build(BuildContext context) {
    final count = draft.lines.length;
    return PopScope(
      canPop: !saving,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('字幕校准'),
          actions: [
            IconButton(
              tooltip: '撤销修改',
              onPressed: undo.isEmpty || saving
                  ? null
                  : () {
                      stop();
                      setState(() {
                        final last = undo.removeLast();
                        draft = last.$1;
                        i = last.$2;
                      });
                    },
              icon: const Icon(Icons.undo),
            ),
            TextButton(
              onPressed: undo.isEmpty || saving ? null : save,
              child: const Text('保存'),
            ),
          ],
        ),
        body: SafeArea(
          child: AbsorbPointer(
            absorbing: saving,
            child: ListView(
              padding: const EdgeInsets.all(18),
              children: [
                Text('仅用于 ${widget.book.student} 的本课跟读，原始 SRT 保持不变。'),
                const SizedBox(height: 8),
                Row(
                  children: [
                    IconButton(
                      tooltip: '上一句',
                      onPressed: i == 0 ? null : () => select(i - 1),
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Expanded(
                      child: Text(
                        '第 ${i + 1} / $count 句',
                        textAlign: TextAlign.center,
                      ),
                    ),
                    IconButton(
                      tooltip: '下一句',
                      onPressed: i + 1 == count ? null : () => select(i + 1),
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                ),
                if (count > 1)
                  Slider(
                    value: i.toDouble(),
                    max: count - 1.0,
                    divisions: count - 1,
                    onChanged: (v) => select(v.round()),
                  ),
                Text(
                  line.text,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                if (i + 1 < count)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      '下一句  ${draft.lines[i + 1].text}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                const Divider(height: 32),
                edge(true),
                edge(false),
                const Text('每次调整 50 毫秒，点时间可输入准确毫秒数。'),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: loading ? null : listen,
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('试听本句'),
                    ),
                    OutlinedButton(onPressed: stop, child: const Text('停止')),
                  ],
                ),
                const Divider(height: 32),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(onPressed: split, child: const Text('拆分本句')),
                    OutlinedButton(
                      onPressed: i + 1 >= count
                          ? null
                          : () => edit(() => draft.merge(i)),
                      child: const Text('与下一句合并'),
                    ),
                  ],
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.sync_alt),
                  title: const Text('整体偏移'),
                  subtitle: const Text('同步移动本课字幕、单词和意群'),
                  onTap: () async {
                    final n = await ask('整体偏移', 0, signed: true);
                    if (mounted && n != null && n != 0) {
                      edit(() => draft.shift(n));
                    }
                  },
                ),
                TextButton(
                  onPressed: () {
                    final original = widget.book.original;
                    edit(
                      () => widget.book.originalTimeline,
                      target: Timeline.corresponding(draft.lines, i, original),
                    );
                  },
                  child: const Text('恢复原始字幕与导入的时间轴'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
