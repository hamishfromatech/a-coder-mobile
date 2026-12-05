import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:acoder_mobile/core/connection/host_registry.dart';
import 'package:acoder_mobile/design/components/kit.dart' show PiSwitch;
import 'package:acoder_mobile/design/theme.dart';
import 'package:acoder_mobile/features/pairing/screens/pairing_screen.dart';

/// 44-character pairing token, the shape `serve` prints.
const _token = 'abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGH';

/// Same digest as `core/connection/cert_pinning_test.dart`.
const _pin = '7d2bc28bb71748f97037f7856d4ff715016b69784bcd9919689d60578406a0da';
const _pinColonUpper = '7D:2B:C2:8B:B7:17:48:F9:70:37:F7:85:6D:4F:F7:15:'
    '01:6B:69:78:4B:CD:99:19:68:9D:60:57:84:06:A0:DA';

Finder _tokenFields() => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.hintText == '--------');

/// `flutter_secure_storage` talks to a platform channel that has no handler in
/// `flutter test`, and its reply never arrives — awaiting the token write would
/// park the pairing flow on the spinner forever. Answer it in memory so the
/// real `HostRegistry` path runs end to end.
const _secureStorageChannel =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

void _installInMemorySecureStorage() {
  final store = <String, String>{};
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_secureStorageChannel, (call) async {
    final args = (call.arguments as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    switch (call.method) {
      case 'write':
        store[args['key'] as String] = args['value'] as String;
        return null;
      case 'read':
        return store[args['key'] as String];
      case 'delete':
        store.remove(args['key'] as String);
        return null;
      case 'readAll':
        return Map<String, String>.from(store);
      case 'deleteAll':
        store.clear();
        return null;
      case 'containsKey':
        return store.containsKey(args['key'] as String);
      default:
        return null;
    }
  });
}

Future<void> _pumpPairingScreen(WidgetTester tester) async {
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: PiTheme.dark,
        builder: (context, child) => PiColorsScope(
          skin: 'aurora',
          child: child ?? const SizedBox.shrink(),
        ),
        // `_saveAndEnter` replaces the route after persisting; a placeholder
        // keeps the test off the real Home stack (plugins, live connection).
        onGenerateRoute: (settings) => MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => const Scaffold(body: Text('home')),
        ),
        home: const PairingScreen(),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
  await tester.tap(find.text('Manual'));
  await tester.pumpAndSettle();
}

/// Spread the token across the six 8-character fields, as paste does.
Future<void> _fillToken(WidgetTester tester, String token) async {
  final fields = _tokenFields();
  final count = fields.evaluate().length;
  for (var i = 0; i < count; i++) {
    final start = i * 8;
    if (start >= token.length) break;
    final end = math.min(start + 8, token.length);
    await tester.enterText(fields.at(i), token.substring(start, end));
  }
}

/// Tap a control that may sit below the fold of the scrollable manual form.
Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
}

/// Tap Connect and let the async save + route replacement run.
Future<void> _tapConnect(WidgetTester tester) async {
  await _tapVisible(tester, find.widgetWithText(ElevatedButton, 'Connect'));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('QR payload parsing', () {
    test('accepts valid payload', () {
      const raw =
          '{"v":1,"kind":"acoder","host":"192.168.1.2","port":8787,"token":"abcdefghijklmnopqrstuvwxyz0123456789ABCDEF","name":"Mac"}';
      final p = QrPairingPayload.parse(raw);
      expect(p, isNotNull);
      expect(p!.host, '192.168.1.2');
      expect(p.port, 8787);
      expect(p.token.length, greaterThanOrEqualTo(32));
    });

    test('rejects garbage', () {
      expect(QrPairingPayload.parse('hello'), isNull);
      expect(
          QrPairingPayload.parse(
              '{"v":2,"kind":"acoder","host":"h","port":8787,"token":"x"}'),
          isNull);
    });
  });

  group('Manual validation', () {
    test('requires host + token', () {
      expect(
        validateManualPairingEntry(host: '', portText: '8787', token: 'x' * 44),
        isNotNull,
      );
      expect(
        validateManualPairingEntry(host: 'h', portText: '8787', token: 'short'),
        isNotNull,
      );
    });

    test('accepts valid entry', () {
      expect(
        validateManualPairingEntry(
            host: 'h', portText: '8787', token: 'a' * 44),
        isNull,
      );
    });

    test('TLS is optional, so a plaintext entry is still valid', () {
      expect(
        validateManualPairingEntry(
            host: 'h', portText: '8787', token: 'a' * 44, tls: false, pin: ''),
        isNull,
      );
    });

    test('accepts TLS with or without a well-formed pin', () {
      expect(
        validateManualPairingEntry(
            host: 'h', portText: '8787', token: 'a' * 44, tls: true),
        isNull,
      );
      expect(
        validateManualPairingEntry(
            host: 'h',
            portText: '8787',
            token: 'a' * 44,
            tls: true,
            pin: _pinColonUpper),
        isNull,
      );
    });

    test('rejects a pin without TLS and a malformed pin', () {
      expect(
        validateManualPairingEntry(
            host: 'h',
            portText: '8787',
            token: 'a' * 44,
            tls: false,
            pin: _pin),
        'Turn on TLS to use a certificate pin',
      );
      expect(
        validateManualPairingEntry(
            host: 'h',
            portText: '8787',
            token: 'a' * 44,
            tls: true,
            pin: 'not-a-fingerprint'),
        'Enter the certificate pin as 64 hex characters (colons optional)',
      );
    });
  });

  group('Manual pairing over TLS (THE-191)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      _installInMemorySecureStorage();
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_secureStorageChannel, null);
    });

    testWidgets('manual path persists tls:true and the normalised pin',
        (tester) async {
      await _pumpPairingScreen(tester);

      await tester.enterText(
          find.widgetWithText(TextField, 'Host (IP or hostname)'),
          '192.168.1.10');
      await tester.enterText(find.widgetWithText(TextField, 'Port'), '8788');
      await _fillToken(tester, _token);

      // TLS is off by default — the manual form is a plaintext client until
      // the user says otherwise.
      expect(find.text('Certificate pin (optional)'), findsNothing);
      await _tapVisible(tester, find.byType(PiSwitch));
      await tester.pump();
      expect(find.text('Certificate pin (optional)'), findsOneWidget);

      await tester.enterText(
          find.widgetWithText(TextField, 'Certificate pin (optional)'),
          _pinColonUpper);
      await _tapConnect(tester);

      final hosts = await HostRegistry().getHosts();
      expect(hosts, hasLength(1));
      expect(hosts.single.tls, isTrue);
      expect(hosts.single.certFingerprint, _pin);
      expect(hosts.single.wsUrl, 'wss://192.168.1.10:8788/rpc');
    });

    testWidgets('manual path without TLS still saves ws:// and no pin',
        (tester) async {
      await _pumpPairingScreen(tester);

      await tester.enterText(
          find.widgetWithText(TextField, 'Host (IP or hostname)'),
          '192.168.1.11');
      await _fillToken(tester, _token);
      await _tapConnect(tester);

      final hosted = await HostRegistry().getHosts();
      expect(hosted, hasLength(1));
      expect(hosted.single.tls, isFalse);
      expect(hosted.single.certFingerprint, isNull);
      expect(hosted.single.wsUrl, 'ws://192.168.1.11:8787/rpc');
    });

    testWidgets('TLS with a malformed pin is rejected before saving',
        (tester) async {
      await _pumpPairingScreen(tester);

      await tester.enterText(
          find.widgetWithText(TextField, 'Host (IP or hostname)'),
          '192.168.1.12');
      await _fillToken(tester, _token);
      await _tapVisible(tester, find.byType(PiSwitch));
      await tester.pump();
      await tester.enterText(
          find.widgetWithText(TextField, 'Certificate pin (optional)'), 'zzzz');
      await _tapConnect(tester);

      expect(
        find.text(
            'Enter the certificate pin as 64 hex characters (colons optional)'),
        findsOneWidget,
      );
      expect(await HostRegistry().getHosts(), isEmpty);
    });
  });
}
