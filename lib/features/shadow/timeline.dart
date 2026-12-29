import 'dart:math';
import '../../models/sentence.dart';
import 'plan.dart';

// A non-destructive, student-specific copy. The original SRT and database
// sentence IDs remain the source of truth for the regular player.
class Timeline {
  final List<Sentence> lines;
  final List<Cue> words, phrases;
  final int? duration;
  const Timeline(this.lines, this.words, this.phrases, this.duration);

  static String content(String text) => text.replaceAll(RegExp(r'\s+'), '');
  static List<(int, int)> spans(List<Sentence> lines) {
    int end = 0;
    return lines.map((line) {
      final start = end;
      end += content(line.text).length;
      return (start, end);
    }).toList();
  }

  static int corresponding(
    List<Sentence> source,
    int index,
    List<Sentence> target,
  ) {
    final start = spans(source)[index.clamp(0, source.length - 1)].$1;
    final i = spans(target).indexWhere((s) => s.$2 > start);
    return i < 0 ? target.length - 1 : i;
  }

  static List<Sentence> decode(
    List data,
    List<Sentence> original,
    int? duration,
  ) {
    if (data.isEmpty) throw const FormatException('字幕不能为空');
    final result = <Sentence>[];
    for (final v in data) {
      final line = Sentence(
        audioFileId: original.first.audioFileId,
        index: result.length,
        startTimeMs: v['start'],
        endTimeMs: v['end'],
        text: v['text'],
      );
      if (line.startTimeMs < 0 ||
          line.startTimeMs >= line.endTimeMs ||
          (duration != null && duration > 0 && line.endTimeMs > duration) ||
          (result.isNotEmpty && line.startTimeMs < result.last.startTimeMs) ||
          line.text.trim().isEmpty) {
        throw const FormatException('校准字幕无效');
      }
      result.add(line);
    }
    if (content(result.map((s) => s.text).join()) !=
        content(original.map((s) => s.text).join())) {
      throw const FormatException('校准内容与教材不符');
    }
    return result;
  }

  static List<Map<String, Object>> encode(List<Sentence> lines) => [
    for (final line in lines)
      {'start': line.startTimeMs, 'end': line.endTimeMs, 'text': line.text},
  ];

  int _bound(int t) =>
      duration != null && duration! > 0 ? t.clamp(0, duration!) : max(0, t);

  Timeline shift(int ms) {
    (int, int) move(int start, int end) {
      final a = _bound(start + ms), b = _bound(end + ms);
      if (a >= b) throw const FormatException('偏移会使字幕或时间轴片段超出音频');
      return (a, b);
    }

    Cue shifted(Cue cue) {
      final (a, b) = move(cue.start, cue.end);
      return Cue(a, b, cue.text);
    }

    return Timeline(
      lines.map((line) {
        final (a, b) = move(line.startTimeMs, line.endTimeMs);
        return line.copyWith(startTimeMs: a, endTimeMs: b);
      }).toList(),
      words.map(shifted).toList(),
      phrases.map(shifted).toList(),
      duration,
    );
  }

  Timeline adjust(int i, int start, int end) {
    if (start < 0 || start >= end || end != _bound(end)) {
      throw const FormatException('起止时间超出音频或顺序错误');
    }
    if (i > 0 && start < min(lines[i - 1].endTimeMs, lines[i].startTimeMs)) {
      throw const FormatException('与上一句重叠');
    }
    if (i + 1 < lines.length &&
        end > max(lines[i + 1].startTimeMs, lines[i].endTimeMs)) {
      throw const FormatException('与下一句重叠');
    }
    final next = lines.toList();
    next[i] = lines[i].copyWith(startTimeMs: start, endTimeMs: end);
    return Timeline(next, words, phrases, duration);
  }

  Timeline split(int i, int charOffset, int time) {
    final line = lines[i];
    if (time <= line.startTimeMs ||
        time >= line.endTimeMs ||
        charOffset <= 0 ||
        charOffset >= line.text.length ||
        (i + 1 < lines.length && time > lines[i + 1].startTimeMs)) {
      throw const FormatException('请在句内选择分割位置');
    }
    final left = line.text.substring(0, charOffset).trim(),
        right = line.text.substring(charOffset).trim();
    if (left.isEmpty || right.isEmpty) {
      throw const FormatException('拆分后两句都要有文字');
    }
    final next = lines.toList()
      ..replaceRange(i, i + 1, [
        line.copyWith(text: left, endTimeMs: time),
        line.copyWith(text: right, startTimeMs: time),
      ]);
    return Timeline(next, words, phrases, duration);
  }

  Timeline merge(int i) {
    if (i + 1 >= lines.length) throw const FormatException('没有下一句');
    final a = lines[i], b = lines[i + 1];
    final next = lines.toList()
      ..replaceRange(i, i + 2, [
        a.copyWith(
          text: '${a.text.trimRight()} ${b.text.trimLeft()}',
          endTimeMs: max(a.endTimeMs, b.endTimeMs),
        ),
      ]);
    return Timeline(next, words, phrases, duration);
  }
}
