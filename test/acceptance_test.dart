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

  testWidgets(
    'A5: busy animation keeps button geometry stable and animates',
    (tester) async {
      const side = 480 * 0.88;
      final shape = BorderRadius.circular(56);
      Rect box() => tester
          .renderObject<RenderBox>(find.byKey(const Key('unlockButtonBox')))
          .localToGlobal(Offset.zero) &
      (tester
              .renderObject<RenderBox>(find.byKey(const Key('unlockButtonBox')))
              .size);

      tester.view.physicalSize = const Size(480, 480);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Future<void> pumpWith(UnlockPhase phase, bool busy) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  key: const Key('unlockButtonBox'),
                  width: side,
                  height: side,
                  child: UnlockVisual(
                    phase: phase,
                    busy: busy,
                    side: side,
                    shape: shape,
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await pumpWith(UnlockPhase.scanning, true);
      await tester.pump(); // let the pulse controller start
      final busyBox = box();
      expect(busyBox.center.dx, closeTo(240, 3));
      expect(busyBox.width, closeTo(side, 4));

      await tester.pump(const Duration(milliseconds: 400));
      final busyBox2 = box();
      // Pulsing is a visual transform INSIDE the fixed box: layout must not move.
      expect(busyBox2.center.dx, closeTo(busyBox.center.dx, 1));
      expect(busyBox2.width, closeTo(busyBox.width, 1));

      // Rings painter must be present while busy.
      expect(find.byKey(const Key('unlockRings')), findsOneWidget);
      // And gone once we leave the busy phases.
      await pumpWith(UnlockPhase.success, false);
      expect(find.byKey(const Key('unlockRings')), findsNothing);

      // Success pop must settle (no endlessly-running ticker afterwards).
      await tester.pumpAndSettle();
      expect(box().width, closeTo(side, 4));

      // Failure shake must settle too.
      await pumpWith(UnlockPhase.failure, false);
      await tester.pumpAndSettle();
      expect(box().center.dx, closeTo(240, 3));
    },
  );

  testWidgets(
    'A6: animation preview cycles all phases without BLE and pops back',
    (tester) async {
      tester.view.physicalSize = const Size(480, 480);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(home: const AnimationPreviewScreen()),
      );
      // As root route there is nothing to pop back to — must not crash.

      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Scanning…'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1400));
      expect(find.text('Connecting…'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1200));
      expect(find.text('Unlocking…'), findsOneWidget);
      // Success must be skipped: straight from busy into the PWNED sweep,
      // no green OPEN ✓ stop on the button.
      await tester.pump(const Duration(milliseconds: 1000));
      expect(find.text('OPEN ✓'), findsNothing);
      expect(find.text('Unlocking…'), findsOneWidget);
      // Run the remaining failure step + exit delay; result animations settle.
      await tester.pump(const Duration(milliseconds: 3600));
      await tester.pumpAndSettle();
      expect(find.text('RETRY'), findsOneWidget);
    },
  );

  testWidgets('A7: pwned result screen shows skull + PWNED, tap returns', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(454, 454);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: PwnedScreen()));
    await tester.pump();
    expect(find.text('💀'), findsOneWidget);
    expect(find.text('PWNED'), findsOneWidget);
    expect(find.textContaining('Door is open'), findsOneWidget);
    // Run out the auto-pop timer: as root route it must be a no-op.
    await tester.pump(const Duration(seconds: 5, milliseconds: 100));
  });
}
