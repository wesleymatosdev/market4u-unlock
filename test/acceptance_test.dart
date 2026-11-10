// ATDD acceptance tests for the M4U Unlock Wear OS app.
//
// RED on the buggy baseline (content column top-left, substring UUID
// matching, no shape override), GREEN after the fix.
//
// Acceptance criteria:
// A1. On a 480x480 squircle screen with shape=square, the UNLOCK button is
//     horizontally centered and ~88% of the screen width.
// A2. On a 454x454 round screen (auto shape, platform reports round), the
//     UNLOCK button is horizontally centered and ~62% of the width.
// A3. shortUuid normalizes both flutter_blue_plus UUID forms to 'FFE0':
//     short "ffe0" and full 128-bit "0000ffe0-0000-1000-8000-00805f9b34fb".

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market4u_unlock/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _shapeChannel = MethodChannel('dev.mat.market4u_unlock/shape');

Future<void> _pumpApp(
  WidgetTester tester, {
  required Size screen,
  String shape = 'auto',
  bool platformReportsRound = false,
}) async {
  SharedPreferences.setMockInitialValues({'shape': shape});
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_shapeChannel, (call) async {
    if (call.method == 'isRound') return platformReportsRound;
    return null;
  });
  tester.view.physicalSize = screen;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _shapeChannel,
      null,
    );
  });

  await tester.pumpWidget(const M4UApp());
  await tester.pumpAndSettle();
}

Rect _buttonBox(WidgetTester tester) {
  final box = tester.renderObject<RenderBox>(
    find.byKey(const Key('unlockButtonBox')),
  );
  return box.localToGlobal(Offset.zero) & box.size;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'A1: squircle 480x480, shape=square — button centered, 88% width',
    (tester) async {
      await _pumpApp(tester, screen: const Size(480, 480), shape: 'square');

      final box = _buttonBox(tester);
      final center = box.center;
      final expectedSide = 480 * 0.88;

      expect(
        center.dx,
        closeTo(240, 3),
        reason:
            'button must be horizontally centered on the screen, '
            'got center.dx=${center.dx} (the whole content column was '
            'sitting top-left before the StackFit fix)',
      );
      expect(box.left, closeTo((480 - expectedSide) / 2, 4));
      expect(
        box.width,
        closeTo(expectedSide, 4),
        reason: 'squircle layout must fill ~88% of the screen width, '
            'got ${box.width}',
      );
    },
  );

  testWidgets(
    'A2: round 454x454, auto shape, platform reports round — centered, 62%',
    (tester) async {
      await _pumpApp(
        tester,
        screen: const Size(454, 454),
        shape: 'auto',
        platformReportsRound: true,
      );

      final box = _buttonBox(tester);
      final expectedSide = 454 * 0.62;

      expect(box.center.dx, closeTo(227, 3));
      expect(box.left, closeTo((454 - expectedSide) / 2, 4));
      expect(box.width, closeTo(expectedSide, 4));
    },
  );

  testWidgets(
    'A3: shape=round override forces the round layout on a square screen',
    (tester) async {
      await _pumpApp(
        tester,
        screen: const Size(480, 480),
        shape: 'round',
        // platform lies (reports square) — the override must win
        platformReportsRound: false,
      );

      final box = _buttonBox(tester);
      expect(box.width, closeTo(480 * 0.62, 4));
    },
  );

  test('A4: shortUuid normalizes short and long UUID forms', () {
    expect(shortUuid(Guid('ffe0')), 'FFE0');
    expect(
      shortUuid(Guid('0000ffe0-0000-1000-8000-00805f9b34fb')),
      'FFE0',
      reason:
          'flutter_blue_plus 2.x returns 16-bit UUIDs already shortened, '
          'but 128-bit forms must still map to the same short key',
    );
    expect(
      shortUuid(Guid('0000ffe1-0000-1000-8000-00805f9b34fb')),
      'FFE1',
    );
  });
}
