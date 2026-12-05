// lib/features/pairing/screens/pairing_screen.dart
library;

/// First-run pairing screen (doc 06 §1).
/// Segmented control: Scan QR / Manual / On this network.
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:uuid/uuid.dart';
import '../../../core/connection/cert_pinning.dart';
import '../../../core/connection/host_registry.dart';
import '../../../design/components/kit.dart' show PiSwitch;
import '../../../design/components/status_dot.dart';
import '../../../design/theme.dart';
import '../../local/on_device_availability.dart';
import '../providers/pairing_providers.dart';
import '../providers/connection_providers.dart';

enum PairingTab { scan, manual, discover }

/// Parsed QR payload (doc 04 §5.2) — mirrors the bridge's parseQrPayload.
class QrPairingPayload {
  final String host;
  final int port;
  final bool tls;
  final String token;
  final String name;
  final String id;

  /// SHA-256 certificate pin (wss:// only, optional).
  final String? pin;
  const QrPairingPayload({
    required this.host,
    required this.port,
    required this.tls,
    required this.token,
    required this.name,
    required this.id,
    this.pin,
  });
  static QrPairingPayload? parse(String raw) {
    try {
      final obj = jsonDecode(raw);
      if (obj is! Map<String, dynamic>) return null;
      if (obj['v'] != 1 || obj['kind'] != 'acoder') return null;
      final host = obj['host'] as String? ?? '';
      final port = (obj['port'] as num?)?.toInt() ?? 0;
      final token = obj['token'] as String? ?? '';
      if (host.isEmpty || port <= 0 || token.length < 32) return null;
      return QrPairingPayload(
        host: host,
        port: port,
        tls: obj['tls'] as bool? ?? false,
        token: token,
        name: obj['name'] as String? ?? '',
        id: obj['id'] as String? ?? '',
        pin: obj['pin'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

class PairingScreen extends ConsumerStatefulWidget {
  const PairingScreen({super.key});
  @override
  ConsumerState<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends ConsumerState<PairingScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final MobileScannerController _camera = MobileScannerController();
  bool _handledLatest = true; // debounce duplicate detections
  String? _errorMessage;
  String? _lastInvalidQr;
  String _discoveryState = 'scanning'; // scanning | empty | error
  List<Map<String, String>> _discovered = const [];
  bool _manualConnecting = false;
  // Manual entry fields — token renders as groups of 8 (5×8 + 4 for 44 chars).
  final _hostController = TextEditingController();
  final _portController = TextEditingController(text: '8787');
  final _tokenControllers =
      List<TextEditingController>.generate(6, (_) => TextEditingController());
  // TLS is off by default so plaintext LAN pairing behaves as it always has.
  bool _manualTls = false;
  final _pinController = TextEditingController();
  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _camera.dispose();
    _hostController.dispose();
    _portController.dispose();
    _pinController.dispose();
    for (final c in _tokenControllers) {
      c.dispose();
    }
    _tabController.dispose();
    super.dispose();
  }

  /// Handle QR code detection (mobile_scanner 7.x API).
  Future<void> _onDetect(BarcodeCapture capture) async {
    if (!mounted || !_handledLatest) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null || raw.isEmpty) continue;
      final payload = QrPairingPayload.parse(raw);
      if (payload == null) {
        // Avoid spamming the same failed decode every frame; allow recovery
        // once a *different* code is presented.
        if (_lastInvalidQr != raw) {
          _lastInvalidQr = raw;
          if (mounted) {
            setState(() => _errorMessage =
                'Invalid QR code — not an A-Coder pairing code. Try again or use Manual.');
          }
        }
        continue;
      }
      _lastInvalidQr = null;
      _handledLatest = false;
      final confirmed = await _confirmPayload(payload);
      if (!mounted) {
        _handledLatest = true;
        return;
      }
      _handledLatest = true;
      if (confirmed) {
        await _saveAndEnter(payload.host, payload.port, payload.tls,
            payload.token, payload.name,
            pin: payload.pin, id: payload.id.isNotEmpty ? payload.id : null);
      }
      break;
    }
  }

  /// Persist the paired host (token → secure storage) and re-gate the app.
  Future<void> _saveAndEnter(
      String host, int port, bool tls, String token, String name,
      {String? id, String? pin}) async {
    final paired = PairedHost(
      id: id ??
          const Uuid()
              .v4(), // QR carries the machine id; manual entry generates one
      name: name.isEmpty ? '$host:$port' : name,
      host: host,
      port: port,
      tls: tls,
      certFingerprint: parseFingerprint(pin),
      lastConnected: DateTime.now(),
    );
    try {
      await ref.read(hostsProvider.notifier).addHost(paired, token);
      await ref.read(hostsProvider.notifier).setActive(paired.id);
      // Re-gate: activeHostProvider refreshes → app shows Home + connects.
      ref.invalidate(activeHostIdProvider);
      ref.invalidate(activeHostProvider);
      if (mounted) {
        Navigator.of(context)
            .pushReplacementNamed('/home', arguments: {'hostId': paired.id});
      }
    } catch (e) {
      if (mounted) setState(() => _errorMessage = 'Pairing failed: $e');
    }
  }

  /// Confirmation sheet before trusting the scanned token (doc 04 §5.2).

  Future<bool> _confirmPayload(QrPairingPayload payload) async {
    final result = await showModalBottomSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Pair with this machine?',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Text(
                payload.name.isEmpty
                    ? '${payload.host}:${payload.port}'
                    : '${payload.name} — ${payload.host}:${payload.port}',
                style: const TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 8),
              const Text(
                'Scanning = trust: the QR contains the pairing token. Only pair with machines you control.',
                style: TextStyle(fontSize: 11),
              ),
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Connect'),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ),
      ),
    );
    return result == true;
  }

  /// Validate manual entry fields and connect.
  Future<void> _handleManualConnect() async {
    final error = validateManualEntry(
      host: _hostController.text,
      portText: _portController.text,
      token: readManualToken(_tokenControllers),
      tls: _manualTls,
      pin: _pinController.text,
    );
    if (error != null) {
      if (mounted) setState(() => _errorMessage = error);
      return;
    }
    if (!mounted) return;
    setState(() {
      _errorMessage = null;
      _manualConnecting = true;
    });
    final host = _hostController.text.trim();
    final port = int.parse(_portController.text.trim());
    final token = normalizeToken(readManualToken(_tokenControllers));
    final pin = _pinController.text.trim();
    try {
      // Manual entry is a first-class pairing path: it must be able to express
      // everything the QR payload can, or a TLS-only bridge is unreachable
      // without a camera (THE-191).
      await _saveAndEnter(host, port, _manualTls, token, 'Manual — $host',
          pin: pin.isEmpty ? null : pin);
    } finally {
      if (mounted) setState(() => _manualConnecting = false);
    }
  }

  static String readManualToken(List<TextEditingController> controllers) =>
      controllers.map((c) => c.text).join();

  static String normalizeToken(String raw) =>
      raw.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');

  static String? validateManualEntry({
    required String host,
    required String portText,
    required String token,
    bool tls = false,
    String pin = '',
  }) {
    final h = host.trim();
    final p = int.tryParse(portText.trim());
    final t = normalizeToken(token);
    final pinText = pin.trim();
    if (h.isEmpty) return 'Enter a host (IP or hostname)';
    if (p == null || p <= 0 || p > 65535) return 'Enter a valid port (1–65535)';
    if (t.length < 32) return 'Enter the full pairing token (32+ characters)';
    // A pin only ever applies to a wss:// handshake. Reject rather than
    // silently drop it: a dropped pin looks like "wrong token" to the user.
    if (pinText.isNotEmpty && !tls) {
      return 'Turn on TLS to use a certificate pin';
    }
    if (pinText.isNotEmpty && parseFingerprint(pinText) == null) {
      return 'Enter the certificate pin as 64 hex characters (colons optional)';
    }
    return null;
  }

  Future<void> _pasteToken() async {
    final data = await Clipboard.getData('text/plain');
    final text = data?.text;
    if (text == null || text.trim().isEmpty) return;
    final normalized = normalizeToken(text);
    // Distribute across fields (best-effort, 8 chars per field).
    for (final c in _tokenControllers) {
      c.clear();
    }
    var i = 0;
    for (final c in _tokenControllers) {
      if (i >= normalized.length) break;
      final end = (i + 8).clamp(0, normalized.length);
      c.text = normalized.substring(i, end);
      i = end;
    }
    if (mounted) setState(() => _errorMessage = null);
  }

  Future<void> _cancelDiscovery() async {
    if (!mounted) return;
    setState(() => _discoveryState = 'scanning');
  }

  Future<void> _retryDiscovery() async {
    if (!mounted) return;
    setState(() {
      _discoveryState = 'scanning';
      _discovered = const [];
    });
    await Future.delayed(const Duration(milliseconds: 600));
    if (!mounted) return;
    setState(() => _discoveryState = 'empty');
  }

  @override
  Widget build(BuildContext context) {
    final c = PiColors.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pair with A-Coder'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(icon: Icon(Icons.qr_code_scanner), text: 'Scan QR'),
            Tab(icon: Icon(Icons.keyboard), text: 'Manual'),
            Tab(icon: Icon(Icons.wifi), text: 'Network'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildScanTab(),
          _buildManualTab(c),
          _buildDiscoverTab(c),
        ],
      ),
      // On-device LFM3 has no iOS native runtime in v1 (THE-110), so the
      // entry point is not offered where it cannot work.
      bottomNavigationBar: onDeviceModelsAvailable()
          ? SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                child: TextButton.icon(
                  onPressed: () => Navigator.of(context).pushNamed('/local'),
                  icon: const Icon(Icons.memory_outlined, size: 18),
                  label: const Text('Use on-device chat'),
                ),
              ),
            )
          : null,
    );
  }

  Widget _buildScanTab() {
    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              MobileScanner(
                controller: _camera,
                onDetect: _onDetect,
              ),
              // QR reticle overlay
              Center(
                child: Container(
                  width: 220,
                  height: 220,
                  decoration: BoxDecoration(
                    border: Border.all(color: PiColors.accent, width: 2),
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
              if (_errorMessage != null)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: PiColors.error.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _errorMessage!,
                      style: TextStyle(fontSize: 13, color: PiColors.error),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
            ],
          ),
        ),
        // Torch toggle
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: IconButton(
            icon: const Icon(Icons.flash_on),
            onPressed: () => _camera.toggleTorch(),
            color: PiColors.accent,
          ),
        ),
      ],
    );
  }

  Widget _buildManualTab(PiPalette c) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _hostController,
              decoration:
                  const InputDecoration(labelText: 'Host (IP or hostname)'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _portController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Port'),
            ),
            const SizedBox(height: 16),
            _buildManualTls(c),
            const SizedBox(height: 24),
            Text('Pairing token',
                style: TextStyle(fontSize: 13, color: c.textSecondary)),
            const SizedBox(height: 8),
            Row(
              children: _tokenControllers.map((ctrl) {
                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: TextField(
                      controller: ctrl,
                      keyboardType: TextInputType.text,
                      maxLength: 8,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontFamily: PiFonts.mono, fontSize: 12),
                      decoration: InputDecoration(
                        hintText: '--------',
                        counterText: '',
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 4),
            Text(
              'Paste the 44-character pairing token from the serve banner. Any grouping works.',
              style: TextStyle(fontSize: 11, color: c.textFaint),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _pasteToken,
                icon: const Icon(Icons.content_paste_rounded, size: 16),
                label: const Text('Paste full token'),
              ),
            ),
            const SizedBox(height: 24),
            if (_errorMessage != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(_errorMessage!,
                    style: TextStyle(color: PiColors.error, fontSize: 13)),
              ),
            Semantics(
              button: true,
              label: 'Connect using manual credentials',
              child: ElevatedButton(
                onPressed: _manualConnecting ? null : _handleManualConnect,
                child: _manualConnecting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Connect'),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Check that serve is running on the desktop (a-coder-cli serve)',
              style: TextStyle(fontSize: 12, color: c.textMuted),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  /// TLS switch + optional SHA-256 pin for the manual path. The QR payload
  /// already carries both; without this the manual path can only produce
  /// `ws://` and cannot pin a self-signed bridge (THE-191).
  Widget _buildManualTls(PiPalette c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Use TLS (wss://)',
                      style: TextStyle(fontSize: 13, color: c.text)),
                  const SizedBox(height: 2),
                  Text(
                    _manualTls
                        ? 'Encrypted. Required when serve runs with --tls-cert.'
                        : 'Plaintext ws://. Turn on when serve runs with --tls-cert.',
                    style: TextStyle(fontSize: 11, color: c.textMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            MergeSemantics(
              child: Semantics(
                label: 'Use TLS (wss://)',
                child: PiSwitch(
                  value: _manualTls,
                  onChanged: (value) => setState(() {
                    _manualTls = value;
                    // The pin has no meaning without TLS; clearing it keeps the
                    // form from holding an invisible, unvalidatable value.
                    if (!value) _pinController.clear();
                    _errorMessage = null;
                  }),
                ),
              ),
            ),
          ],
        ),
        if (_manualTls) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _pinController,
            autocorrect: false,
            enableSuggestions: false,
            style: TextStyle(fontFamily: PiFonts.mono, fontSize: 12),
            decoration: const InputDecoration(
              labelText: 'Certificate pin (optional)',
              hintText: 'SHA-256 fingerprint',
              helperText:
                  'From the serve banner: “TLS certificate pin (SHA-256)”. '
                  '64 hex characters; colons optional.',
              helperMaxLines: 3,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildDiscoverTab(PiPalette c) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Icon(Icons.wifi_rounded, size: 48, color: c.textFaint),
          const SizedBox(height: 16),
          Text(
            'Devices on this network',
            style: TextStyle(fontSize: 13, color: c.textSecondary),
          ),
          const SizedBox(height: 8),
          const Text(
            'Make sure the desktop is running a-coder-cli serve. '
            'Tap a device, then enter its pairing token.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: c.surfaceRaised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
            ),
            child: Column(
              children: [
                if (_discoveryState == 'scanning') ...[
                  const StatusDot(type: StatusDotType.live),
                  const SizedBox(height: 8),
                  const Text('Scanning…', style: TextStyle(fontSize: 13)),
                  const SizedBox(height: 8),
                  TextButton(
                      onPressed: _cancelDiscovery, child: const Text('Cancel')),
                ] else if (_discovered.isEmpty) ...[
                  Icon(Icons.search_off_rounded, size: 24, color: c.textMuted),
                  const SizedBox(height: 8),
                  const Text('No devices found',
                      style: TextStyle(fontSize: 13)),
                  const SizedBox(height: 8),
                  TextButton(
                      onPressed: _retryDiscovery, child: const Text('Retry')),
                ] else
                  for (final d in _discovered)
                    ListTile(
                      title: Text(d['name'] ?? 'Unknown'),
                      subtitle: Text('${d['host']}:${d['port']}'),
                      onTap: () {},
                    ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Text(
            'Discovery never bypasses auth — you still need the pairing token.',
            style: TextStyle(fontSize: 12, color: c.textMuted),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

/// Public validation helper for manual pairing entry (used by tests/tools).
String? validateManualPairingEntry({
  required String host,
  required String portText,
  required String token,
  bool tls = false,
  String pin = '',
}) =>
    _PairingScreenState.validateManualEntry(
        host: host, portText: portText, token: token, tls: tls, pin: pin);
