import 'package:ubx_gnss/ubx_gnss.dart';

import 'dragy_data.dart';
import 'dragy_profile.dart';
import 'dragy_session.dart';

/// A Dragy, streaming fixes once its handshake has been answered.
class DragyClient extends UbxStreamClient<DragyData> {
  DragyClient({
    required super.backend,
    required super.deviceId,
    DeviceProfile? profile,
  }) : super(profile: profile ?? dragyProfile);

  /// Borrows an open link. See [UbxStreamClient.over].
  DragyClient.over(super.connection) : super.over();

  @override
  Future<void> startSession(BleConnection connection) =>
      unlockDragy(connection);

  @override
  DragyData? decode(UbxFrame frame) =>
      frame.isNavPvt ? DragyData.decode(frame.payload) : null;

  /// Battery level 0–100, or null when the device does not report one.
  Future<int?> readBattery() async {
    final BleConnection? link = connection;
    if (link == null) throw BleConnectionException('Dragy is not connected');
    return readDragyBattery(link);
  }
}
