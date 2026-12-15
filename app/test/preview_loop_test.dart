import 'package:flutter_test/flutter_test.dart';
import 'package:montage_maker/ui/widgets/preview.dart';

void main() {
  test('inside the clip range needs no seek', () {
    expect(previewLoopTarget(5, 4, 10), isNull);
    expect(previewLoopTarget(10, 4, 10), isNull);
  });

  test('past the out point loops back to the in point', () {
    expect(previewLoopTarget(10.05, 4, 10), 4);
  });

  test('before a trimmed in point jumps forward to it', () {
    expect(previewLoopTarget(1, 4, 10), 4);
  });

  test('a seek landing slightly early is tolerated', () {
    expect(previewLoopTarget(3.9, 4, 10), isNull);
  });
}
