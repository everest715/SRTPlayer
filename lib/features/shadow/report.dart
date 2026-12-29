import 'dart:convert';
import 'package:flutter/material.dart';
import '../../core/utils/format_utils.dart';
import 'journal.dart';
import 'plan.dart';
import 'training.dart';

class Advice {
  final Plan plan;
  final String reason;
  final Set<int>? only;
  Advice(this.plan, this.reason, [this.only]);
  factory Advice.forLesson(Lesson lesson) {
    final presets = Plan.presets();
    if (lesson.hard.isNotEmpty) {
      return Advice(
        presets[0],
        '放慢速度，集中练习 ${lesson.hard.length} 个难句',
        lesson.hard,
      );
    }
    final pending = <int>{
      for (var i = 0; i < lesson.lines.length; i++)
        if ((lesson.records[i]?.normal ?? 0) == 0 &&
            lesson.records[i]?.mastered != true)
          i,
    };
    if (pending.isNotEmpty) {
      return Advice(presets[1], '先练习尚未完成原速跟读的 ${pending.length} 句', pending);
    }
    final visible = <int>{
      for (var i = 0; i < lesson.lines.length; i++)
        if ((lesson.records[i]?.hidden ?? 0) == 0) i,
    };
    if (visible.isNotEmpty) {
      return Advice(presets[2], '逐渐减少字幕提示，练习最后一遍脱稿', visible);
    }
    return Advice(presets[3], '尝试脱稿并连读全文');
  }
}

class LessonSummary {
  final String name;
  final int length, elapsed;
  final List<Record> stats;
  LessonSummary(Map data)
    : name = jsonDecode(data['lesson'])[0],
      length = jsonDecode(data['lesson'])[1],
      elapsed =
          (data['historyMs'] ?? 0) +
          (data['saved']?['progress']?['elapsed'] ?? 0),
      stats = (data['records'] as Map).values
          .map((v) => Record.parse(v))
          .toList();
  int get last => stats.fold(0, (n, r) => r.last > n ? r.last : n);
  int get mastered => stats.where((s) => s.mastered).length;
  int get hard => stats.where((s) => s.hard).length;
  int get normal => stats.where((s) => s.normal > 0).length;
  int get hidden => stats.where((s) => s.hidden > 0).length;
  int get covered => stats.where((s) => s.count > 0).length;
  static List<LessonSummary> all(Lesson lesson) {
    final result = <LessonSummary>[];
    for (final k in lesson.prefs.getKeys().where(
      (k) => k.startsWith('${lesson.prefix}lesson.'),
    )) {
      final data = jsonDecode(lesson.prefs.getString(k)!);
      if (data['version'] == 1) result.add(LessonSummary(data));
    }
    return result..sort((a, b) => b.last.compareTo(a.last));
  }
}

class FamilyReport extends StatelessWidget {
  final Lesson lesson;
  const FamilyReport(this.lesson, {super.key});
  @override
  Widget build(BuildContext context) {
    final all = LessonSummary.all(lesson);
    final time = all.fold<int>(0, (sum, l) => sum + l.elapsed);
    return Scaffold(
      appBar: AppBar(title: const Text('家长报告')),
      body: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          Text(
            lesson.student,
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 14),
          Text(
            '累计训练 ${formatDuration(time)}  ·  ${all.length} 篇教材',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          const Text('时长含准备和收尾，不含暂停。原速和脱稿按训练片段结束统计，无法证明实际开口或发音准确度。掌握由学生自评。'),
          if (all.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Text('完成第一遍训练后，回到这里查看进度。'),
            ),
          for (final l in all)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.name,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: l.covered / l.length),
                    const SizedBox(height: 8),
                    Text(
                      '已练 ${l.covered}/${l.length} 句 · 累计 ${formatDuration(l.elapsed)}',
                    ),
                    Text(
                      '原速 ${l.normal} 句 · 脱稿 ${l.hidden} 句\n已掌握 ${l.mastered} 句 · 难句 ${l.hard} 句',
                    ),
                    if (l.last != 0)
                      Text(
                        '最近练习 ${DateTime.fromMillisecondsSinceEpoch(l.last).toString().substring(0, 16)}',
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
