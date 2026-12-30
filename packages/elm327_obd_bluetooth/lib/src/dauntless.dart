import 'package:ble_core/ble_core.dart';
import 'package:elm327_obd/elm327_obd.dart';

import 'bluetooth_transport.dart';

/// The GATT profile of a DauntlessOBD by Dauntless Devices LLC.
///
/// An ELM327 on the usual `FFF0` port, with its own `DD` and `DI` commands
/// beside the `AT` set. Two things set it apart from a generic adapter: it
/// stays silent until the phone has been paired with it, which takes a press
/// of the button on the device, and it has faster modes that are off until
/// asked for. See [startDauntlessSession].
///
/// Follows the vendor's published documentation and has not been tested on a
/// device: https://dauntlessdevices.com/support/dauntlessobd-developer-api-info/
final DeviceProfile dauntlessProfile = DeviceProfile(
  name: 'DauntlessOBD',
  serviceUuid: elm327Profile.serviceUuid,
  writeCharacteristicUuid: elm327Profile.writeCharacteristicUuid,
  notifyCharacteristicUuid: elm327Profile.notifyCharacteristicUuid,
  namePattern: dauntlessNamePattern,
  highPriority: true,
  // Writes stay acknowledged: an unpaired device refuses them, and only an
  // acknowledged write reports that.
);

/// Matches the advertised name, e.g. `DauntlessOBD_1A2B3C`.
///
/// The suffix is the end of the serial number, so it names the same unit on
/// Android and iOS where a platform id does not. The optional `+` is the
/// second model the vendor has announced.
final RegExp dauntlessNamePattern = RegExp(
  r'^DauntlessOBD\+?_(?<serial>[0-9a-z]{6})$',
  caseSensitive: false,
);

/// The end of the serial number from an advertised name, upper-cased, or null
/// when it is not a DauntlessOBD.
String? dauntlessSerialFrom(String advertisedName) => dauntlessNamePattern
    .firstMatch(advertisedName.trim())
    ?.namedGroup('serial')
    ?.toUpperCase();

/// Turns on the DauntlessOBD's faster modes, for this session only.
///
/// Call it after [Elm327Client.connect], whose reset clears both. Neither is
/// written to the device: `DD ACCEL` without the `T` would be, and would then
/// apply to every other app the driver uses.
///
/// A refusal is ignored. Older firmware lacks one or both, and the adapter
/// works without them.
Future<void> startDauntlessSession(Elm327Client client) async {
  for (final String command in const <String>['DD LEFAST 1', 'DD ACCEL T 1']) {
    try {
      await client.sendRawCommand(command);
    } on Elm327Exception {
      // Still a working ELM327 without it.
    }
  }
}
