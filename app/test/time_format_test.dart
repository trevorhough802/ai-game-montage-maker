import 'package:flutter_test/flutter_test.dart';
import 'package:montage_maker/ui/time_format.dart';

void main() {
  test('rounds before splitting minutes and seconds', () {
    expect(formatClock(59.7), '1:00');
    expect(formatClock(59.97, decimals: 1, padMinutes: true), '01:00.0');
    expect(formatClock(119.95, decimals: 1), '2:00.0');
  });

  test('pads seconds and minutes', () {
    expect(formatClock(5), '0:05');
    expect(formatClock(65.4, decimals: 1, padMinutes: true), '01:05.4');
    expect(formatClock(3725), '62:05');
  });

  test('treats invalid times as zero', () {
    expect(formatClock(-3), '0:00');
    expect(formatClock(double.nan, decimals: 1, padMinutes: true), '00:00.0');
    expect(formatClock(double.infinity), '0:00');
  });
}
