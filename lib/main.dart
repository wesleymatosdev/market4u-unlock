import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_motion_kit/flutter_motion_kit.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String kDefaultDeviceName = 'market4u';
const String kDefaultPayload = '30000';

/// Normalizes a flutter_blue_plus UUID to its short form for 16-bit UUID
/// matching: "ffe0" and "0000ffe0-0000-1000-8000-00805f9b34fb" both -> "FFE0".
String shortUuid(Guid u) =>
    u.str.toUpperCase().split('-').first.replaceAll('0000', '');

enum UnlockPhase { idle, scanning, connecting, writing, success, failure }

bool isBusyPhase(UnlockPhase p) =>
    p == UnlockPhase.scanning ||
    p == UnlockPhase.connecting ||
    p == UnlockPhase.writing;

String phaseLabel(UnlockPhase p) => switch (p) {
  UnlockPhase.scanning => 'Scanning…',
  UnlockPhase.connecting => 'Connecting…',
  UnlockPhase.writing => 'Unlocking…',
  UnlockPhase.success => 'OPEN ✓',
  UnlockPhase.failure => 'RETRY',
  _ => 'UNLOCK',
};

IconData _phaseIcon(UnlockPhase p) => switch (p) {
  UnlockPhase.scanning => Icons.bluetooth_searching,
  UnlockPhase.connecting => Icons.link,
  UnlockPhase.writing => Icons.lock_open,
  UnlockPhase.success => Icons.check_circle_outline,
  UnlockPhase.failure => Icons.error_outline,
  _ => Icons.lock_outline,
};

void main() {
  runApp(const M4UApp());
}

class M4UApp extends StatelessWidget {
  const M4UApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'M4U Unlock',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.deepPurple,
          brightness: Brightness.dark,
        ),
      ),
      home: const UnlockScreen(),
    );
  }
}

class UnlockScreen extends StatefulWidget {
  const UnlockScreen({super.key});

  @override
  State<UnlockScreen> createState() => _UnlockScreenState();
}

class _UnlockScreenState extends State<UnlockScreen> {
  UnlockPhase _phase = UnlockPhase.idle;
  String _status = '';
  String _deviceName = kDefaultDeviceName;
  String _payload = kDefaultPayload;
  StreamSubscription<List<ScanResult>>? _scanSub;
  Timer? _scanTimeout;
  bool _busy = false;
  bool _isRound = false;

  @override
  void initState() {
    super.initState();
    _loadPrefs();
    _loadShape();
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _scanTimeout?.cancel();
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      final name = prefs.getString('deviceName');
      final code = prefs.getString('payload');
      if (name != null && name.isNotEmpty) _deviceName = name;
      if (code != null && code.isNotEmpty) _payload = code;
    });
  }

  Future<bool> _ensurePermissions() async {
    final statuses = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
    ].request();
    final ok =
        statuses[Permission.bluetoothScan]?.isGranted == true &&
        statuses[Permission.bluetoothConnect]?.isGranted == true;
    if (!ok) {
      _setPhase(UnlockPhase.failure, 'Bluetooth permission denied');
    }
    return ok;
  }

  Future<bool> _ensureAdapterOn() async {
    if (await FlutterBluePlus.isSupported != true) {
      _setPhase(UnlockPhase.failure, 'Bluetooth not supported');
      return false;
    }
    final state = await FlutterBluePlus.adapterState.first;
    if (state == BluetoothAdapterState.on) return true;
    await FlutterBluePlus.turnOn().timeout(
      const Duration(seconds: 5),
      onTimeout: () => false,
    );
    final now = await FlutterBluePlus.adapterState
        .where((s) => s == BluetoothAdapterState.on)
        .first
        .timeout(
          const Duration(seconds: 5),
          onTimeout: () => BluetoothAdapterState.unknown,
        );
    if (now != BluetoothAdapterState.on) {
      _setPhase(UnlockPhase.failure, 'Bluetooth is off');
      return false;
    }
    return true;
  }

  Future<void> _loadShape() async {
    final prefs = await SharedPreferences.getInstance();
    final override = prefs.getString('shape');
    if (override == 'round') {
      if (mounted) setState(() => _isRound = true);
      return;
    }
    if (override == 'square') {
      if (mounted) setState(() => _isRound = false);
      return;
    }
    try {
      final round = await const MethodChannel(
        'dev.mat.market4u_unlock/shape',
      ).invokeMethod<bool>('isRound');
      if (mounted && round != null) setState(() => _isRound = round);
    } catch (_) {
      // keep squircle layout as the safe default
    }
  }

  bool _matches(BluetoothDevice d) {
    final pattern = _deviceName.toLowerCase().trim();
    final name = (d.platformName.isNotEmpty
            ? d.platformName
            : d.advName.isNotEmpty
            ? d.advName
            : '')
        .toLowerCase();
    return name.contains(pattern);
  }

  Future<void> _unlock() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (!await _ensurePermissions()) return;
      if (!await _ensureAdapterOn()) return;

      _setPhase(UnlockPhase.scanning, 'Looking for $_deviceName…');
      BluetoothDevice? found;

      final completer = Completer<BluetoothDevice?>();
      _scanSub = FlutterBluePlus.scanResults.listen((results) {
        for (final r in results) {
          if (_matches(r.device)) {
            if (!completer.isCompleted) completer.complete(r.device);
            break;
          }
        }
      });
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));
      _scanTimeout = Timer(const Duration(seconds: 8), () {
        if (!completer.isCompleted) completer.complete(null);
      });
      found = await completer.future;
      _scanSub?.cancel();
      _scanTimeout?.cancel();
      await FlutterBluePlus.stopScan();

      if (found == null) {
        _setPhase(UnlockPhase.failure, 'No "$_deviceName" device found');
        return;
      }

      _setPhase(UnlockPhase.connecting, 'Connecting…');
      await found.connect(license: License.nonprofit, timeout: const Duration(seconds: 6));
      await found.discoverServices(timeout: 6);

      BluetoothCharacteristic? target;
      for (final svc in found.servicesList) {
        if (shortUuid(svc.uuid) != 'FFE0') continue;
        for (final chr in svc.characteristics) {
          if (shortUuid(chr.uuid) == 'FFE1') {
            target = chr;
            break;
          }
        }
        if (target != null) break;
      }
      if (target == null) {
        _setPhase(UnlockPhase.failure, 'Door service not found (FFE0/FFE1)');
        await found.disconnect();
        return;
      }

      _setPhase(UnlockPhase.writing, 'Unlocking…');
      final bytes = _payload.codeUnits;
      await target.write(bytes, timeout: 5);

      await Future.delayed(const Duration(milliseconds: 300));
      await found.disconnect();

      // Straight from the yellow busy state into the liquid sweep — no
      // green OPEN stop on this screen; back to idle when PWNED dismisses.
      if (mounted) {
        await Navigator.of(context).push(
          MotionTransition.liquidSwipe(page: const PwnedScreen()),
        );
        if (mounted) {
          setState(() {
            _phase = UnlockPhase.idle;
            _status = '';
          });
        }
      }
    } catch (e) {
      _setPhase(UnlockPhase.failure, 'Failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _setPhase(UnlockPhase phase, String status) {
    if (!mounted) return;
    setState(() {
      _phase = phase;
      _status = status;
    });
  }

  Future<void> _openSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final shape = prefs.getString('shape') ?? 'auto';
    if (!mounted) return;
    final result = await Navigator.of(context).push<Map<String, String>>(
      MaterialPageRoute(
        builder:
            (_) => SettingsScreen(
              deviceName: _deviceName,
              payload: _payload,
              shape: shape,
            ),
      ),
    );
    if (result != null) {
      await prefs.setString('deviceName', result['deviceName']!);
      await prefs.setString('payload', result['payload']!);
      await prefs.setString('shape', result['shape']!);
      _loadPrefs();
      _loadShape();
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final side = size.shortestSide * (_isRound ? 0.62 : 0.88);
    final shape = _isRound ? BorderRadius.circular(side) : BorderRadius.circular(56);

    return Scaffold(
      backgroundColor: Colors.black,
      body: Padding(
        padding: EdgeInsets.all(_isRound ? 14 : 8),
        child: Stack(
          alignment: Alignment.center,
          fit: StackFit.expand,
          children: [
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  key: const Key('unlockButtonBox'),
                  width: side,
                  height: side,
                  child: UnlockVisual(
                    phase: _phase,
                    busy: _busy,
                    side: side,
                    shape: shape,
                    onTap: _busy ? null : _unlock,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _status.isEmpty ? 'Tap to open the door' : _status,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: Colors.white70),
                ),
              ],
            ),
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: Center(
                child: IconButton(
                  icon: const Icon(
                    Icons.settings,
                    size: 20,
                    color: Colors.white38,
                  ),
                  onPressed: _openSettings,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Animated unlock button: breathing pulse + radar rings while busy,
/// spring pop on success, shake on failure. Self-contained so the settings
/// screen can replay the same visuals without BLE (AnimationPreviewScreen).
///
/// The outer SizedBox keeps a fixed size — pulse/shake transforms live
/// inside it so measured button geometry never changes (A1–A3 stay valid).
class UnlockVisual extends StatefulWidget {
  const UnlockVisual({
    super.key,
    required this.phase,
    required this.busy,
    required this.side,
    required this.shape,
    this.onTap,
  });

  final UnlockPhase phase;
  final bool busy;
  final double side;
  final BorderRadius shape;
  final VoidCallback? onTap;

  @override
  State<UnlockVisual> createState() => _UnlockVisualState();
}

class _UnlockVisualState extends State<UnlockVisual>
    with TickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );
  late final AnimationController _result = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
  );
  UnlockPhase _lastPhase = UnlockPhase.idle;

  bool get _pulsing =>
      widget.busy &&
      widget.phase != UnlockPhase.success &&
      widget.phase != UnlockPhase.failure;

  @override
  void initState() {
    super.initState();
    _lastPhase = widget.phase;
    _syncAnimations();
  }

  @override
  void didUpdateWidget(covariant UnlockVisual oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimations();
  }

  void _syncAnimations() {
    if (_pulsing) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true);
    } else if (_pulse.isAnimating) {
      // Ease the breathing scale back to rest instead of freezing mid-cycle.
      _pulse.animateTo(
        0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    }
    if (widget.phase != _lastPhase) {
      _lastPhase = widget.phase;
      if (widget.phase == UnlockPhase.success ||
          widget.phase == UnlockPhase.failure) {
        _result.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    _result.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_pulse, _result]),
      builder: (context, _) {
        double scale = 1.0;
        double shakeDx = 0;
        if (_pulsing) scale = 1.0 + 0.05 * Curves.easeInOut.transform(_pulse.value);
        if (!_result.isCompleted) {
          if (widget.phase == UnlockPhase.success) {
            scale *= 0.75 + 0.25 * Curves.elasticOut.transform(_result.value);
          } else if (widget.phase == UnlockPhase.failure) {
            final decay = 1 - _result.value;
            shakeDx = math.sin(_result.value * 3 * math.pi) * 8 * decay;
          }
        }
        Widget button = Material(
          color: _accent,
          borderRadius: widget.shape,
          child: InkWell(
            borderRadius: widget.shape,
            onTap: widget.busy ? null : widget.onTap,
            child: Center(child: _face()),
          ),
        );
        if (scale != 1.0) {
          button = Transform.scale(scale: scale, alignment: Alignment.center, child: button);
        }
        if (shakeDx != 0) {
          button = Transform.translate(offset: Offset(shakeDx, 0), child: button);
        }
        return Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            if (_pulsing)
              // Positioned.fill with negative insets escapes the tight box so
              // the radar rings can extend past the button edge (a plain
              // non-positioned child would be constraint-capped and painted
              // behind the opaque button).
              Positioned.fill(
                left: -widget.side * 0.45,
                top: -widget.side * 0.45,
                right: -widget.side * 0.45,
                bottom: -widget.side * 0.45,
                child: CustomPaint(
                  key: const Key('unlockRings'),
                  painter: _RingsPainter(t: _pulse.value, color: _accent),
                ),
              ),
            button,
          ],
        );
      },
    );
  }

  Color get _accent => switch (widget.phase) {
    UnlockPhase.success => Colors.green,
    UnlockPhase.failure => Colors.redAccent,
    UnlockPhase.scanning ||
    UnlockPhase.connecting ||
    UnlockPhase.writing => Colors.amber,
    _ => Colors.deepPurple,
  };

  Widget _face() {
    final side = widget.side;
    if (_pulsing) {
      return AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        child: Column(
          key: ValueKey('busy-${widget.phase.index}'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _phaseIcon(widget.phase),
              color: Colors.white,
              size: side * 0.20,
            ),
            SizedBox(height: side * 0.04),
            Text(
              phaseLabel(widget.phase),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white,
                fontSize: side * 0.11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      child: Text(
        phaseLabel(widget.phase),
        key: ValueKey('face-${widget.phase.index}'),
        textAlign: TextAlign.center,
        style: TextStyle(
          color: Colors.white,
          fontSize: side * 0.16,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

class _RingsPainter extends CustomPainter {
  const _RingsPainter({required this.t, required this.color});

  final double t; // 0..1 controller value
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final maxR = size.shortestSide / 2;
    final paint =
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5;
    for (var i = 0; i < 3; i++) {
      final p = (t + i / 3) % 1.0;
      final r = maxR * Curves.easeOutQuad.transform(p);
      paint.color = color.withValues(alpha: (1 - p) * 0.45);
      canvas.drawCircle(center, r, paint);
    }
  }

  @override
  bool shouldRepaint(_RingsPainter oldDelegate) =>
      oldDelegate.t != t || oldDelegate.color != color;
}

/// Plays the full unlock animation sequence (scanning → connecting →
/// writing → success → failure) without any BLE, so the animation can be
/// reviewed on an emulator or watch straight from Settings.
class AnimationPreviewScreen extends StatefulWidget {
  const AnimationPreviewScreen({super.key});

  @override
  State<AnimationPreviewScreen> createState() => _AnimationPreviewScreenState();
}

class _AnimationPreviewScreenState extends State<AnimationPreviewScreen> {
  static const _steps = [
    (UnlockPhase.scanning, Duration(milliseconds: 1400)),
    (UnlockPhase.connecting, Duration(milliseconds: 1200)),
    (UnlockPhase.writing, Duration(milliseconds: 1000)),
    (UnlockPhase.success, Duration(milliseconds: 1600)),
    (UnlockPhase.failure, Duration(milliseconds: 1600)),
  ];

  UnlockPhase _phase = UnlockPhase.idle;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _play();
  }

  Future<void> _play() async {
    await Future<void>.delayed(const Duration(milliseconds: 400));
    for (final (phase, duration) in _steps) {
      if (!mounted) return;
      if (phase == UnlockPhase.success) {
        // Sweep straight from the busy state into PWNED — no green OPEN
        // stop on the button, matching the real unlock flow.
        if (mounted && Navigator.of(context).canPop()) {
          await Navigator.of(context).push(
            MotionTransition.liquidSwipe(page: const PwnedScreen()),
          );
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 1600));
        }
        continue;
      }
      setState(() => _phase = phase);
      await Future<void>.delayed(duration);
    }
    if (!mounted) return;
    setState(() => _done = true);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final side = size.shortestSide * 0.62;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Animation preview', style: TextStyle(fontSize: 14)),
        backgroundColor: Colors.black,
      ),
      body: SafeArea(
        child: Center(
          // FittedBox: the button + status never overflow on small bodies.
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: side,
                  height: side,
                  child: UnlockVisual(
                    phase: _phase,
                    busy: !_done && isBusyPhase(_phase),
                    side: side,
                    shape: BorderRadius.circular(side),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _phase == UnlockPhase.idle
                      ? 'Playing…'
                      : '${phaseLabel(_phase)} (${isBusyPhase(_phase) ? "busy" : "result"})',
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: const TextStyle(fontSize: 11, color: Colors.white70),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Result screen shown via the liquid sweep after a successful unlock:
/// skull + PWNED. Taps back or auto-pops so the watch returns to idle.
class PwnedScreen extends StatefulWidget {
  const PwnedScreen({super.key});

  @override
  State<PwnedScreen> createState() => _PwnedScreenState();
}

class _PwnedScreenState extends State<PwnedScreen> {
  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(seconds: 5), () {
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final scale = size.shortestSide / 454;
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onTap: () => Navigator.of(context).maybePop(),
        behavior: HitTestBehavior.opaque,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('💀', style: TextStyle(fontSize: 72 * scale)),
              const SizedBox(height: 12),
              Text(
                'PWNED',
                style: TextStyle(
                  color: Colors.greenAccent,
                  fontSize: 32 * scale,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 4,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Door is open — tap to return',
                style: TextStyle(fontSize: 11, color: Colors.white70),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.deviceName,
    required this.payload,
    this.shape = 'auto',
  });

  final String deviceName;
  final String payload;
  final String shape;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _name;
  late final TextEditingController _payload;
  late String _shape;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.deviceName);
    _payload = TextEditingController(text: widget.payload);
    _shape = widget.shape;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Settings', style: TextStyle(fontSize: 14)),
        backgroundColor: Colors.black,
      ),
      body: ListView(
        padding: const EdgeInsets.all(10),
        children: [
          _field(_name, 'Device name', 'market4u'),
          _field(_payload, 'Door code', '30000'),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'auto', label: Text('Auto')),
              ButtonSegment(value: 'round', label: Text('Round')),
              ButtonSegment(value: 'square', label: Text('Square')),
            ],
            selected: {_shape},
            onSelectionChanged: (s) => setState(() => _shape = s.first),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AnimationPreviewScreen()),
            ),
            child: const Text('Preview unlock animation'),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () {
              Navigator.of(context).pop({
                'deviceName': _name.text.trim(),
                'payload': _payload.text.trim(),
                'shape': _shape,
              });
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Widget _field(TextEditingController c, String label, String hint) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: c,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        style: const TextStyle(fontSize: 13),
      ),
    );
  }
}
