import 'package:ubx_gnss/ubx_gnss.dart';

import 'racebox_data.dart';
import 'racebox_profile.dart';

/// A RaceBox, streaming a packet ~25 times a second.
///
/// There is no init handshake: live data is on by default, so subscribing to
/// notifications *is* the setup.
class RaceBoxClient extends UbxStreamClient<RaceBoxData> {
  RaceBoxClient({
    required super.backend,
    required super.deviceId,
    // Nullable rather than defaulted: the profile carries a RegExp, which can
    // never be a constant, and only constants may be default values.
    DeviceProfile? profile,
  }) : super(profile: profile ?? raceBoxProfile);

  /// Borrows an open link. See [UbxStreamClient.over].
  RaceBoxClient.over(super.connection) : super.over();

  @override
  RaceBoxData? decode(UbxFrame frame) =>
      frame.isRaceBoxData ? RaceBoxData.decode(frame.payload) : null;
}
