import 'package:flutter/material.dart';
import 'journal.dart';
import 'plan.dart';
import 'study.dart';
import 'training.dart';

int dueDay(StudyLine v) => v.book.records[v.index]!.nextReview!;
List<StudyLine> upcoming(List<Lesson> books) {
  final result = <StudyLine>[
    for (final book in books)
      for (final record in book.records.entries)
        if (record.value.nextReview != null) (book: book, index: record.key),
  ];
  return result..sort((a, b) {
    final day = dueDay(a).compareTo(dueDay(b));
    if (day != 0) return day;
    final order = a.book.file.id!.compareTo(b.book.file.id!);
    return order == 0 ? a.index.compareTo(b.index) : order;
  });
}

List<StudyBatch> reviewBatches(List<StudyLine> lines) => batches(
  lines,
  '到期复习',
  Plan('到期复习', [
    const Round(Practice.shadow, .9),
    const Round(Practice.shadow, 1),
  ]),
);

class ReviewList extends StatefulWidget {
  final List<Lesson> books;
  const ReviewList(this.books, {super.key});
  @override
  State<ReviewList> createState() => _ReviewListState();
}

class _ReviewListState extends State<ReviewList> {
  bool busy = false;
  Future<void> run(List<StudyLine> items) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final count = await playBatches(context, reviewBatches(items));
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('本次完成 $count 句复习')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('复习失败 $e')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final today = calendarDay(DateTime.now());
    final all = upcoming(widget.books);
    final due = all.where((v) => dueDay(v) <= today).toList();
    return Scaffold(
      appBar: AppBar(title: Text('复习计划 · ${widget.books.first.student}')),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton(
            onPressed: busy || due.isEmpty ? null : () => run(due),
            child: Text(due.isEmpty ? '今天没有到期复习' : '开始复习 · ${due.length} 句'),
          ),
        ),
      ),
      body: ListView.builder(
        itemCount: all.length + 1,
        padding: const EdgeInsets.all(16),
        itemBuilder: (_, i) {
          if (i == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '待复习 ${due.length} 句 · 后续 ${all.length - due.length} 句',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                const Text(
                  '首次练习后第 1、3、7、14 天复习。逾期保留，每天最多推进一次。每句先以 0.9 倍速跟读，再恢复原速。标为已掌握后停止安排。',
                ),
                const Divider(),
              ],
            );
          }
          final item = all[i - 1], day = dueDay(item), book = item.book;
          final diff = today - day;
          final status = diff > 0
              ? '逾期 $diff 天'
              : diff == 0
              ? '今天'
              : dayLabel(day);
          return ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(book.lines[item.index].text),
            subtitle: Text(
              '$status · 第 ${book.records[item.index]!.reviews + 1}/4 次\n${book.file.fileName} · 第 ${item.index + 1} 句',
            ),
            trailing: diff >= 0
                ? IconButton(
                    tooltip: '复习本句',
                    onPressed: busy ? null : () => run([item]),
                    icon: const Icon(Icons.play_circle_outline),
                  )
                : null,
          );
        },
      ),
    );
  }
}
