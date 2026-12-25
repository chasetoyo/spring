import 'dart:typed_data';

import 'package:ble_core/testing.dart';
import 'package:dragy_ble/dragy_ble.dart';
import 'package:flutter_test/flutter_test.dart';

/// The whole-packet example from dragy-ble's PROTOCOL.md, section 5.2.
///
/// Synthetic, not a capture, but written by someone else with its expected
/// values alongside, so it can catch a wrong offset here.
final Uint8List _packet = _hex('''
B5 62 01 07 5C 00 40 E2 01 00 EA 07 0C 12 08 00
00 00 00 00 00 00 00 00 00 00 03 00 00 0C 50 5E
1E 24 60 CA E0 21 00 00 00 00 90 D0 03 00 B0 04
00 00 D0 07 00 00 00 00 00 00 00 00 00 00 00 00
00 00 82 6C 00 00 40 54 89 00 64 00 00 00 40 0D
03 00 55 00 00 00 00 00 00 00 00 00 00 00 00 00
00 00 CA 23
''');

Uint8List _hex(String text) => Uint8List.fromList(<int>[
  for (final String byte in text.trim().split(RegExp(r'\s+')))
    int.parse(byte, radix: 16),
]);

FakeBleConnection _dragy() => FakeBleConnection()
  ..characteristicValues['fd03'] = <int>[0x12, 0x34, 0x99]
  ..characteristicValues['fd04'] = <int>[0x01, 0x54];

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('DragyData', () {
    test('decodes the published example', () {
      final UbxFrame frame = UbxFramer().add(_packet).single;
      expect(frame.isNavPvt, isTrue);
      final DragyData reading = DragyData.decode(frame.payload)!;

      expect(reading.iTowMs, 123456);
      expect(reading.timestampUtc, DateTime.utc(2026, 12, 18, 8));
      expect(reading.fixStatus, GnssFixStatus.fix3d);
      expect(reading.satellites, 12);
      expect(reading.longitude, closeTo(60.597, 1e-6));
      expect(reading.latitude, closeTo(56.838, 1e-6));
      expect(reading.mslAltitudeM, 250);
      expect(reading.horizontalAccuracyM, 1.2);
      expect(reading.verticalAccuracyM, 2);
      expect(reading.speedKph, closeTo(100.0008, 1e-6));
      expect(reading.headingDegrees, closeTo(90, 1e-6));
      expect(reading.speedAccuracyMps, 0.1);
      expect(reading.headingAccuracyDegrees, closeTo(2, 1e-6));
      expect(reading.pdop, 0.85);
      // The example leaves the fix-OK bit clear, so it must not be trusted.
      expect(reading.hasValidFix, isFalse);
    });

    test('needs the fix-OK bit and valid coordinates', () {
      final Uint8List payload = Uint8List.sublistView(_packet, 6, 98);
      final Uint8List good = Uint8List.fromList(payload)..[21] = 0x01;
      expect(DragyData.decode(good)!.hasValidPosition, isTrue);

      final Uint8List invalid = Uint8List.fromList(good)..[78] = 0x01;
      expect(DragyData.decode(invalid)!.hasValidFix, isTrue);
      expect(DragyData.decode(invalid)!.hasValidPosition, isFalse);
    });

    test('rejects a short payload', () {
      expect(DragyData.decode(Uint8List(91)), isNull);
    });
  });

  group('dragyProfile', () {
    test('matches the UBX models only', () {
      bool matches(String name) =>
          dragyProfile.matches(BleDevice(id: 'x', name: name, rssi: -50));

      expect(matches('DRG70-123456'), isTrue);
      expect(matches('DRGPR-123456'), isTrue);
      expect(matches('DRGLT-123456'), isTrue);
      expect(matches('DRG69-123456'), isFalse);
      expect(matches('RaceBox Mini 3241059358'), isFalse);
    });
  });

  group('DragyClient', () {
    test('answers the handshake, then streams split packets', () async {
      final FakeBleConnection link = _dragy();
      final DragyClient client = DragyClient(
        backend: FakeBleBackend()..connections['d'] = link,
        deviceId: 'd',
      );
      final List<DragyData> readings = <DragyData>[];
      client.data.listen(readings.add);
      await client.connect();

      expect(
        link.characteristicWrites.single.characteristicUuid,
        DragyUuids.handshake,
      );
      expect(link.characteristicWrites.single.bytes, <int>[
        0x12,
        0x34,
        0x26,
        0x10,
      ]);

      for (int i = 0; i < _packet.length; i += 20) {
        link.emit(_packet.sublist(i, (i + 20).clamp(0, _packet.length)));
      }
      await _settle();
      expect(readings, hasLength(1));

      await client.dispose();
      expect(link.currentState, BleConnectionState.disconnected);
    });

    test('streams without a handshake when there is no challenge', () async {
      final FakeBleConnection link = FakeBleConnection();
      final DragyClient client = DragyClient.over(link);
      final List<DragyData> readings = <DragyData>[];
      client.data.listen(readings.add);
      await client.connect();
      link.emit(_packet);
      await _settle();

      expect(link.characteristicWrites, isEmpty);
      expect(readings, hasLength(1));
      await client.dispose();
    });

    test('closes the link when the handshake fails', () async {
      final FakeBleConnection link = _dragy()
        ..writeError = BleConnectionException('refused');
      final DragyClient client = DragyClient(
        backend: FakeBleBackend()..connections['d'] = link,
        deviceId: 'd',
      );
      final List<BleConnectionState> states = <BleConnectionState>[];
      client.connectionState.listen(states.add);

      await expectLater(
        client.connect(),
        throwsA(isA<BleConnectionException>()),
      );
      await _settle();
      expect(link.currentState, BleConnectionState.disconnected);
      expect(states, isNot(contains(BleConnectionState.connected)));
      await client.dispose();
    });

    test('rejects a challenge that stays too short', () async {
      final FakeBleConnection link = _dragy()
        ..characteristicValues['fd03'] = <int>[0x12];

      await expectLater(
        unlockDragy(link),
        throwsA(isA<BleConnectionException>()),
      );
      expect(link.reads, hasLength(2));
    });

    test('clients sharing a link run one handshake between them', () async {
      final FakeBleConnection link = _dragy();
      final DragyClient a = DragyClient.over(link);
      final DragyClient b = DragyClient.over(link);
      await Future.wait(<Future<void>>[a.connect(), b.connect()]);
      expect(link.characteristicWrites, hasLength(1));

      await a.dispose();
      expect(link.currentState, BleConnectionState.connected);
      await b.dispose();
    });

    test('a failed handshake can be retried on the same link', () async {
      final FakeBleConnection link = _dragy()
        ..writeError = BleConnectionException('refused');
      final DragyClient client = DragyClient.over(link);
      await expectLater(
        client.connect(),
        throwsA(isA<BleConnectionException>()),
      );

      link.writeError = null;
      await client.connect();
      expect(link.characteristicWrites, hasLength(1));
      await client.dispose();
    });

    test('reads the battery, and ignores an impossible level', () async {
      final FakeBleConnection link = _dragy();
      final DragyClient client = DragyClient.over(link);
      await client.connect();
      expect(await client.readBattery(), 84);

      link.characteristicValues['fd04'] = <int>[0x01, 0xFF];
      expect(await client.readBattery(), isNull);
      await client.dispose();
    });
  });
}
