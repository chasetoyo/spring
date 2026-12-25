import 'package:ble_core/ble_core.dart';

import 'dragy_profile.dart';

/// Handshakes already run, by link, so clients sharing a link share one.
final Expando<Future<void>> _unlocked = Expando<Future<void>>();

/// Answers the challenge a Dragy withholds its stream behind.
///
/// Needed once per link, and safe to call again on the same one. `DragyClient`
/// does this itself; it is public for a consumer that reads the link directly.
///
/// Does nothing when the device has no readable challenge. Sources disagree
/// on whether a Lite has one, so the device is asked rather than its model.
Future<void> unlockDragy(BleConnection connection) =>
    _unlocked[connection] ??= _unlock(connection);

Future<void> _unlock(BleConnection connection) async {
  try {
    List<int>? challenge = await _readChallenge(connection);
    // The vendor's app also reads a second time when the first comes up short.
    if (challenge != null && challenge.length < 2) {
      challenge = await _readChallenge(connection);
    }
    if (challenge == null) return;
    if (challenge.length < 2) {
      throw BleConnectionException(
        'Dragy ${connection.deviceId} sent no handshake challenge',
      );
    }

    final int a = challenge[0];
    final int b = challenge[1];
    await connection.writeCharacteristic(
      serviceUuid: DragyUuids.service,
      characteristicUuid: DragyUuids.handshake,
      bytes: <int>[a, b, a ^ b, a & b],
    );
  } catch (_) {
    // A failed attempt must not answer for the next one.
    _unlocked[connection] = null;
    rethrow;
  }
}

Future<List<int>?> _readChallenge(BleConnection connection) =>
    connection.readCharacteristic(
      serviceUuid: DragyUuids.service,
      characteristicUuid: DragyUuids.handshake,
    );

/// Battery level 0–100, or null when the device does not report a usable one.
///
/// A separate read because the stream does not carry it, unlike a RaceBox.
Future<int?> readDragyBattery(BleConnection connection) async {
  final List<int>? status = await connection.readCharacteristic(
    serviceUuid: DragyUuids.service,
    characteristicUuid: DragyUuids.status,
  );
  if (status == null || status.length < 2 || status[1] > 100) return null;
  return status[1];
}
