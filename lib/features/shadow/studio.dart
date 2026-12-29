import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/storage/audio_library.dart';
import '../../core/utils/format_utils.dart';
import '../../models/audio_file.dart';
import '../../models/sentence.dart';
import 'journal.dart';
import 'plan.dart';
import 'training.dart';
import 'compare.dart';
import 'report.dart';
import 'timeline.dart';
import 'groups.dart';
import 'calibration.dart';

const modes = ['听示范', '跟随原音', '听后复述', '独立朗读'];
const prompts = ['全文', '挖空', '首字母', '隐藏'];
const units = ['逐句', '意群再整句', '原音连播'];
const reviews = ['不连读', '分组连读', '累积连读'];

Future<void> openStudio(
  BuildContext context,
  AudioFile file,
  List<Sentence> lines,
  int current,
) async {
  final book = Lesson(file, lines, await SharedPreferences.getInstance());
  if (context.mounted) {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => Studio(book, current)),
    );
  }
}

class Studio extends StatefulWidget {
  final Lesson lesson;
  final int current;
  const Studio(this.lesson, this.current, {super.key});
  @override
  State<Studio> createState() => _StudioState();
}

class _StudioState extends State<Studio> {
  Lesson get book => widget.lesson;
  late Plan plan = book.selected.copy();
  int first = 0;
  late int last = book.lines.length - 1;
  bool busy = false;
  int get current =>
      Timeline.corresponding(book.original, widget.current, book.lines);
  void resetRange() {
    first = 0;
    last = book.lines.length - 1;
  }

  void info(String s) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
    }
  }

  Future<void> guard(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (e) {
      info('操作失败 $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<String?> name(String title) async {
    var text = '';
    return showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: TextField(
          autofocus: true,
          maxLength: 30,
          onChanged: (v) => text = v.trim(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (text.isNotEmpty) Navigator.pop(c, text);
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<void> preview() async {
    final steps = schedule(
      book.lines,
      plan,
      first: first,
      last: last,
      duration: book.file.durationMs,
      phrases: plan.unit == UnitKind.phrase ? book.drills : const [],
    );
    final total = estimateTraining(plan, steps, book.records);
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: AppBar(title: const Text('训练预览')),
          body: SafeArea(
            child: ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: steps.length + 1,
              itemBuilder: (_, index) {
                if (index == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        plan.name,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      Text(
                        '第 ${first + 1} 至 ${last + 1} 句 · ${plan.cycles} 轮 · ${steps.length} 个片段',
                      ),
                      Text(
                        '预计 ${formatDuration(((total + 999) ~/ 1000) * 1000)}',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const Text('包含准备、复述、收尾和切句时间，不含暂停、临时加练和设备加载时间。'),
                      const Divider(),
                    ],
                  );
                }
                final c = steps[index - 1], rule = c.rule;
                final label = c.first == c.last
                    ? '第 ${c.first + 1} 句'
                    : '第 ${c.first + 1}–${c.last + 1} 句';
                final delay = rule.delay == 0 || rule.prompt == Prompt.hidden
                    ? ''
                    : ' · ${rule.delay < 0 ? "提前" : "延迟"} ${rule.delay.abs()} ms';
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '$index. $label · ${c.label ?? modes[rule.practice.index]}',
                  ),
                  subtitle: Text(
                    '${c.phrase ?? book.lines[c.first].text}\n${plannedSpeed(plan, c, book.records)}× · 原音 ${rule.practice == Practice.silent ? 0 : rule.volume}% · ${prompts[rule.prompt.index]}$delay',
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Future<void> run({
    bool resume = false,
    Set<int>? only,
    Plan? override,
  }) async {
    final selected = override ?? plan;
    final audio = AudioPlayerService();
    Training? training;
    try {
      final source = await AudioLibrary.resolve(book.file.audioUri);
      await audio.setUrl(source);
      if (!mounted) return;
      final setup = resume
          ? book.saved!
          : book.begin(
              selected,
              only == null ? first : 0,
              only == null ? last : book.lines.length - 1,
              only,
            );
      final progress = Progress.parse(setup['progress']);
      training = Training(
        audio,
        book.lines,
        Plan.parse(setup['plan']),
        book.buildClips(setup),
        book.records,
        progress,
        () {
          setup['progress'] = progress.toJson();
          unawaited(
            book.write().catchError((Object e) {
              info('保存进度失败 $e');
            }),
          );
        },
        daily: book.daily,
      );
      final task = training;
      final route = MaterialPageRoute<String>(
        builder: (_) => PracticeView(task, book.words, source: source),
      );
      final result = await Navigator.push<String>(context, route);
      await task.close();
      // Detach the old headset handler before opening another practice page.
      await route.completed;
      if (!mounted) return;
      if (result == 'hard') {
        await run(only: book.hard, override: Plan.presets()[1]);
      }
      if (result == 'all') {
        first = 0;
        last = book.lines.length - 1;
        await run(
          override: Plan.presets()[4]
            ..rounds = [const Round(Practice.shadow, 1)],
        );
      }
    } finally {
      if (training == null) {
        await audio.dispose();
      } else {
        await training.close();
        training.dispose();
      }
    }
  }

  Future<void> manage(String action) async {
    switch (action) {
      case '字幕校准':
        final saved = await Navigator.push<bool>(
          context,
          MaterialPageRoute(builder: (_) => Calibration(book, current)),
        );
        if (saved == true && mounted) {
          resetRange();
          info('已保存跟读字幕');
        }
      case '新建学生':
        final n = await name(action);
        if (n != null) {
          await book.switchStudent(n);
          resetRange();
          plan = book.selected.copy();
        }
      case '保存方案':
        final n = await name('方案名称');
        if (n != null) {
          plan.name = n;
          await book.savePlan(plan, '自定义');
          info('方案已保存');
        }
      case '设为文件夹默认':
      case '设为学生默认':
        await book.savePlan(plan, action.contains('文件夹') ? '文件夹' : '学生');
        info('已保存，未单独设置的教材会使用此方案');
      case '导出本课记录':
        final bytes = Uint8List.fromList(utf8.encode(book.export()));
        final path = await FilePicker.platform.saveFile(
          fileName: 'shadow.json',
          bytes: bytes,
        );
        if (path != null && !Platform.isAndroid && !Platform.isIOS) {
          await File(path).writeAsBytes(bytes);
        }
      case '恢复本课记录':
      case '导入时间轴':
        final pick = await FilePicker.platform.pickFiles();
        if (pick == null || !mounted) return;
        final raw = await File(pick.files.single.path!).readAsString();
        if (action == '恢复本课记录') {
          if (!mounted) return;
          final ok = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('覆盖当前学生的本课记录？'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: const Text('恢复'),
                ),
              ],
            ),
          );
          if (ok != true) return;
          await book.restore(raw);
          resetRange();
          plan = book.selected.copy();
        } else {
          final data = jsonDecode(raw) as Map;
          if (!data.containsKey('words') && !data.containsKey('phrases')) {
            throw const FormatException('需要 words 或 phrases');
          }
          final words = Cue.parse(data['words'] ?? []),
              phrases = Cue.parse(data['phrases'] ?? []);
          if (phrases.any(
            (p) => !book.lines.any(
              (l) => l.startTimeMs <= p.start && l.endTimeMs >= p.end,
            ),
          )) {
            throw const FormatException('意群需在某一句的时间范围内');
          }
          book.replaceCues(
            newWords: data.containsKey('words') ? words : null,
            newPhrases: data.containsKey('phrases') ? phrases : null,
          );
          await book.write();
        }
        info('导入完成');
    }
  }

  Widget choose<T>(
    T value,
    Iterable<T> choices,
    String Function(T) label,
    void Function(T) change,
  ) => DropdownButton<T>(
    value: value,
    items: [
      for (final c in choices)
        DropdownMenuItem(value: c, child: Text(label(c))),
    ],
    onChanged: (v) {
      if (v != null) setState(() => change(v));
    },
  );
  Widget number(
    String title,
    int v,
    int min,
    int max,
    ValueChanged<int> set, {
    int step = 1,
    String suffix = '',
  }) => Row(
    children: [
      Expanded(child: Text(title)),
      IconButton(
        onPressed: v <= min
            ? null
            : () => setState(() => set((v - step).clamp(min, max))),
        icon: const Icon(Icons.remove),
      ),
      Text('$v$suffix'),
      IconButton(
        onPressed: v >= max
            ? null
            : () => setState(() => set((v + step).clamp(min, max))),
        icon: const Icon(Icons.add),
      ),
    ],
  );
  Widget toggle(String title, bool v, ValueChanged<bool> set) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    value: v,
    onChanged: (v) => setState(() => set(v)),
  );
  Widget roundEditor(int i) {
    final r = plan.rounds[i];
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Wrap(
          spacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('第 ${i + 1} 遍'),
            choose(
              r.practice,
              Practice.values,
              (v) => modes[v.index],
              (v) => plan.rounds[i] = r.copy(mode: v),
            ),
            choose(
              r.speed,
              speeds,
              (v) => '$v×',
              (v) => plan.rounds[i] = r.copy(rate: v),
            ),
            choose(
              r.prompt,
              Prompt.values,
              (v) => prompts[v.index],
              (v) => plan.rounds[i] = r.copy(hint: v),
            ),
            if (r.practice != Practice.silent)
              choose(
                r.volume,
                ({...List.generate(11, (i) => i * 10), r.volume}.toList()
                  ..sort()),
                (v) => '原音 $v%',
                (v) => plan.rounds[i] = r.copy(gain: v),
              ),
            if (r.prompt != Prompt.hidden)
              choose(
                r.delay,
                ({-1000, -500, -300, 0, 300, 500, 1000, r.delay}.toList()
                  ..sort()),
                (v) => v == 0 ? '字幕同步' : '${v < 0 ? "提前" : "延迟"} ${v.abs()} ms',
                (v) => plan.rounds[i] = r.copy(timing: v),
              ),
            IconButton(
              tooltip: '移除此轮',
              onPressed: plan.rounds.length == 1
                  ? null
                  : () => setState(() => plan.rounds.removeAt(i)),
              icon: const Icon(Icons.remove_circle_outline),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final advice = Advice.forLesson(book);
    final checkpoint = book.saved;
    final theme = Theme.of(context);
    final resumes =
        checkpoint != null && checkpoint['progress']['phase'] != 'done';
    return Scaffold(
      appBar: AppBar(
        title: const Text('影子跟读'),
        actions: [
          IconButton(
            tooltip: '家长报告',
            icon: const Icon(Icons.insights),
            onPressed: busy
                ? null
                : () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => FamilyReport(book)),
                  ),
          ),
          PopupMenuButton<String>(
            enabled: !busy,
            onSelected: (v) => guard(() => manage(v)),
            itemBuilder: (_) => [
              for (final s in [
                '保存方案',
                '设为学生默认',
                if (book.file.folderId != null) '设为文件夹默认',
                '新建学生',
                '字幕校准',
                '导入时间轴',
                '导出本课记录',
                '恢复本课记录',
              ])
                PopupMenuItem(value: s, child: Text(s)),
            ],
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              TextButton.icon(
                onPressed: busy ? null : () => guard(preview),
                icon: const Icon(Icons.list_alt),
                label: const Text('预览'),
              ),
              Expanded(
                child: FilledButton.icon(
                  onPressed: busy ? null : () => guard(() => run()),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(
                    busy
                        ? '正在准备…'
                        : resumes
                        ? '重新开始训练'
                        : '开始跟读',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      body: AbsorbPointer(
        absorbing: busy,
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          children: [
            Text(book.file.fileName, style: theme.textTheme.titleLarge),
            Wrap(
              spacing: 14,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Icon(Icons.person_outline),
                choose(
                  book.student,
                  book.students,
                  (v) => v,
                  (v) => guard(() async {
                    await book.switchStudent(v);
                    resetRange();
                    plan = book.selected.copy();
                  }),
                ),
                Text(
                  '${book.lines.length} 句 · ${book.records.values.where((r) => r.mastered).length} 已掌握',
                ),
              ],
            ),
            if (resumes)
              FilledButton.tonalIcon(
                onPressed: () => guard(() => run(resume: true)),
                icon: const Icon(Icons.play_circle_outline),
                label: Text('继续上次训练 · ${checkpoint['plan']['name']}'),
              ),
            const SizedBox(height: 12),
            Text('选择训练方案', style: theme.textTheme.titleMedium),
            Wrap(
              spacing: 8,
              children: [
                for (final p in [...Plan.presets(), ...book.custom.values])
                  ChoiceChip(
                    label: Text(p.name),
                    selected: plan.name == p.name,
                    onSelected: (_) => setState(() => plan = p.copy()),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 14,
              children: [
                choose(
                  plan.unit,
                  UnitKind.values,
                  (v) => units[v.index],
                  (v) => plan.unit = v,
                ),
                if (plan.unit != UnitKind.passage)
                  choose(
                    plan.review,
                    Review.values,
                    (v) => reviews[v.index],
                    (v) => plan.review = v,
                  ),
              ],
            ),
            if (plan.unit != UnitKind.passage) ...[
              toggle('自适应跟读', plan.adaptive, (v) => plan.adaptive = v),
              if (plan.adaptive)
                const Text('仅整句跟随原音时生效。按反馈加练并记住每句速度。很熟练会跳到下一句。'),
            ],
            if (plan.unit == UnitKind.phrase) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('调整意群'),
                trailing: const Icon(Icons.edit_outlined),
                subtitle: Text(
                  '${book.phrases.isEmpty && !book.manual ? "自动切分" : "使用已保存的分组"} · 缺少词级时间时按词数估算',
                ),
                onTap: () => guard(() async {
                  final cues = await editGroups(
                    context,
                    book.lines,
                    book.words,
                    book.phrases,
                    book.manual,
                  );
                  if (cues != null) {
                    book.replaceCues(newPhrases: cues);
                    book.manual = true;
                    await book.write();
                  }
                }),
              ),
              toggle('逐步连读意群', plan.buildUp, (v) => plan.buildUp = v),
            ],
            toggle(
              '缺少词级时间时估算高亮',
              plan.approximate,
              (v) => plan.approximate = v,
            ),
            if (plan.review != Review.none && plan.unit != UnitKind.passage)
              number('每组句数', plan.groupSize, 2, 10, (v) => plan.groupSize = v),
            for (int i = 0; i < plan.rounds.length; i++) roundEditor(i),
            TextButton.icon(
              onPressed: plan.rounds.length >= 20
                  ? null
                  : () => setState(() => plan.rounds.add(plan.rounds.last)),
              icon: const Icon(Icons.add),
              label: const Text('再加一遍'),
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text('第 ${first + 1} 至 ${last + 1} 句 · ${plan.cycles} 轮'),
              children: [
                if (book.lines.length > 1)
                  RangeSlider(
                    min: 1,
                    max: book.lines.length.toDouble(),
                    divisions: book.lines.length - 1,
                    values: RangeValues(first + 1.0, last + 1.0),
                    onChanged: (v) => setState(() {
                      first = v.start.round() - 1;
                      last = v.end.round() - 1;
                    }),
                  ),
                number('起点', first + 1, 1, last + 1, (v) => first = v - 1),
                number(
                  '终点',
                  last + 1,
                  first + 1,
                  book.lines.length,
                  (v) => last = v - 1,
                ),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: () => setState(() => first = last = current),
                      child: const Text('仅当前句'),
                    ),
                    TextButton(
                      onPressed: () => setState(() {
                        first = 0;
                        last = book.lines.length - 1;
                      }),
                      child: const Text('选全文'),
                    ),
                  ],
                ),
                number('区间循环', plan.cycles, 1, 10, (v) => plan.cycles = v),
                toggle('开始前先听选段原音', plan.intro, (v) => plan.intro = v),
                toggle('结束后连读选段', plan.finale, (v) => plan.finale = v),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('节奏与句子边界'),
              children: [
                number(
                  '准备',
                  plan.ready,
                  0,
                  5000,
                  (v) => plan.ready = v,
                  step: 100,
                  suffix: ' ms',
                ),
                number(
                  '跟读收尾',
                  plan.tail,
                  0,
                  5000,
                  (v) => plan.tail = v,
                  step: 100,
                  suffix: ' ms',
                ),
                number(
                  '切换下句',
                  plan.gap,
                  0,
                  5000,
                  (v) => plan.gap = v,
                  step: 100,
                  suffix: ' ms',
                ),
                number(
                  '句首提前',
                  plan.lead,
                  0,
                  1000,
                  (v) => plan.lead = v,
                  step: 50,
                  suffix: ' ms',
                ),
                number(
                  '句尾延长',
                  plan.pad,
                  0,
                  1000,
                  (v) => plan.pad = v,
                  step: 50,
                  suffix: ' ms',
                ),
                toggle('训练时屏幕常亮', plan.awake, (v) => plan.awake = v),
              ],
            ),
            Card(
              child: ListTile(
                title: Text('建议 · ${advice.plan.name}'),
                subtitle: Text(advice.reason),
                trailing: const Icon(Icons.play_circle),
                onTap: () => guard(() {
                  first = 0;
                  last = book.lines.length - 1;
                  return run(only: advice.only, override: advice.plan);
                }),
              ),
            ),
            if (book.hard.isNotEmpty)
              OutlinedButton(
                onPressed: () => guard(() => run(only: book.hard)),
                child: Text('强化练习 · ${book.hard.length} 个难句'),
              ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('本课学习记录'),
              children: [
                for (final i in book.records.keys.toList()..sort())
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${i + 1}. ${book.lines[i].text}'),
                    subtitle: Text(
                      '示范 ${book.records[i]!.listens} 遍 · 练习 ${book.records[i]!.count} 遍 · 加练 ${book.records[i]!.extra} 次${book.records[i]!.fastest > 0 ? ' · 最高 ${book.records[i]!.fastest}×' : ''}${book.records[i]!.unclassified > 0 ? ' · 旧版未分类 ${book.records[i]!.unclassified} 遍' : ''}\n${book.records[i]!.mastered ? '已掌握' : '练习中'} · 脱稿 ${book.records[i]!.hidden} 遍',
                    ),
                    trailing: IconButton(
                      tooltip: '需要强化',
                      icon: Icon(
                        book.records[i]!.hard ? Icons.star : Icons.star_border,
                      ),
                      onPressed: () => guard(() async {
                        final r = book.records[i]!;
                        r.hard = !r.hard;
                        if (r.hard) r.mastered = false;
                        await book.write();
                      }),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class PracticeView extends StatefulWidget {
  final Training task;
  final List<Cue> words;
  final String? source, queueTitle;
  const PracticeView(
    this.task,
    this.words, {
    super.key,
    this.source,
    this.queueTitle,
  });
  @override
  State<PracticeView> createState() => _PracticeViewState();
}

class _PracticeViewState extends State<PracticeView>
    with WidgetsBindingObserver {
  Training get t => widget.task;
  bool controls = true;
  static const device = MethodChannel('srt_player/training');
  bool? media;
  Future<void> publish(bool? playing) async {
    if (media == playing || !(Platform.isAndroid || Platform.isIOS)) return;
    media = playing;
    try {
      await device.invokeMethod('media', playing);
    } on PlatformException catch (e) {
      debugPrint('$e');
    } on MissingPluginException {
      debugPrint('媒体按键不可用');
    }
  }

  Future<void> remote(MethodCall call) async {
    if (!mounted ||
        t.done ||
        !ModalRoute.of(context)!.isCurrent ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    switch (call.method) {
      case 'play':
        t.resume();
      case 'pause':
        t.pause();
      case 'toggle':
        t.running ? t.pause() : t.resume();
      case 'next':
        t.next();
      case 'previous':
        t.restart(previous: true);
    }
  }

  bool awake = false;
  Future<void> screen(bool on) async {
    if (awake == on || !(Platform.isIOS || Platform.isAndroid)) return;
    awake = on;
    try {
      await device.invokeMethod('awake', on);
    } on PlatformException catch (e) {
      debugPrint('$e');
    } on MissingPluginException {
      debugPrint('常亮不可用');
    }
  }

  void changed() {
    screen(t.plan.awake && t.running);
    publish(t.done ? null : t.running);
    if (t.done && widget.queueTitle != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context, 'next');
        }
      });
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    device.setMethodCallHandler(remote);
    t.addListener(changed);
    t.resume();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      t.reveal(false);
      t.pause();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    t.removeListener(changed);
    device.setMethodCallHandler(null);
    publish(null);
    screen(false);
    t.pause();
    super.dispose();
  }

  Widget caption(String text, Prompt prompt, TextStyle style) {
    if (prompt != Prompt.full) {
      return Text(
        masked(text, prompt),
        textAlign: TextAlign.center,
        style: style,
      );
    }
    final line = t.lines[t.captionLine];
    final left = max(line.startTimeMs, t.clip.start),
        right = min(line.endTimeMs, t.clip.end);
    var cues = inRange(widget.words, left, right);
    final approx = cues.isEmpty && t.plan.approximate;
    if (approx) cues = estimate(text, left, right);
    if (cues.isEmpty) {
      return Text(text, textAlign: TextAlign.center, style: style);
    }
    final spans = <TextSpan>[];
    var cursor = 0;
    for (final w in cues) {
      final start = text.indexOf(w.text, cursor);
      if (start < 0) continue;
      final active = w.start <= t.captionPosition && t.captionPosition < w.end;
      final colors = Theme.of(context).colorScheme;
      spans.add(TextSpan(text: text.substring(cursor, start)));
      spans.add(
        TextSpan(
          text: w.text,
          style: active
              ? TextStyle(
                  backgroundColor: colors.primary,
                  color: colors.onPrimary,
                )
              : w.end <= t.captionPosition
              ? TextStyle(color: colors.outline)
              : null,
        ),
      );
      cursor = start + w.text.length;
    }
    spans.add(TextSpan(text: text.substring(cursor)));
    final rich = Text.rich(
      TextSpan(children: spans),
      textAlign: TextAlign.center,
      style: style,
    );
    return approx ? Column(children: [rich, const Text("估算高亮")]) : rich;
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: t,
    builder: (context, _) {
      final p = t.p, c = t.clip, theme = Theme.of(context);
      final i = t.sentence;
      final prompt = t.prompt;
      final stats = t.records[i];
      final waiting = p.phase != Phase.audio;
      final label = switch (p.phase) {
        Phase.ready => '准备',
        Phase.tail => '收尾',
        Phase.answer => '自己读',
        Phase.gap => '下一句',
        _ => c.label ?? modes[c.rule.practice.index],
      };
      final counter = t.looping
          ? '无限跟读 · 已练 ${p.loops} 遍'
          : c.label ??
                '${c.phrase == null ? '' : '意群 · '}第 ${c.round + 1}/${t.plan.rounds.length} 遍';
      if (t.done && widget.queueTitle != null) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      if (t.done) {
        return Scaffold(
          appBar: AppBar(title: const Text('训练小结')),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(32),
              children: [
                Icon(
                  Icons.task_alt,
                  size: 68,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: 18),
                Text(
                  formatDuration(t.elapsed),
                  style: theme.textTheme.displaySmall,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                for (final row in [
                  ('听过示范', p.listened.length),
                  ('已练句数', p.practiced.length),
                  ('完成全部指定遍次', t.completed.length),
                  ('完成片段（含示范和加练）', t.roundCount),
                  ('原速及以上', p.normal.length),
                  ('脱稿练习', p.hidden.length),
                  ('本课难句', t.records.values.where((r) => r.hard).length),
                ])
                  ListTile(
                    title: Text(row.$1),
                    trailing: Text(
                      '${row.$2}',
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                const Text('按训练进度统计，未检测是否开口。加练不替代计划遍次。'),
                const SizedBox(height: 20),
                if (t.records.values.any((r) => r.hard))
                  FilledButton(
                    onPressed: () => Navigator.pop(context, 'hard'),
                    child: const Text('强化难句'),
                  ),
                OutlinedButton(
                  onPressed: () => Navigator.pop(context, 'all'),
                  child: const Text('全文原速跟读'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('完成并返回'),
                ),
              ],
            ),
          ),
        );
      }
      return Scaffold(
        appBar: AppBar(
          title: Text('第 ${i + 1} / ${t.lines.length} 句'),
          actions: [
            if (widget.source != null && (Platform.isIOS || Platform.isAndroid))
              IconButton(
                tooltip: '录音对比',
                icon: const Icon(Icons.mic_none),
                onPressed: () async {
                  t.pause();
                  // The comparison page shows the sentence in full.
                  t.reveal(true);
                  t.reveal(false);
                  final line = t.lines[i];
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => Compare(
                        widget.source!,
                        c.phrase ?? line.text,
                        c.first == c.last ? c.start : line.startTimeMs,
                        c.first == c.last ? c.end : line.endTimeMs,
                        t.speed,
                      ),
                    ),
                  );
                },
              ),
            IconButton(
              tooltip: '标记难句',
              onPressed: () => t.toggleHard(i),
              icon: Icon(stats?.hard == true ? Icons.star : Icons.star_outline),
            ),
            IconButton(
              tooltip: '显示或隐藏控制栏',
              onPressed: () => setState(() => controls = !controls),
              icon: Icon(controls ? Icons.fullscreen : Icons.fullscreen_exit),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (widget.queueTitle != null)
                Text(
                  widget.queueTitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              LinearProgressIndicator(value: p.cursor / t.clips.length),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) => SingleChildScrollView(
                    key: ValueKey((t.captionLine, c.phrase)),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: box.maxHeight),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 14,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              '${p.repeat && !t.looping ? '加练 · ' : ''}$counter   ·   ${t.speed}×${t.plan.cycles > 1 ? '   ·   第 ${c.cycle + 1} 轮' : ''}',
                              style: theme.textTheme.titleMedium,
                            ),
                            if (c.rule.delay == 0 &&
                                prompt == Prompt.full &&
                                (p.promptOverride ?? c.rule.prompt) ==
                                    Prompt.full &&
                                i > 0)
                              Padding(
                                padding: const EdgeInsets.only(top: 20),
                                child: Text(
                                  t.lines[i - 1].text,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: theme.colorScheme.outline,
                                  ),
                                ),
                              ),
                            const SizedBox(height: 20),
                            if (t.waitingForCaption)
                              const Text('···')
                            else
                              caption(
                                c.phrase ?? t.lines[t.captionLine].text,
                                prompt,
                                theme.textTheme.headlineMedium!.copyWith(
                                  fontWeight: FontWeight.w600,
                                  height: 1.4,
                                ),
                              ),
                            const SizedBox(height: 20),
                            if (c.rule.delay == 0 &&
                                prompt == Prompt.full &&
                                (p.promptOverride ?? c.rule.prompt) ==
                                    Prompt.full &&
                                i + 1 < t.lines.length)
                              Text(
                                t.lines[i + 1].text,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: theme.colorScheme.outline,
                                ),
                              ),
                            const SizedBox(height: 18),
                            TextButton(
                              onPressed: waiting && t.running
                                  ? t.skipWait
                                  : null,
                              child: Text(
                                !t.running
                                    ? '已暂停'
                                    : waiting
                                    ? '$label  ${(p.remaining / 1000).toStringAsFixed(1)} s · 跳过'
                                    : label,
                                style: TextStyle(
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            ),
                            if (t.error != null)
                              Text(
                                t.error!,
                                style: TextStyle(
                                  color: theme.colorScheme.error,
                                ),
                              ),
                            if (controls && t.canAdapt)
                              Wrap(
                                alignment: WrapAlignment.center,
                                children: [
                                  for (final level in ResponseLevel.values)
                                    TextButton(
                                      onPressed: () => t.respond(level),
                                      child: Text(
                                        const [
                                          '太快了 −0.1',
                                          '没跟上',
                                          '基本跟上 +0.05',
                                          '很熟练 · 下一句',
                                        ][level.index],
                                      ),
                                    ),
                                ],
                              ),
                            if (controls)
                              Wrap(
                                alignment: WrapAlignment.center,
                                spacing: 8,
                                children: [
                                  OutlinedButton(
                                    onPressed: t.again,
                                    child: Text(
                                      t.continuous && !t.looping
                                          ? '重放本段'
                                          : '再来一次',
                                    ),
                                  ),
                                  OutlinedButton(
                                    onPressed: () => t.restart(),
                                    child: Text(
                                      t.continuous ? '从本句重播' : '重练本句',
                                    ),
                                  ),
                                  OutlinedButton(
                                    onPressed: t.master,
                                    child: const Text('已掌握'),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (controls) ...[
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IconButton(
                      tooltip: '减速',
                      onPressed: t.speedIndex <= 0
                          ? null
                          : () => t.changeSpeed(t.options[t.speedIndex - 1]),
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                    TextButton(
                      onPressed: p.overrideRate == null
                          ? null
                          : () => t.changeSpeed(null),
                      child: Text(
                        p.overrideRate == null
                            ? '${t.speed}×'
                            : '${t.speed}× · 恢复默认',
                      ),
                    ),
                    IconButton(
                      tooltip: '加速',
                      onPressed: t.speedIndex >= t.options.length - 1
                          ? null
                          : () => t.changeSpeed(t.options[t.speedIndex + 1]),
                      icon: const Icon(Icons.add_circle_outline),
                    ),
                    IconButton.filledTonal(
                      tooltip: t.looping ? '退出无限跟读，继续原进度' : '无限跟读本句',
                      onPressed: t.toggleLoop,
                      isSelected: t.looping,
                      selectedIcon: const Icon(Icons.repeat_one_on),
                      icon: const Icon(Icons.repeat_one),
                    ),
                  ],
                ),
                LinearProgressIndicator(value: p.offset / c.length),
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    PopupMenuButton<int>(
                      tooltip: '字幕提示',
                      icon: const Icon(Icons.subtitles_outlined),
                      onSelected: (v) =>
                          t.changePrompt(v < 0 ? null : Prompt.values[v]),
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: -1, child: Text('跟随方案')),
                        for (final q in Prompt.values)
                          PopupMenuItem(
                            value: q.index,
                            child: Text(prompts[q.index]),
                          ),
                      ],
                    ),
                    IconButton(
                      tooltip: '上一句',
                      onPressed: () => t.restart(previous: true),
                      icon: const Icon(Icons.skip_previous),
                    ),
                    IconButton.filled(
                      tooltip: t.running ? '暂停' : '继续',
                      iconSize: 36,
                      onPressed: t.running ? t.pause : t.resume,
                      icon: Icon(t.running ? Icons.pause : Icons.play_arrow),
                    ),
                    IconButton(
                      tooltip: '下一句',
                      onPressed: t.next,
                      icon: const Icon(Icons.skip_next),
                    ),
                    Listener(
                      onPointerDown: (_) => t.reveal(true),
                      onPointerUp: (_) => t.reveal(false),
                      onPointerCancel: (_) => t.reveal(false),
                      child: const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text('按住看原文'),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}
