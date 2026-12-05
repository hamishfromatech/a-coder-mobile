// lib/core/connection/connection_manager.dart
library;

/// Connection manager — orchestrates RpcClient with exponential backoff,
/// ping policy, and post-reconnect resync (doc 02 §7.1).
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'dart:math';
import '../protocol/events.dart';
import 'connection_state.dart';
import 'rpc_client.dart';

/// Backoff sequence: 1s → 2s → 4s → 8s → 15s (cap), with ±20% jitter.
const _backoffBaseMs = [1000, 2000, 4000, 8000, 15000];

/// Shown when the bridge reports `engine_unavailable` with reason `starting`
/// (or no reason); cleared on the next successful command so it never sticks.
const engineStartingMessage =
    'Engine is starting — commands will be accepted shortly';

/// Shown when the engine is alive but its stdin queue is full, so the command
/// was dropped. Unlike `starting`, retrying once it drains is the remedy.
const engineBusyMessage =
    'Engine is busy — the last command was not sent; try again';

/// Transient engine-unavailable banners, cleared once a command is accepted.
const engineUnavailableMessages = {
  engineStartingMessage,
  engineBusyMessage,
};
/// Shown while the app retries a bridge that announced a graceful shutdown
/// (`serve` on SIGINT/SIGTERM). Distinct from a dropped socket: the bridge is
/// expected back, so the banner should say so rather than look like a failure.
const bridgeRestartingMessage = 'Bridge restarted — reconnecting…';

final _random = Random();

class ConnectionManager {
  final RpcClient client;
  final String hostUrl; // ws:// or wss:// URL for this host
  Timer? _reconnectTimer;
  Timer? _handshakeTimer;
  int _attempt = 0;
  bool _isConnected = false;
  bool _shuttingDown = false;
  bool _terminalAuthFailure = false;

  /// True between the bridge's `shutting_down` control frame and the next
  /// successful handshake. Only affects copy/telemetry — never whether the
  /// app retries.
  bool _bridgeShuttingDown = false;
  Future<void>? _connectFuture;
  Future<void>? _resyncFuture;
  late StreamSubscription<ConnectionInfo> _stateSub;

  /// Connection info stream (for UI).
  Stream<ConnectionInfo> get stateStream => _stateController.stream;
  final _stateController = StreamController<ConnectionInfo>.broadcast();

  /// Current connection info.
  ConnectionInfo get currentState => _currentState;
  ConnectionInfo _currentState = const ConnectionInfo();

  /// Event listener for protocol events (set by the app).
  late void Function(String eventType, Map<String, dynamic> data) onEvent;

  /// Bridge frame handler.
  late void Function(BridgeControlFrame frame) onBridgeFrame;

  /// Error logger.
  late void Function(String message) onError;
  ConnectionManager({required this.client, required this.hostUrl}) {
    client.listener = _RpcClientBridge(this);
    _stateSub = client.stateStream.listen(_handleClientStateChange);
  }

  /// Start connecting (called from UI after pairing).
  Future<void> connect() async {
    _shuttingDown = false;
    _terminalAuthFailure = false;
    _attempt = 0;
    await _connectClient();
  }

  Future<void> connectClient() => _connectClient();
  void scheduleReconnect(int ms) => _scheduleReconnect(ms);
  Future<void> handleClientStateChange(ConnectionInfo info) =>
      _handleClientStateChange(info);

  Future<void> _connectClient() async {
    if (_connectFuture != null) {
      await _connectFuture;
      return;
    }
    final future = _doConnect();
    _connectFuture = future;
    try {
      await future;
    } finally {
      _connectFuture = null;
    }
  }

  Future<void> _doConnect() async {
    try {
      await client.connect();
    } catch (e) {
      onError('Connect failed: $e');
    }
  }

  /// Stop and disconnect.
  Future<void> disconnect() async {
    _shuttingDown = true;
    _cancelReconnectTimer();
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    await client.disconnect();
  }

  /// Force reconnect immediately (called on app resume, network change).
  /// No-op while the connection is healthy — tearing down a working
  /// connection just to rebuild it drops in-flight turn state. A pending
  /// backoff timer is replaced, never waited out: a backgrounded app does not
  /// run its timers, so on resume the remaining delay is meaningless.
  void forceReconnectNow() {
    if (_shuttingDown || _terminalAuthFailure) return;
    if (_currentState.state == ConnectionState.ready || _isConnected) return;
    if (_connectFuture != null) return; // a dial is already in flight
    _attempt = 0; // reset backoff
    _scheduleReconnect(0); // cancels any pending timer
  }

  /// Dedup entry points for app-lifecycle / connectivity events.
  void onAppResumed() => forceReconnectNow();
  void onConnectivityChanged() => forceReconnectNow();

  /// Handle a bridge control frame from the engine.
  void handleBridgeFrame(BridgeControlFrame frame) {
    switch (frame.event) {
      case 'connected':
        break;
      case 'shutting_down':
        // `serve` broadcasts this on SIGINT/SIGTERM (and flushes it before
        // closing with 1001), then exits. That is a restart, not a permanent
        // stop: latching the manager down here left the app offline forever
        // after the bridge came back on the same host/port/token (THE-192).
        _bridgeShuttingDown = true;
        _changeState(const ConnectionInfo(state: ConnectionState.shuttingDown));
        onError('Bridge is shutting down — will reconnect when it is back');
        unawaited(_reconnectAfterBridgeShutdown());
        break;
      case 'engine_exited':
        onError('Engine exited (code ${frame.code}) — restarting...');
        break;
      case 'slow_client':
        onError('Network too slow — server may drop this connection');
        break;
      case 'engine_unavailable':
        // The bridge is healthy but the engine is not accepting this command.
        // `starting` = spawning/restarting; `backlog` = alive but its stdin
        // queue is full. Surface it without tearing down the socket.
        final message = frame.reason == 'backlog'
            ? engineBusyMessage
            : engineStartingMessage;
        // Fast-fail the refused command's caller; its response can never come.
        final refusedId = frame.id;
        if (refusedId != null) client.failPending(refusedId, message);
        _changeState(_currentState.copyWith(errorMessage: message));
        onError(message);
        break;
      case 'engine_failed':
        _changeState(ConnectionInfo(
          state: ConnectionState.disconnected,
          errorMessage:
              'Engine failed after ${frame.attempts} restart attempts',
        ));
        onError('Engine failed — check desktop app');
        break;
      case 'server_version':
        _attempt = 0;
        _bridgeShuttingDown = false;
        _handshakeTimer?.cancel();
        _handshakeTimer = null;
        if (!_isConnected) {
          _isConnected = true;
          unawaited(_resync());
        }
        break;
      default:
        onError('Unknown bridge frame: ${frame.event}');
    }
  }

  /// If the handshake frame never arrives, resync anyway. The RPC socket is
  /// already open here (the client emits `authenticating` after `ready`).
  void _armHandshakeTimer() {
    _handshakeTimer?.cancel();
    _handshakeTimer = Timer(const Duration(milliseconds: 250), () {
      if (_shuttingDown || _isConnected || _terminalAuthFailure) return;
      _isConnected = true;
      _attempt = 0;
      unawaited(_resync());
    });
  }

  /// Handle protocol events from the engine.
  void handleEvent(String eventType, Map<String, dynamic> data) {
    onEvent(eventType, data);
  }

  // ─── Reconnection logic ──────────────────────────────────────
  Future<void> _handleClientStateChange(ConnectionInfo info) async {
    switch (info.state) {
      case ConnectionState.connecting:
        _changeState(info);
        break;
      case ConnectionState.authenticating:
        _changeState(info);
        // The socket is open, but never make progress depend on a single
        // control frame arriving: a lost `server_version` used to park the
        // app on the splash forever. Start resync ourselves after a short
        // grace period (the bridge queues commands until the engine spawns).
        _armHandshakeTimer();
        break;
      case ConnectionState.ready:
        if (!_isConnected) {
          _isConnected = true;
          _attempt = 0;
          _bridgeShuttingDown = false;
          await _resync();
        }
        _changeState(info);
        break;
      case ConnectionState.reconnecting:
        _changeState(info);
        break;
      case ConnectionState.disconnected:
        _isConnected = false;
        if (info.errorMessage != null && _isAuthError(info.errorMessage!)) {
          _terminalAuthFailure = true;
          _cancelReconnectTimer();
          _changeState(ConnectionInfo(
            state: ConnectionState.disconnected,
            errorMessage: info.errorMessage,
          ));
          onError(info.errorMessage ?? 'Auth failed');
          return;
        }
        if (!_shuttingDown) {
          final delay = Duration(milliseconds: backoffMs(_attempt));
          _changeState(ConnectionInfo(
            state: ConnectionState.reconnecting,
            reconnectAttempt: _attempt + 1,
            nextRetryIn: delay,
            errorMessage: _bridgeShuttingDown
                ? bridgeRestartingMessage
                : info.errorMessage,
          ));
          _scheduleReconnect(delay.inMilliseconds);
        } else {
          _changeState(info);
        }
        break;
      case ConnectionState.shuttingDown:
        _changeState(info);
        break;
    }
  }

  /// Drop a socket whose bridge announced `shutting_down` and make sure a
  /// retry is armed even if the close itself never produces a state change
  /// (the server may have already torn the socket down).
  Future<void> _reconnectAfterBridgeShutdown() async {
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    try {
      await client.disconnect();
    } catch (_) {}
    if (_shuttingDown || _terminalAuthFailure) return;
    // `client.disconnect()` emits `disconnected`, which already scheduled a
    // retry through the normal path; only fill in if it did not.
    if (_reconnectTimer != null || _connectFuture != null) return;
    final delay = Duration(milliseconds: backoffMs(_attempt));
    _changeState(ConnectionInfo(
      state: ConnectionState.reconnecting,
      reconnectAttempt: _attempt + 1,
      nextRetryIn: delay,
      errorMessage: bridgeRestartingMessage,
    ));
    _scheduleReconnect(delay.inMilliseconds);
  }

  bool _isAuthError(String msg) {
    final lower = msg.toLowerCase();
    return lower.contains('401') ||
        lower.contains('unauthorized') ||
        lower.contains('403') ||
        lower.contains('forbidden') ||
        lower.contains('authentication') ||
        lower.contains('auth failed');
  }

  void _scheduleReconnect(int ms) {
    if (_shuttingDown || _terminalAuthFailure) return;
    if (_reconnectTimer != null) {
      _reconnectTimer?.cancel();
    }
    _reconnectTimer = Timer(Duration(milliseconds: ms), () {
      _reconnectTimer = null;
      if (_shuttingDown || _terminalAuthFailure) return;
      _attempt++;
      unawaited(_connectClient());
    });
  }

  /// Public backoff calculation (base index clamped; ±20% jitter).
  int backoffMs(int attempt) => _backoffMs(attempt);
  int _backoffMs(int attempt) {
    final baseIdx = attempt.clamp(0, _backoffBaseMs.length - 1);
    final base = _backoffBaseMs[baseIdx];
    final roll = _random.nextDouble();
    return (base * (0.8 + 0.4 * roll)).round();
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  // ─── Resync after reconnect ──────────────────────────────────
  /// Public resync entry point (connection + tests).
  Future<void> resync() => _resync();
  Future<void> _resync() async {
    if (_resyncFuture != null) return _resyncFuture;
    final future = _doResync();
    _resyncFuture = future;
    try {
      await future;
    } finally {
      _resyncFuture = null;
      _handshakeTimer?.cancel();
      _handshakeTimer = null;
    }
  }

  Future<void> _doResync() async {
    try {
      _changeState(_currentState.copyWith(
          isResyncing: true, errorMessage: 'Reconnected — resyncing'));
      // Step 1: get_state for current session state
      await client.sendCommand('get_state', {});
      // Step 2: get_messages to refresh transcript. Server may return
      // FEWER messages than local (session truncated/switched) — state
      // layer replaces the list wholesale on response, dropping the tail.
      await client.sendCommand('get_messages', {});
      // Step 3: get_sessions_status for background sessions
      await client.sendCommand('get_sessions_status', {});
      if (!_shuttingDown) {
        _changeState(const ConnectionInfo(
          state: ConnectionState.ready,
          isResyncing: false,
        ));
      }
    } catch (e) {
      onError('Resync failed: $e');
      _changeState(_currentState.copyWith(
          isResyncing: false, errorMessage: 'Resync failed: $e'));
      // The socket may still be alive but our state is stale — force a
      // clean reconnect cycle instead of waiting for a ping timeout.
      if (!_shuttingDown && !_terminalAuthFailure) {
        _scheduleReconnect(0);
      }
    }
  }

  void _changeState(ConnectionInfo info) {
    // Breadcrumb for device diagnostics (no secrets). Visible in logcat.
    final changed = info.state != _currentState.state ||
        info.errorMessage != _currentState.errorMessage ||
        info.isResyncing != _currentState.isResyncing;
    if (changed) {
      debugPrint('[conn] ${info.state.name}'
          '${info.isResyncing ? " (resync)" : ""}'
          '${info.errorMessage != null ? " err=${info.errorMessage}" : ""}');
    }
    _currentState = info;
    if (!_stateController.isClosed) _stateController.add(info);
  }

  /// Clean up resources.
  void dispose() {
    _cancelReconnectTimer();
    _handshakeTimer?.cancel();
    _stateSub.cancel();
    if (!_stateController.isClosed) _stateController.close();
  }
}

/// Bridge that wires RpcClient events to ConnectionManager.
class _RpcClientBridge implements RpcClientListener {
  final ConnectionManager manager;
  const _RpcClientBridge(this.manager);
  @override
  void onEvent(String eventType, Map<String, dynamic> data) =>
      manager.handleEvent(eventType, data);
  @override
  void onBridgeFrame(BridgeControlFrame frame) =>
      manager.handleBridgeFrame(frame);
  @override
  void onConnectionStateChange(
      ConnectionInfo info) {} // handled by ConnectionManager itself
  @override
  void onError(String message) => manager.onError(message);
}
