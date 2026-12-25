import 'package:ble_core/ble_core.dart';

/// The GATT profile a Dragy exposes.
final DeviceProfile dragyProfile = DeviceProfile(
  name: 'Dragy',
  serviceUuid: DragyUuids.service,
  writeCharacteristicUuid: DragyUuids.command,
  notifyCharacteristicUuid: DragyUuids.stream,
  namePattern: dragyNamePattern,
);

/// Matches the advertised name, e.g. `DRG70-xxxxxx`.
///
/// `DRGPR` is the Pro and `DRGLT` the Lite, though a unit sold as a Pro has
/// also been seen advertising `DRG70`. The older `DRG69` is left out on
/// purpose: it streams ASCII, which this package does not decode.
final RegExp dragyNamePattern = RegExp(
  r'^DRG(?:70|PR|LT)',
  caseSensitive: false,
);

/// The attributes this package touches on a Dragy.
abstract final class DragyUuids {
  static const String service = '0000fd00-0000-1000-8000-00805f9b34fb';

  /// UBX commands, host to device.
  static const String command = '0000fd01-0000-1000-8000-00805f9b34fb';

  /// The UBX stream, device to host.
  static const String stream = '0000fd02-0000-1000-8000-00805f9b34fb';

  static const String handshake = '0000fd03-0000-1000-8000-00805f9b34fb';
  static const String status = '0000fd04-0000-1000-8000-00805f9b34fb';
}
