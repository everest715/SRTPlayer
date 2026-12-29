import 'package:flutter/material.dart';
import '../../models/sentence.dart';
import 'plan.dart';

List<Cue> inRange(List<Cue> words, int start, int end) {
  int lo = 0, hi = words.length;
  while (lo < hi) {
    final mid = (lo + hi) ~/ 2;
    if (words[mid].start < start) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return [
    for (int k = lo; k < words.length && words[k].start < end; k++)
      if (words[k].end <= end) words[k],
  ];
}

List<Cue> estimate(String text, int start, int end) {
  final tokens = RegExp(r'\S+').allMatches(text).toList();
  if (tokens.isEmpty || end - start < tokens.length) return [];
  int at(int i) => start + ((end - start) * i ~/ tokens.length);
  return [for (final (i, m) in tokens.indexed) Cue(at(i), at(i + 1), m[0]!)];
}

class Groups {
  final Sentence line;
  final List<Cue> tokens;
  final bool estimated;
  final breaks = <int>{};
  final offsets = <int>[];
  Groups._(this.line, this.tokens, this.estimated);
  factory Groups(Sentence line, List<Cue> words) {
    final w = inRange(words, line.startTimeMs, line.endTimeMs);
    Groups? match(List<Cue> list, bool approx) {
      if (list.isEmpty) return null;
      final g = Groups._(line, list, approx);
      int cursor = 0;
      for (final word in list) {
        final index = line.text.indexOf(word.text, cursor);
        if (index < 0 ||
            RegExp(
              r'[\p{L}\p{N}]',
              unicode: true,
            ).hasMatch(line.text.substring(cursor, index))) {
          return null;
        }
        g.offsets.add(index);
        cursor = index + word.text.length;
      }
      return RegExp(
            r'[\p{L}\p{N}]',
            unicode: true,
          ).hasMatch(line.text.substring(cursor))
          ? null
          : g;
    }

    final g =
        match(w, false) ??
        match(estimate(line.text, line.startTimeMs, line.endTimeMs), true) ??
        Groups._(line, [], true);
    int last = 0;
    for (int i = 1; i < g.tokens.length; i++) {
      final prev = g.tokens[i - 1], next = g.tokens[i];
      final punctuation = RegExp(
        r'[,;:!?，。；！？]',
      ).hasMatch(line.text.substring(g.offsets[i - 1], g.offsets[i]));
      if (punctuation ||
          next.start - prev.end >= 300 ||
          (i - last >= 5 && g.tokens.length - i >= 2)) {
        g.breaks.add(i);
        last = i;
      }
    }
    return g;
  }
  List<Cue> get phrases {
    if (breaks.isEmpty) return [];
    final result = <Cue>[];
    int first = 0;
    for (final end in [...(breaks.toList()..sort()), tokens.length]) {
      result.add(
        Cue(
          tokens[first].start,
          tokens[end - 1].end,
          line.text
              .substring(
                first == 0 ? 0 : offsets[first],
                end == tokens.length ? null : offsets[end],
              )
              .trim(),
        ),
      );
      first = end;
    }
    return result;
  }
}

Future<List<Cue>?> editGroups(
  BuildContext context,
  List<Sentence> lines,
  List<Cue> words,
  List<Cue> existing,
  bool manual,
) {
  final groups = lines.map((s) => Groups(s, words)).toList();
  final changed = <int>{};
  if ((manual || existing.isNotEmpty)) {
    for (final g in groups) {
      final old = inRange(existing, g.line.startTimeMs, g.line.endTimeMs);
      g.breaks.clear();
      for (final phrase in old.skip(1)) {
        final index = g.tokens.indexWhere((w) => w.start >= phrase.start);
        if (index > 0) g.breaks.add(index);
      }
    }
  }
  return Navigator.push<List<Cue>>(
    context,
    MaterialPageRoute(
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => Scaffold(
          appBar: AppBar(
            title: const Text('调整意群'),
            actions: [
              TextButton(
                onPressed: () => refresh(() {
                  for (int i = 0; i < lines.length; i++) {
                    groups[i] = Groups(lines[i], words);
                    changed.add(i);
                  }
                }),
                child: const Text('自动切分'),
              ),
              TextButton(
                onPressed: () {
                  final result = <Cue>[];
                  for (final (i, g) in groups.indexed) {
                    final pieces =
                        (manual || existing.isNotEmpty) && !changed.contains(i)
                        ? inRange(
                            existing,
                            g.line.startTimeMs,
                            g.line.endTimeMs,
                          )
                        : g.phrases;
                    result.addAll(pieces);
                  }
                  for (int k = 1; k < result.length; k++) {
                    if (result[k].start < result[k - 1].end) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        const SnackBar(content: Text('字幕重叠，请先校准句界')),
                      );
                      return;
                    }
                  }
                  Navigator.pop(ctx, result);
                },
                child: const Text('保存'),
              ),
            ],
          ),
          body: ListView.builder(
            itemCount: groups.length,
            padding: const EdgeInsets.all(16),
            itemBuilder: (_, i) {
              final g = groups[i];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (i == 0) const Text('点选每个新意群的首词，再点一次取消。保存后用于本课新训练。'),
                  const Divider(),
                  Text('第 ${i + 1} 句 · ${g.estimated ? "估算时间" : "逐词时间轴"}'),
                  Wrap(
                    spacing: 4,
                    children: [
                      for (final (j, w) in g.tokens.indexed)
                        FilterChip(
                          label: Text(w.text),
                          selected: j == 0 || g.breaks.contains(j),
                          onSelected: j == 0
                              ? null
                              : (v) => refresh(() {
                                  changed.add(i);
                                  if (v) {
                                    g.breaks.add(j);
                                  } else {
                                    g.breaks.remove(j);
                                  }
                                }),
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}
