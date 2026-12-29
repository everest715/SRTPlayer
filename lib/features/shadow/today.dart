import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import '../../core/utils/format_utils.dart';
import 'journal.dart';
import 'plan.dart';
import 'revision.dart';
import 'study.dart';
import 'training.dart';

class DailyPlan {
  final List<Lesson> books;
  final int day;
  final reviews = <StudyLine>[], fresh = <StudyLine>[], hard = <StudyLine>[];
  int completed = 0, learned = 0;
  late final int goal;
  late final int? course;
  DailyPlan(this.books, this.day) {
    final student = books.first;
    goal = (student.prefs.getInt('${student.prefix}goal') ?? 5).clamp(0, 50);
    final selected = student.prefs.getInt('${student.prefix}course');
    course = books.any((b) => b.file.id == selected) ? selected : null;
    for (final b in books) {
      for (final r in b.records.values) {
        if (r.practiceDay == day) completed++;
        if (r.firstDay == day) learned++;
      }
    }
    reviews.addAll(upcoming(books).where((v) => dueDay(v) <= day));
    final reserved = reviews.toSet();
    for (final v in difficult(books)) {
      final r = v.book.records[v.index]!;
      if (r.practiceDay != day && reserved.add(v)) hard.add(v);
    }
    for (final b in books) {
      if (course != null && b.file.id != course) continue;
      for (
        int i = 0;
        i < b.lines.length && learned + fresh.length < goal;
        i++
      ) {
        final r = b.records[i];
        if (r?.firstDay != null || r?.hard == true || r?.mastered == true) {
          continue;
        }
        final length = b.file.durationMs;
        if (length != null && length > 0 && b.lines[i].startTimeMs >= length) {
          continue;
        }
        fresh.add((book: b, index: i));
      }
    }
  }
  int get remaining => reviews.length + fresh.length + hard.length;
  List<StudyBatch> get tasks => [
    ...reviewBatches(reviews),
    ...batches(fresh, '今日新句', Plan.presets()[1]),
    ...batches(hard, '难句强化', Plan.presets()[0]),
  ];
  Future<void> configure(int count, int? id) async {
    final b = books.first;
    await b.prefs.setInt('${b.prefix}goal', count.clamp(0, 50));
    if (id == null) {
      await b.prefs.remove('${b.prefix}course');
    } else {
      await b.prefs.setInt('${b.prefix}course', id);
    }
  }
}

class TodayCard extends StatefulWidget {
  final Future<List<Lesson>> Function() load;
  final Object revision;
  const TodayCard({super.key, required this.load, required this.revision});
  @override
  State<TodayCard> createState() => _TodayCardState();
}

class _TodayCardState extends State<TodayCard>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  late Future<List<Lesson>> library = widget.load();
  Timer? midnight;
  bool busy = false, visible = false;
  @override
  bool get wantKeepAlive => true;
  int get today => calendarDay(DateTime.now());
  void scheduleDay() {
    midnight?.cancel();
    final now = DateTime.now();
    midnight = Timer(
      DateTime(now.year, now.month, now.day + 1).difference(now),
      () {
        if (mounted) {
          setState(() {});
          scheduleDay();
        }
      },
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    scheduleDay();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      scheduleDay();
      if (mounted) setState(() {});
    }
  }

  @override
  void didUpdateWidget(TodayCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!busy && oldWidget.revision != widget.revision) library = widget.load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.isCurrentOf(context) ?? true;
    if (current && !visible && !busy) library = widget.load();
    visible = current;
  }

  @override
  void dispose() {
    midnight?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> action(Future<void> Function() run) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await run();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('任务失败 $e')));
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          library = widget.load();
        });
      }
    }
  }

  Future<void> settings(DailyPlan plan) async {
    int count = plan.goal;
    int? course = plan.course;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: const Text('每日任务设置'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('每天 $count 个新句'),
                Slider(
                  value: count.toDouble(),
                  divisions: 50,
                  max: 50,
                  label: '$count',
                  onChanged: (v) => refresh(() => count = v.round()),
                ),
                const Text('新课教材'),
                DropdownButton<int>(
                  value: course ?? -1,
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem(value: -1, child: Text('全部教材')),
                    for (final b in plan.books)
                      DropdownMenuItem(
                        value: b.file.id,
                        child: Text(
                          b.file.fileName,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (v) => refresh(() => course = v == -1 ? null : v),
                ),
                const Text('按学生保存。到期复习和难句覆盖所有教材。新句设为 0 可只做复习与强化。'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) await plan.configure(count, course);
  }

  Future<void> start(DailyPlan plan) async {
    final n = await playBatches(context, plan.tasks);
    if (!mounted) return;
    final left = DailyPlan(plan.books, today).remaining;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(left == 0 ? '今日任务已完成' : '今日跟读小结'),
        content: Text('本次完成 $n 句，今日剩余 $left 句。\n中途退出或跳过的任务可从首页继续。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return FutureBuilder<List<Lesson>>(
      future: library,
      builder: (_, snapshot) {
        if (snapshot.hasError) {
          return TextButton(
            onPressed: () => setState(() => library = widget.load()),
            child: const Text('今日跟读加载失败，点此重试'),
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const LinearProgressIndicator();
        }
        final books = snapshot.data!;
        if (books.isEmpty) return const SizedBox.shrink();
        final p = DailyPlan(books, today);
        final b = books.first;
        return Card(
          margin: const EdgeInsets.all(12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '今日跟读',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    Flexible(
                      child: DropdownButton<String>(
                        value: b.student,
                        isExpanded: true,
                        items: [
                          for (final s in b.students)
                            DropdownMenuItem(
                              value: s,
                              child: Text(s, overflow: TextOverflow.ellipsis),
                            ),
                        ],
                        onChanged: busy
                            ? null
                            : (v) => action(() => b.switchStudent(v!)),
                      ),
                    ),
                    IconButton(
                      onPressed: busy ? null : () => action(() => settings(p)),
                      icon: const Icon(Icons.tune),
                      tooltip: '每日任务设置',
                    ),
                  ],
                ),
                Text('今天已练 ${p.completed} 句 · 新句 ${p.learned}/${p.goal}'),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: p.completed / max(1, p.completed + p.remaining),
                ),
                const SizedBox(height: 12),
                Text(
                  '待复习 ${p.reviews.length} 句   新学 ${p.fresh.length} 句   强化 ${p.hard.length} 句',
                ),
                if (p.remaining > 0)
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('查看安排'),
                    children: [
                      for (final batch in p.tasks)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '${batch.title} · ${batch.book.file.fileName}',
                          ),
                          subtitle: Text(
                            '${batch.indices.length} 句 · 约 ${formatDuration(estimateTraining(batch.plan, batch.clips, batch.book.records))}',
                          ),
                        ),
                    ],
                  ),
                FilledButton.icon(
                  onPressed: busy || p.remaining == 0
                      ? null
                      : () => action(() => start(p)),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(
                    busy
                        ? '正在准备…'
                        : p.remaining == 0
                        ? '今日暂无待练任务'
                        : p.completed > 0
                        ? '继续今日跟读'
                        : '开始今日跟读',
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
