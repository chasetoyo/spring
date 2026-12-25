import 'dart:typed_data';

import 'package:ubx_gnss/ubx_gnss.dart';

/// Where each field sits inside the 80-byte RaceBox Data Message payload.
///
/// Checked field by field against *RaceBox BLE Protocol Documentation,
/// Revision 8*, and exercised end to end by the golden test built from that
/// document's own captured packet — so a mistake here fails a test rather
/// than producing plausible nonsense on a track day.
///
/// The message is u-blox `UBX-NAV-PVT` with fields removed and others added,
/// which is why the ordering and scaling conventions look familiar.
abstract final class RaceBoxDataOffsets {
  /// Total payload length. A packet of any other size is not this message.
  static const int payloadLength = 80;

  static const int iTow = 0; // U4, ms since GPS week start
  static const int year = 4; // U2
  static const int month = 6; // U1
  static const int day = 7; // U1
  static const int hour = 8; // U1
  static const int minute = 9; // U1
  static const int second = 10; // U1
  static const int validityFlags = 11; // U1 bitfield
  static const int timeAccuracy = 12; // U4, ns
  static const int nanoseconds = 16; // I4
  static const int fixStatus = 20; // U1
  static const int fixStatusFlags = 21; // U1 bitfield
  static const int dateTimeFlags = 22; // U1 bitfield
  static const int numberOfSvs = 23; // U1
  static const int longitude = 24; // I4, 1e-7 degrees
  static const int latitude = 28; // I4, 1e-7 degrees
  static const int wgsAltitude = 32; // I4, mm above the ellipsoid
  static const int mslAltitude = 36; // I4, mm above mean sea level
  static const int horizontalAccuracy = 40; // U4, mm
  static const int verticalAccuracy = 44; // U4, mm
  static const int speed = 48; // I4, mm/s
  static const int heading = 52; // I4, 1e-5 degrees
  static const int speedAccuracy = 56; // U4, mm/s
  static const int headingAccuracy = 60; // U4, 1e-5 degrees
  static const int pdop = 64; // U2, 0.01
  static const int latLonFlags = 66; // U1 bitfield
  static const int batteryStatus = 67; // U1: charging bit + level
  static const int gForceX = 68; // I2, milli-g
  static const int gForceY = 70; // I2
  static const int gForceZ = 72; // I2
  static const int rotationRateX = 74; // I2, centi-degrees/s
  static const int rotationRateY = 76; // I2
  static const int rotationRateZ = 78; // I2
}

/// The shared fix status, under the name this package has always used.
typedef RaceBoxFixStatus = GnssFixStatus;

/// The shared flag bits, under the name this package has always used.
typedef RaceBoxFlags = GnssFlags;

/// One reading from a RaceBox, in SI-ish units rather than wire units.
///
/// Everything is converted at the boundary — millimetres to metres, 1e-7
/// degrees to degrees — so nothing downstream has to remember a scale factor.
class RaceBoxData extends GnssReading {
  const RaceBoxData({
    required super.iTowMs,
    required super.timestampUtc,
    required super.fixStatus,
    required super.fixStatusFlags,
    required super.validityFlags,
    required super.latLonFlags,
    required super.satellites,
    required super.latitude,
    required super.longitude,
    required super.wgsAltitudeM,
    required super.mslAltitudeM,
    required super.horizontalAccuracyM,
    required super.verticalAccuracyM,
    required super.speedMps,
    required super.headingDegrees,
    required super.speedAccuracyMps,
    required super.headingAccuracyDegrees,
    required super.pdop,
    required this.gForceX,
    required this.gForceY,
    required this.gForceZ,
    required this.rotationRateX,
    required this.rotationRateY,
    required this.rotationRateZ,
    required this.batteryByte,
  });

  RaceBoxData._fromView(super.view)
    : gForceX = view.getInt16(RaceBoxDataOffsets.gForceX, Endian.little) / 1000,
      gForceY = view.getInt16(RaceBoxDataOffsets.gForceY, Endian.little) / 1000,
      gForceZ = view.getInt16(RaceBoxDataOffsets.gForceZ, Endian.little) / 1000,
      rotationRateX =
          view.getInt16(RaceBoxDataOffsets.rotationRateX, Endian.little) / 100,
      rotationRateY =
          view.getInt16(RaceBoxDataOffsets.rotationRateY, Endian.little) / 100,
      rotationRateZ =
          view.getInt16(RaceBoxDataOffsets.rotationRateZ, Endian.little) / 100,
      batteryByte = view.getUint8(RaceBoxDataOffsets.batteryStatus),
      super.fromView(motionOffset: RaceBoxDataOffsets.speed);

  /// Decodes a RaceBox Data Message payload, or returns null when [payload]
  /// is not one.
  ///
  /// Null rather than throwing: a short or unexpected payload is a device or
  /// firmware difference, not a programming error, and a 25 Hz stream is the
  /// wrong place to raise exceptions.
  static RaceBoxData? decode(Uint8List payload) {
    if (payload.length < RaceBoxDataOffsets.payloadLength) return null;

    return RaceBoxData._fromView(ByteData.sublistView(payload));
  }

  /// Measured acceleration in g, from the device's own IMU rather than
  /// differentiated from position.
  final double gForceX;
  final double gForceY;
  final double gForceZ;

  /// Degrees per second about each axis.
  final double rotationRateX;
  final double rotationRateY;
  final double rotationRateZ;

  /// The raw battery byte, because it means two different things.
  ///
  /// On a Mini or Mini S it is a charging bit plus a percentage; on a Micro,
  /// which has no battery, it is the input voltage times ten. Decoding it
  /// here would require knowing the model, which a data packet does not carry
  /// — so the raw byte is exposed and [batteryPercent], [isCharging] and
  /// [inputVoltage] each interpret it one way.
  final int batteryByte;

  /// Battery level 0–100, on a Mini or Mini S.
  int get batteryPercent => batteryByte & 0x7F;

  /// Whether the device is charging, on a Mini or Mini S.
  bool get isCharging => (batteryByte & 0x80) != 0;

  /// Supply voltage, on a Micro. `0x79` is 12.1 V.
  double get inputVoltage => batteryByte / 10;
}
