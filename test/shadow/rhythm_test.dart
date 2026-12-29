import 'package:flutter_test/flutter_test.dart';
import 'package:srt_player/features/shadow/compare.dart';

void main() {
  test('quiet input has no measured speech', () {
    expect(rhythm([0, .001, .008]), null);
  });
  test('only counts internal gaps of at least 400 ms', () {
    expect(rhythm([0, .5, 0, 0, .6, 0, 0, 0, 0, .8, 0, 0, 0, 0]), (
      start: 100,
      stop: 1000,
      pauses: 1,
    ));
  });
}
