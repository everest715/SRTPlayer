import 'package:srt_player/features/player/presentation/speed_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:srt_player/features/shadow/studio.dart';
import 'package:srt_player/features/shadow/journal.dart';
import 'package:srt_player/features/shadow/plan.dart';
import 'package:srt_player/features/shadow/training.dart';
import 'package:srt_player/models/audio_file.dart';
import 'package:srt_player/models/sentence.dart';
import 'training_test.dart' show Engine;

void main() {
  final lines = [
    Sentence(
      audioFileId: 1,
      index: 1,
      startTimeMs: 0,
      endTimeMs: 1000,
      text: 'Hello world',
    ),
  ];
  testWidgets('narrow screen supports plan choice and custom rounds', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final book = Lesson(
      AudioFile(
        id: 1,
        fileName: 'Lesson',
        audioUri: 'file',
        createdAt: DateTime.now(),
      ),
      lines,
      await SharedPreferences.getInstance(),
    );
    await tester.binding.setSurfaceSize(const Size(320, 660));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: Studio(book, 0)));
    await tester.tap(find.text('预览'));
    await tester.pumpAndSettle();
    expect(find.textContaining('预计 '), findsOneWidget);
    expect(book.saved, isNull);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('脱稿挑战'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('第 2 遍'),
      140,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('第 2 遍'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('再加一遍'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('再加一遍'));
    await tester.pumpAndSettle();
    expect(find.text('第 3 遍'), findsOneWidget);
  });
  testWidgets(
    'hidden prompt only reveals on hold; shows summary after completion',
    (tester) async {
      final engine = Engine(),
          plan = Plan(
            '脱稿',
            [const Round(Practice.shadow, 1, Prompt.hidden)],
            ready: 0,
            tail: 0,
          );
      final task = Training(
        engine,
        lines,
        plan,
        schedule(lines, plan),
        {},
        Progress(),
        () {},
      );
      await tester.pumpWidget(MaterialApp(home: PracticeView(task, [])));
      await tester.pump();
      expect(find.text('Hello world'), findsNothing);
      final finger = await tester.startGesture(
        tester.getCenter(find.text('按住看原文')),
      );
      await tester.pump();
      expect(find.text('Hello world'), findsOneWidget);
      await finger.up();
      await tester.pump();
      expect(find.text('Hello world'), findsNothing);
      engine.end.add(null);
      await tester.pumpAndSettle();
      expect(find.text('训练小结'), findsOneWidget);
      expect(task.p.hidden, isEmpty);
      expect(task.record(0).hidden, 0);
      await tester.pumpWidget(const SizedBox());
      await task.close();
      task.dispose();
    },
  );
  testWidgets('all speed choices remain accessible in a short bottom sheet', (
    tester,
  ) async {
    double? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 160,
            child: SpeedBottomSheet(
              currentSpeed: 1,
              onSpeedSelected: (speed) => picked = speed,
            ),
          ),
        ),
      ),
    );
    final target = find.text('2.0x');
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    expect(picked, 2);
  });
  testWidgets('speed and infinite practice controls work on narrow screens', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 580));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final engine = Engine(), plan = Plan.presets()[1]..ready = 0;
    final task = Training(
      engine,
      lines,
      plan,
      schedule(lines, plan),
      {},
      Progress(),
      () {},
    );
    await tester.pumpWidget(MaterialApp(home: PracticeView(task, [])));
    await tester.pump();
    await tester.tap(find.byTooltip('加速'));
    await tester.pumpAndSettle();
    expect(task.speed, .85);
    await tester.tap(find.byTooltip('无限跟读本句'));
    await tester.pumpAndSettle();
    expect(task.looping, isTrue);
    await tester.tap(find.byTooltip('退出无限跟读，继续原进度'));
    await tester.pumpAndSettle();
    expect(task.looping, isFalse);
    await tester.pumpWidget(const SizedBox());
    await task.close();
    task.dispose();
  });
}
