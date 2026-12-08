import 'package:flutter_test/flutter_test.dart';
import 'package:montage_maker/ui/glass.dart';
import 'package:flutter/material.dart';

void main() {
  testWidgets('GlassButton renders its label and fires', (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: GlassButton(label: 'Export', onPressed: () => taps++)),
    ));
    expect(find.text('Export'), findsOneWidget);
    await tester.tap(find.text('Export'));
    expect(taps, 1);
  });
}
