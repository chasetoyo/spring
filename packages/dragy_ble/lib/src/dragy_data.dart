import 'dart:typed_data';

import 'package:ubx_gnss/ubx_gnss.dart';

/// One reading from a Dragy, decoded from a UBX-NAV-PVT payload.
///
/// Adds nothing to [GnssReading]: a Dragy streams no accelerometer or gyro
/// data, and its battery level is a separate read.
class DragyData extends GnssReading {
  DragyData._fromView(super.view) : super.fromView(motionOffset: _speedOffset);

  /// Length of a NAV-PVT payload.
  static const int payloadLength = 92;

  /// Ground speed, after the three velocity components at 48–59.
  static const int _speedOffset = 60;

  /// Decodes a NAV-PVT payload, or returns null when [payload] is too short
  /// to be one.
  static DragyData? decode(Uint8List payload) {
    if (payload.length < payloadLength) return null;
    return DragyData._fromView(ByteData.sublistView(payload));
  }
}
