// lib/main.dart
library;

/// Entry point — bootstraps Riverpod and runs the app.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app.dart';
import 'core/connection/cert_pinning.dart';
import 'core/connection/host_registry.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Debug helper: pre-seed a paired host from --dart-define flags so the app
  // can be smoke-tested on desktop/CI without scanning a QR code, e.g.
  //   flutter run --dart-define=SEED_HOST_IP=127.0.0.1 \
  //               --dart-define=SEED_HOST_PORT=8801 \
  //               --dart-define=SEED_HOST_TOKEN=<token>
  // Add SEED_HOST_TLS=true and SEED_HOST_PIN=<sha256-hex> to exercise the
  // pinned wss:// path without a camera (simulator TLS QA).
  const seedIp = String.fromEnvironment('SEED_HOST_IP');
  const seedPort = int.fromEnvironment('SEED_HOST_PORT', defaultValue: 8787);
  const seedToken = String.fromEnvironment('SEED_HOST_TOKEN');
  const seedTls = bool.fromEnvironment('SEED_HOST_TLS', defaultValue: false);
  const seedPin = String.fromEnvironment('SEED_HOST_PIN');
  if (seedIp.isNotEmpty && seedToken.isNotEmpty) {
    final registry = HostRegistry();
    const id = 'debug-host';
    await registry.saveHost(
      PairedHost(
        id: id,
        name: 'Debug bridge',
        host: seedIp,
        port: seedPort,
        tls: seedTls,
        certFingerprint: seedPin.isEmpty ? null : parseFingerprint(seedPin),
        lastConnected: DateTime.now(),
      ),
      seedToken,
    );
    // ignore: avoid_print
    print('[seed] debug host saved: $seedIp:$seedPort tls=$seedTls '
        'pin=${seedPin.isEmpty ? 'none' : redactFingerprint(seedPin)}');
    await registry.setActiveHost(id);
  }

  runApp(const ProviderScope(child: ACoderApp()));
}
