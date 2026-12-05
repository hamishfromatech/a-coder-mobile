// test/core/connection/reconnect_test.dart
// THE-192 — the app must return to `ready` after the bridge goes away and
// comes back on the same host/port/token, whatever form the close takes:
// dropped socket, graceful `shutting_down` shutdown, or a dial that hangs.

import 'dart:async';

import 'package:acoder_mobile/core/connection/connection_manager.dart';
import 'package:acoder_mobile/core/connection/connection_state.dart';
import 'package:acoder_mobile/core/connection/rpc_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../support/fake_bridge_server.dart';

const _token = 'test-token';

typedef _ChannelFactory = WebSocketChannel Function(Uri uri,
    {Map<String, dynamic>? headers});

/// A channel whose upgrade never completes — the shape of a dial into a
/// sleeping laptop or a blackholed Wi-Fi handoff (SYN sent, nothing back).
class _HangingChannel
    with StreamChannelMixin<dynamic>
    implements WebSocketChannel {
  final _inbound = StreamController<dynamic>.broadcast();
  bool closed = false;

  @override
  Future<void> get ready => Completer<void>().future; // never completes

  @override
  Stream<dynamic> get stream => _inbound.stream;

  @override
  WebSocketSink get sink => _HangingSink(this);

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  String? get protocol => null;
}

class _HangingSink implements WebSocketSink {
  _HangingSink(this._channel);
  final _HangingChannel _channel;

  @override
  void add(dynamic data) {}

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<dynamic> stream) async {}

  @override
  Future<void> get done => Completer<void>().future;

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    _channel.closed = true;
    // Deliberately not awaited: a stream with no subscriber would never
    // complete `close()`, which is exactly the stall under test.
    unawaited(_channel._inbound.close());
  }
}

/// Waits for [match] over the states collected since [states] was last
/// cleared. Polls the accumulated list so no transition can be missed between
/// awaits (a broadcast stream drops events that arrive before `.listen`).
Future<bool> _waitForState(
  List<ConnectionInfo> states,
  bool Function(ConnectionInfo) match, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (states.any(match)) return true;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return states.any(match);
}

class _Harness {
  _Harness(this.server, {_ChannelFactory? channelFactory})
      : client = RpcClient(
          wsUrl: 'ws://127.0.0.1:${server.boundPort}/rpc',
          token: _token,
          channelFactory: channelFactory,
        ) {
    manager = ConnectionManager(
      client: client,
      hostUrl: 'ws://127.0.0.1:${server.boundPort}/rpc',
    );
    manager.onEvent = (_, __) {};
    manager.onBridgeFrame = (_) {};
    manager.onError = errors.add;
    manager.stateStream.listen(states.add);
  }

  final FakeBridgeServer server;
  final RpcClient client;
  late final ConnectionManager manager;
  final List<ConnectionInfo> states = <ConnectionInfo>[];
  final List<String> errors = <String>[];

  Future<void> connectToReady() async {
    await manager.connect();
    expect(
      await _waitForState(states, (s) => s.state == ConnectionState.ready),
      isTrue,
      reason: 'initial connect never reached ready '
          '(states: ${_names()}, errors: $errors)',
    );
  }

  String _names() => states.map((s) => s.state.name).toList().toString();

  Future<void> tearDown() async {
    await manager.disconnect();
    manager.dispose();
    client.dispose();
    await server.stop();
  }
}

void main() {
  test('reconnects after a dropped socket', () async {
    final server = FakeBridgeServer(token: _token);
    await server.start();
    final h = _Harness(server);

    await h.connectToReady();

    await server.stop();
    h.states.clear();
    expect(
      await _waitForState(
          h.states, (s) => s.state == ConnectionState.reconnecting),
      isTrue,
      reason: 'never observed reconnecting (states: ${h._names()})',
    );

    // Bridge comes back on the same host + port + token.
    await server.start(port: server.boundPort);
    h.states.clear();
    expect(
      await _waitForState(
        h.states,
        (s) => s.state == ConnectionState.ready,
        timeout: const Duration(seconds: 20),
      ),
      isTrue,
      reason: 'never reconnected after the bridge restarted '
          '(states: ${h._names()}, errors: ${h.errors})',
    );
    expect(server.clients, isNotEmpty,
        reason: 'the restarted bridge saw no new client');

    await h.tearDown();
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('reconnects after the bridge announces shutdown and exits', () async {
    // QA Known gap #2 / THE-192: `serve` on SIGINT/SIGTERM broadcasts
    // `{"type":"bridge","event":"shutting_down"}` and flushes it before
    // closing every socket (serve-command.ts shutdown, ws-server.ts stop).
    // The app must treat that as "this bridge is going away", not as a
    // permanent stop, or it stays offline after the bridge is restarted.
    final server = FakeBridgeServer(token: _token);
    await server.start();
    final h = _Harness(server);

    await h.connectToReady();

    // Graceful SIGTERM shutdown: frame, flush, close, stop listening.
    final port = server.boundPort;
    h.states.clear();
    await server.shutdownGracefully();
    expect(
      await _waitForState(
          h.states, (s) => s.state == ConnectionState.reconnecting),
      isTrue,
      reason: 'a graceful shutdown must schedule a reconnect (states: '
          '${h._names()})',
    );

    await server.start(port: port);
    h.states.clear();
    expect(
      await _waitForState(
        h.states,
        (s) => s.state == ConnectionState.ready,
        timeout: const Duration(seconds: 20),
      ),
      isTrue,
      reason: 'never reconnected after a graceful bridge shutdown '
          '(states: ${h._names()}, errors: ${h.errors})',
    );
    expect(server.clients, isNotEmpty);

    await h.tearDown();
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('forceReconnectNow does not wait out a pending backoff', () async {
    // App resume / network change must retry immediately. A backgrounded app
    // does not run its timers, so whatever remained of the backoff is
    // meaningless by the time it is resumed.
    final server = FakeBridgeServer(token: _token);
    await server.start();
    final h = _Harness(server);

    await h.connectToReady();

    await server.stop();
    expect(
      await _waitForState(
          h.states, (s) => s.state == ConnectionState.reconnecting),
      isTrue,
    );

    // Park a long retry, as if the app had been suspended right after the
    // close and the resume had already happened.
    await server.start(port: server.boundPort);
    h.manager.scheduleReconnect(15000);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final started = DateTime.now();
    h.manager.forceReconnectNow();
    h.states.clear();

    expect(
      await _waitForState(
        h.states,
        (s) => s.state == ConnectionState.ready,
        timeout: const Duration(seconds: 5),
      ),
      isTrue,
      reason: 'forceReconnectNow() left the pending backoff timer in place '
          '(states: ${h._names()})',
    );
    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(seconds: 5)),
    );

    await h.tearDown();
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a hanging dial cannot pin the backoff chain', () async {
    // THE-192: a dial that never completes must not leave `_connecting` /
    // `_connectFuture` set, or every later retry short-circuits and the app
    // stays offline until it is restarted.
    final server = FakeBridgeServer(token: _token);
    await server.start();
    final hanging = _HangingChannel();
    var useHanging = true;
    final h = _Harness(
      server,
      channelFactory: (uri, {headers}) => useHanging
          ? hanging
          : IOWebSocketChannel.connect(uri, headers: headers),
    );

    await h.manager.connect();
    h.states.clear();
    expect(
      await _waitForState(
        h.states,
        (s) => s.state == ConnectionState.reconnecting,
        timeout: const Duration(seconds: 20),
      ),
      isTrue,
      reason: 'a hung upgrade must surface as a retryable disconnect '
          '(states: ${h._names()}, errors: ${h.errors})',
    );
    expect(hanging.closed, isTrue,
        reason: 'the abandoned channel must be closed');

    // The bridge is reachable the whole time; only the first dial hung.
    useHanging = false;
    h.states.clear();
    expect(
      await _waitForState(
        h.states,
        (s) => s.state == ConnectionState.ready,
        timeout: const Duration(seconds: 20),
      ),
      isTrue,
      reason: 'the backoff chain never recovered after the hung dial '
          '(states: ${h._names()}, errors: ${h.errors})',
    );

    await h.tearDown();
  }, timeout: const Timeout(Duration(seconds: 60)));
}
