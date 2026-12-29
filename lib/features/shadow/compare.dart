import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:permission_handler/permission_handler.dart';

// Only estimate the envelope. Peaks are not evidence of pronunciation quality.
({int start, int stop, int pauses})? rhythm(List<double> levels) {
  if (levels.isEmpty) return null;
  final threshold = max(.025, levels.reduce(max) * .12);
  final first = levels.indexWhere((v) => v >= threshold);
  if (first < 0) return null;
  final last = levels.lastIndexWhere((v) => v >= threshold);
  int quiet = 0, breaks = 0;
  for (int i = first; i <= last; i++) {
    if (levels[i] < threshold) {
      if (++quiet == 4) breaks++;
    } else {
      quiet = 0;
    }
  }
  return (start: first * 100, stop: (last + 1) * 100, pauses: breaks);
}

class Compare extends StatefulWidget {
  final String path, text;
  final int start, end;
  final double speed;
  const Compare(
    this.path,
    this.text,
    this.start,
    this.end,
    this.speed, {
    super.key,
  });
  @override
  State<Compare> createState() => _CompareState();
}

class _CompareState extends State<Compare> with WidgetsBindingObserver {
  static const voice = MethodChannel('srt_player/voice');
  final source = AudioPlayer(), take = AudioPlayer();
  final levels = <double>[];
  final marks = <String>{};
  File? temp;
  Timer? timer;
  bool busy = false, recording = false, ready = false;
  int epoch = 0, shift = 0;
  double original = 1, mine = 1;
  String? error;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    perform(() async {
      await source.setFilePath(widget.path);
      await source.setClip(
        start: Duration(milliseconds: widget.start),
        end: Duration(milliseconds: widget.end),
      );
      await source.setSpeed(widget.speed);
      ready = true;
    });
  }

  Future<void> perform(Future<void> Function() f) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await f();
    } catch (e) {
      error = '操作失败 $e';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> clear() async {
    final f = temp;
    temp = null;
    if (f != null && await f.exists()) await f.delete();
  }

  Future<void> record() async {
    final id = ++epoch;
    final allowed = Platform.isAndroid
        ? await Permission.microphone.request().isGranted
        : await voice.invokeMethod<bool>('permission') == true;
    if (!allowed) {
      error = '请在系统设置中允许使用麦克风';
      return;
    }
    if (!mounted ||
        epoch != id ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    await take.stop();
    await clear();
    levels.clear();
    marks.clear();
    await source.seek(Duration.zero);
    if (!mounted ||
        id != epoch ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final path = await voice.invokeMethod<String>('start');
    if (path == null) return;
    temp = File(path);
    if (!mounted ||
        epoch != id ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      await voice.invokeMethod('stop');
      await clear();
      return;
    }
    setState(() => recording = true);
    timer = Timer.periodic(const Duration(milliseconds: 100), (tick) async {
      try {
        final level = await voice.invokeMethod<double>('level');
        if (recording && mounted && epoch == id) {
          setState(() => levels.add(level ?? 0));
        }
      } on PlatformException {
        if (epoch == id) await stop();
      }
    });
    try {
      await source.play();
      if (epoch == id) {
        await Future<void>.delayed(const Duration(milliseconds: 900));
      }
    } finally {
      if (epoch == id) await stop();
    }
  }

  Future<void> stop() async {
    epoch++;
    timer?.cancel();
    final wasRecording = recording;
    recording = false;
    if (wasRecording) {
      try {
        await voice.invokeMethod('stop');
      } on PlatformException {
        await clear();
      }
    }
    await Future.wait([source.pause(), take.pause()]);
    if (mounted) setState(() {});
  }

  Future<void> play(String mode) async {
    final id = ++epoch;
    await source.seek(Duration.zero);
    if (mode != '原音') await take.setFilePath(temp!.path);
    Future<void> start(AudioPlayer player, int delay) async {
      if (delay > 0) await Future<void>.delayed(Duration(milliseconds: delay));
      if (id == epoch &&
          mounted &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        await player.play();
      }
    }

    try {
      if (mode == '合听') {
        await Future.wait([
          start(source, max(0, -shift)),
          start(take, max(0, shift)),
        ]);
      } else {
        if (mode != '我的录音') await start(source, 0);
        if (mode != '原音') await start(take, 0);
      }
    } finally {
      // just_audio keeps playing=true at EOF. A subsequent seek would restart
      // the original even when the user only asked to hear their recording.
      if (mounted && id == epoch) await stop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed &&
        (recording || source.playing || take.playing)) {
      unawaited(stop());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    epoch++;
    timer?.cancel();
    if (recording) unawaited(voice.invokeMethod<void>('stop'));
    unawaited(source.dispose());
    unawaited(take.dispose().whenComplete(clear));
    super.dispose();
  }

  Widget slider(
    String label,
    double value,
    ValueChanged<double> change, {
    double low = 0,
    double high = 1,
  }) => Row(
    children: [
      Text(label),
      Expanded(
        child: Slider(value: value, min: low, max: high, onChanged: change),
      ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final result = rhythm(levels);
    final valid = temp != null && !recording;
    return Scaffold(
      appBar: AppBar(title: const Text('录音对比')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(widget.text, style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 16),
            const Text('建议戴耳机。点击开始后会播放原音并录制麦克风，结束后留 0.9 秒收尾。未导出的录音在重录或离开时删除。'),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            const SizedBox(height: 14),
            if (recording)
              const Text('● 正在录音', style: TextStyle(color: Colors.red)),
            if (levels.isNotEmpty)
              SizedBox(
                height: 70,
                child: CustomPaint(
                  painter: _Meter(
                    List.of(levels),
                    Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
            if (valid)
              Text(
                result == null
                    ? '没有检测到明显声音'
                    : '估计出声 ${result.start} ms · 首尾跨度 ${result.stop - result.start} ms · 中间低音量停顿 ${result.pauses} 次\n原音时长 ${((widget.end - widget.start) / widget.speed).round()} ms',
              ),
            if (busy)
              FilledButton(
                onPressed: recording || valid || ready ? stop : null,
                child: const Text('停止'),
              )
            else
              FilledButton.icon(
                onPressed: ready ? () => perform(record) : null,
                icon: const Icon(Icons.mic),
                label: Text(valid ? '重新录制' : '开始跟读录音'),
              ),
            Wrap(
              spacing: 8,
              children: [
                for (final mode in ['原音', '我的录音', '交替', '合听'])
                  OutlinedButton(
                    onPressed: !busy && ready && (valid || mode == '原音')
                        ? () => perform(() => play(mode))
                        : null,
                    child: Text(mode),
                  ),
              ],
            ),
            slider('原音音量', original, (v) {
              source.setVolume(v);
              setState(() => original = v);
            }),
            if (valid) ...[
              slider('录音音量', mine, (v) {
                take.setVolume(v);
                setState(() => mine = v);
              }),
              slider(
                '录音偏移 $shift ms',
                shift.toDouble(),
                (v) => setState(() => shift = v.round()),
                low: -1000,
                high: 1000,
              ),
              OutlinedButton(
                onPressed: busy
                    ? null
                    : () => perform(() async {
                        await FilePicker.platform.saveFile(
                          fileName:
                              'shadow-${DateTime.now().millisecondsSinceEpoch}.m4a',
                          bytes: await temp!.readAsBytes(),
                        );
                      }),
                child: const Text('导出录音'),
              ),
              const Text('回听自评 · 勾选已经做到的项目'),
              for (final item in ['句尾音完整', '重音位置一致', '连读与停顿自然', '语调起伏接近'])
                CheckboxListTile(
                  title: Text(item),
                  value: marks.contains(item),
                  onChanged: (v) => setState(() {
                    if (v == true) {
                      marks.add(item);
                    } else {
                      marks.remove(item);
                    }
                  }),
                ),
              Text('自评完成 ${marks.length} / 4'),
            ],
          ],
        ),
      ),
    );
  }
}

class _Meter extends CustomPainter {
  final List<double> samples;
  final Color color;
  _Meter(this.samples, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    final brush = Paint()
      ..color = color
      ..strokeWidth = 2;
    for (final (i, v) in samples.indexed) {
      final x = (i + .5) * size.width / samples.length;
      final h = sqrt(v.clamp(0, 1)) * size.height / 2;
      canvas.drawLine(
        Offset(x, size.height / 2 - h),
        Offset(x, size.height / 2 + h),
        brush,
      );
    }
  }

  @override
  bool shouldRepaint(_Meter old) =>
      old.samples.length != samples.length || old.color != color;
}
