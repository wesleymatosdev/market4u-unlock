import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String kDefaultDeviceName = 'market4u';
const String kDefaultPayload = '30000';

/// Brand palette — wmatos.dev (site css `:root`, approved values only).
const Color kBrandBg0 = Color(0xFF000000);
const Color kBrandBg1 = Color(0xFF181818);
const Color kBrandBg4 = Color(0xFF313131);
const Color kBrandTextBody = Color(0xB8FFFFFF); // rgba(255,255,255,0.72)
const Color kBrandTextMute = Color(0x7AFFFFFF); // rgba(255,255,255,0.48)

/// Normalizes a flutter_blue_plus UUID to its short form for 16-bit UUID
/// matching: "ffe0" and "0000ffe0-0000-1000-8000-00805f9b34fb" both -> "FFE0".
String shortUuid(Guid u) =>
    u.str.toUpperCase().split('-').first.replaceAll('0000', '');

enum UnlockPhase { idle, scanning, connecting, writing, success, failure }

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
        colorScheme: const ColorScheme.dark(
          primary: Colors.white,
          onPrimary: kBrandBg0,
          surface: kBrandBg1,
          onSurface: Colors.white,
        ),
        scaffoldBackgroundColor: kBrandBg0,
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

      _setPhase(UnlockPhase.success, 'Door open');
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
    final accent = switch (_phase) {
      UnlockPhase.success => Colors.green,
      UnlockPhase.failure => Colors.redAccent,
      UnlockPhase.scanning ||
      UnlockPhase.connecting ||
      UnlockPhase.writing => kBrandBg4,
      _ => Colors.white,
    };
    final onAccent = _phase == UnlockPhase.idle ? Colors.black : Colors.white;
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
                  child: Material(
                    color: accent,
                    borderRadius: shape,
                    child: InkWell(
                      borderRadius: shape,
                      onTap: _busy ? null : _unlock,
                      child: Center(
                        child:
                            _busy
                                ? const SizedBox(
                                  width: 32,
                                  height: 32,
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                    strokeWidth: 3,
                                  ),
                                )
                                : Text(
                                  _phase == UnlockPhase.success
                                      ? 'OPEN ✓'
                                      : 'UNLOCK',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: onAccent,
                                    fontSize: side * 0.16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _status.isEmpty ? 'Tap to open the door' : _status,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: kBrandTextBody),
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
                    color: kBrandTextMute,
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
