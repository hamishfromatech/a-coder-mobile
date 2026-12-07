// test/core/connection/failed_handshake_test.dart
// THE-190 — a connect() whose upgrade never completes must not leave
// disconnect() waiting on the dead socket.
//
// `web_socket_channel` 3.0.3 (adapter_web_socket_channel.dart) builds every
// IOWebSocketChannel over a StreamChannelController. When the upgrade fails
// (refused TCP, 426, or a pinned TLS handshake rejected with
// CERTIFICATE_VERIFY_FAILED) the error path completes `ready` with an error
// and closes the *local* sink, while `connect()` throws before it ever
// listens to `channel.stream`. Nothing is therefore listening to the
// controller that backs the exposed sink, and `sink.close()` returns a future
// that never completes. Awaiting it in `disconnect()` is the hang seen on
// device after a wrong-pin pair (THE-48, defect 1).

import 'dart:async';
import 'dart:io';

import 'package:acoder_mobile/core/connection/connection_state.dart';
import 'package:acoder_mobile/core/connection/rpc_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../support/fake_bridge_server.dart';

/// A sink whose [close] is accepted and then never completes — the shape the
/// adapter gives a channel whose handshake failed.
class _DeadHandshakeSink implements WebSocketSink {
  bool closeRequested = false;

  @override
  Future<void> close([int? closeCode, String? closeReason]) {
    closeRequested = true;
    return Completer<void>().future;
  }

  @override
  Future<void> get done => Completer<void>().future;

  @override
  void add(dynamic data) {}

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<dynamic> stream) async {}
}

/// A channel that is still dialling: `ready` is resolved by the test.
class _ControlledHandshakeChannel
    with StreamChannelMixin<dynamic>
    implements WebSocketChannel {
  final readyCompleter = Completer<void>();
  final deadSink = _DeadHandshakeSink();

  @override
  WebSocketSink get sink => deadSink;

  bool get closeRequested => deadSink.closeRequested;
  final _inbound = StreamController<dynamic>.broadcast();

  @override
  Future<void> get ready => readyCompleter.future;

  @override
  Stream<dynamic> get stream => _inbound.stream;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  String? get protocol => null;
}

/// A channel whose handshake is rejected the way a wrong pin is: `ready`
/// throws and the sink will never finish closing.
class _RejectedHandshakeChannel
    with StreamChannelMixin<dynamic>
    implements WebSocketChannel {
  final deadSink = _DeadHandshakeSink();

  @override
  WebSocketSink get sink => deadSink;

  bool get closeRequested => deadSink.closeRequested;
  final _inbound = StreamController<dynamic>.broadcast();

  @override
  Future<void> get ready async => throw WebSocketChannelException(
      'Connection to bridge was not upgraded to websocket: '
      'HandshakeException: CERTIFICATE_VERIFY_FAILED');

  @override
  Stream<dynamic> get stream => _inbound.stream;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  String? get protocol => null;
}

Future<void> _expectPromptDisconnect(RpcClient client, String reason) async {
  final stopwatch = Stopwatch()..start();
  await client.disconnect().timeout(const Duration(seconds: 5));
  stopwatch.stop();
  expect(
    stopwatch.elapsedMilliseconds,
    lessThan(500),
    reason: '$reason (disconnect() took ${stopwatch.elapsedMilliseconds} ms)',
  );
}

void main() {
  test('disconnect() returns promptly after a refused upgrade', () async {
    // The real transport, real failure: a peer that answers the upgrade with
    // HTTP 400. This is the same `AdapterWebSocketChannel` error path a
    // rejected pinned handshake takes.
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response.statusCode = HttpStatus.badRequest;
      request.response.write('not a websocket');
      request.response.close();
    });

    final client = RpcClient(wsUrl: 'ws://127.0.0.1:${server.port}/rpc');
    addTearDown(client.dispose);

    await client.connect().timeout(const Duration(seconds: 10));
    expect(client.isConnected, isFalse);
    expect(client.connectionState.state, ConnectionState.disconnected);

    await _expectPromptDisconnect(
      client,
      'teardown must not wait for a socket that never opened',
    );
  });

  test('disconnect() returns promptly after a rejected pinned handshake',
      () async {
    final rejected = _RejectedHandshakeChannel();
    final client = RpcClient(
      wsUrl: 'wss://bridge.local/rpc',
      certFingerprint: 'ab' * 32,
      channelFactory: (uri, {headers}) => rejected,
    );
    addTearDown(client.dispose);

    await client.connect().timeout(const Duration(seconds: 10));
    expect(client.isConnected, isFalse);
    expect(client.connectionState.state, ConnectionState.disconnected);

    await _expectPromptDisconnect(
      client,
      'a failed pinned handshake must not hold teardown',
    );
    expect(rejected.closeRequested, isTrue,
        reason: 'the abandoned socket must still be asked to close');
  });

  test('the client stays usable after an abandoned handshake', () async {
    // THE-48 leaves the pairing screen and re-pairs without restarting the
    // app, so the same RpcClient has to survive a dead dial.
    final server = FakeBridgeServer(token: 'test-token');
    await server.start();
    addTearDown(server.stop);

    final rejected = _RejectedHandshakeChannel();
    var useRejected = true;
    final client = RpcClient(
      wsUrl: 'ws://127.0.0.1:${server.boundPort}/rpc',
      token: 'test-token',
      channelFactory: (uri, {headers}) => useRejected
          ? rejected
          : IOWebSocketChannel.connect(uri, headers: headers),
    );
    addTearDown(client.dispose);

    await client.connect().timeout(const Duration(seconds: 10));
    expect(client.isConnected, isFalse);
    await _expectPromptDisconnect(client, 'first teardown stalled');

    useRejected = false;
    await client.connect().timeout(const Duration(seconds: 10));
    expect(client.isConnected, isTrue,
        reason: 'a rejected handshake poisoned the next connect');
    await _expectPromptDisconnect(client, 'healthy teardown stalled');
  });

  test('disconnect() during a dial cannot come back as connected', () async {
    // Leaving the pairing screen while the upgrade is still in flight: the
    // dial must not complete later and resurrect a connection the caller has
    // already torn down.
    final dialling = _ControlledHandshakeChannel();
    final client = RpcClient(
      wsUrl: 'wss://bridge.local/rpc',
      certFingerprint: 'cd' * 32,
      channelFactory: (uri, {headers}) => dialling,
    );
    addTearDown(client.dispose);

    final connecting = client.connect();
    await Future<void>.delayed(Duration.zero);
    await _expectPromptDisconnect(client, 'teardown during a dial stalled');

    dialling.readyCompleter.complete();
    await connecting.timeout(const Duration(seconds: 5));

    expect(client.isConnected, isFalse,
        reason: 'an abandoned dial resurrected the connection');
    expect(client.connectionState.state, ConnectionState.disconnected);
    expect(dialling.closeRequested, isTrue,
        reason: 'the abandoned dial must still be asked to close');
  });
}
