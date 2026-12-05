// Interim simulator QA for THE-48 (simulator-interim, NOT a physical device).
//
// Drives the app's real RpcClient over a pinned wss:// bridge against a live
// `a-coder-cli serve` engine, then repeats the connect with a wrong pin.
// Run with:
//   flutter test integration_test/tls_pinned_turn_test.dart -d <sim-udid> \
//     --dart-define=BRIDGE_TOKEN=<token> \
//     --dart-define=BRIDGE_PIN=<sha256-hex>
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:acoder_mobile/core/connection/connection_state.dart';
import 'package:acoder_mobile/core/connection/rpc_client.dart';
import 'package:acoder_mobile/core/protocol/events.dart';

class _Recorder implements RpcClientListener {
  void Function(String type, Map<String, dynamic> data)? onType;
  final List<String> events = <String>[];
  final List<String> errors = <String>[];
  final List<ConnectionState> states = <ConnectionState>[];

  @override
  void onEvent(String eventType, Map<String, dynamic> data) {
    events.add(eventType);
    onType?.call(eventType, data);
  }

  @override
  void onBridgeFrame(BridgeControlFrame frame) {}

  @override
  void onConnectionStateChange(ConnectionInfo info) => states.add(info.state);

  @override
  void onError(String message) => errors.add(message);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const host = String.fromEnvironment('BRIDGE_HOST', defaultValue: '127.0.0.1');
  const port = int.fromEnvironment('BRIDGE_PORT', defaultValue: 8787);
  const token = String.fromEnvironment('BRIDGE_TOKEN');
  const pin = String.fromEnvironment('BRIDGE_PIN');
  const wsUrl = 'wss://$host:$port/rpc';

  testWidgets('pinned wss:// turn against a real bridge', (tester) async {
    expect(token, isNotEmpty, reason: 'pass --dart-define=BRIDGE_TOKEN');
    expect(pin, isNotEmpty, reason: 'pass --dart-define=BRIDGE_PIN');

    final done = Completer<void>();
    final rec = _Recorder();
    final client = RpcClient(wsUrl: wsUrl, token: token, certFingerprint: pin);
    rec.onType = (type, data) {
      // Approve any permission gate so the tool lifecycle can complete.
      if (type == EventTypes.extensionUiRequest) {
        final id = data['id'] as String?;
        if (id != null) {
          client.sendRaw(jsonEncode(<String, dynamic>{
            'type': 'extension_ui_response',
            'id': id,
            'confirmed': true,
          }));
        }
      }
      if (type == EventTypes.agentEnd && !done.isCompleted) done.complete();
    };
    client.listener = rec;

    await client.connect();
    expect(rec.errors, isEmpty, reason: 'connect errors: ${rec.errors}');
    expect(client.isConnected, isTrue);

    await client.sendCommand('prompt', <String, dynamic>{
      'message': 'You must call the bash tool on this turn. Run exactly: '
          'printf the48-tls-ok -- and do not reply before the tool result.',
    });
    await done.future.timeout(const Duration(seconds: 240));

    // Streaming deltas and a full tool lifecycle are what feed the chat stream
    // and the tool cards.
    expect(rec.events, contains(EventTypes.agentStart));
    expect(rec.events, contains(EventTypes.messageUpdate),
        reason: 'no streaming deltas observed');
    expect(rec.events, contains(EventTypes.toolExecutionStart));
    expect(rec.events, contains(EventTypes.toolExecutionEnd));
    expect(rec.events, contains(EventTypes.agentEnd));

    // ignore: avoid_print
    print('[the48] turn events: ${rec.events.length} '
        'types=${rec.events.toSet().join(',')}');
    await client.disconnect();
  });

  testWidgets('wrong pin is refused', (tester) async {
    final rec = _Recorder();
    final client = RpcClient(
      wsUrl: wsUrl,
      token: token,
      certFingerprint:
          '0000000000000000000000000000000000000000000000000000000000000000',
    );
    client.listener = rec;

    await client.connect();
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (rec.errors.isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }

    expect(client.isConnected, isFalse, reason: 'wrong pin must not connect');
    expect(rec.errors.join(' '), contains('Connection failed'));
    // ignore: avoid_print
    print('[the48] wrong-pin error: ${rec.errors.first}');
    // QA instrumentation (THE-48): the teardown after a failed pinned connect
    // can hang (RpcClient.disconnect() awaits a sink that never opened), so the
    // wait is bounded and the outcome is printed rather than silently stuck.
    // ignore: avoid_print
    print('[the48] calling disconnect() after a failed connect');
    await client.disconnect().timeout(const Duration(seconds: 10), onTimeout: () {
      // ignore: avoid_print
      print('[the48] DISCONNECT HUNG after failed connect (>10s)');
    });
    // ignore: avoid_print
    print('[the48] disconnect returned');
  });
}
