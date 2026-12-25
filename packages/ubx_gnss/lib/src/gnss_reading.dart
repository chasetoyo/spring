import 'dart:typed_data';

/// The location solution status.
///
/// Only three values are named. u-blox defines more, such as dead reckoning,
/// but none of them is a plain satellite fix, so anything else maps to
/// [unknown] rather than being silently read as "no fix".
enum GnssFixStatus {
  none,
  fix2d,
  fix3d,
  unknown;

  static GnssFixStatus fromCode(int code) {
    return switch (code) {
      0 => GnssFixStatus.none,
      2 => GnssFixStatus.fix2d,
      3 => GnssFixStatus.fix3d,
      _ => GnssFixStatus.unknown,
    };
  }
}

/// Bit positions inside the flag bytes.
abstract final class GnssFlags {
  /// Fix Status Flags bit 0 — the receiver considers the fix good.
  static const int fixOk = 0x01;

  /// Lat/Lon Flags bit 0 — **set means the coordinates are invalid.**
  ///
  /// Inverted relative to every other flag here, which is exactly the kind of
  /// thing that gets read backwards.
  static const int coordinatesInvalid = 0x01;

  /// Validity Flags bits 0–2.
  static const int validDate = 0x01;
  static const int validTime = 0x02;
  static const int fullyResolved = 0x04;
}

/// One GNSS fix, in SI-ish units rather than wire units.
///
/// The fields every u-blox based logger reports. A device package extends this
/// with whatever its own message adds, so a consumer can map a fix once.
abstract class GnssReading {
  const GnssReading({
    required this.iTowMs,
    required this.timestampUtc,
    required this.fixStatus,
    required this.fixStatusFlags,
    required this.validityFlags,
    required this.latLonFlags,
    required this.satellites,
    required this.latitude,
    required this.longitude,
    required this.wgsAltitudeM,
    required this.mslAltitudeM,
    required this.horizontalAccuracyM,
    required this.verticalAccuracyM,
    required this.speedMps,
    required this.headingDegrees,
    required this.speedAccuracyMps,
    required this.headingAccuracyDegrees,
    required this.pdop,
  });

  /// Reads the fields a UBX-NAV-PVT payload and its derivatives share.
  ///
  /// The first 48 bytes are identical. After them NAV-PVT carries three
  /// velocity components that RaceBox's message drops, and then both continue
  /// with the same run of fields, so [motionOffset] is the only difference:
  /// where ground speed starts.
  ///
  /// The caller has already checked the payload length.
  GnssReading.fromView(ByteData view, {required int motionOffset})
    : iTowMs = view.getUint32(0, Endian.little),
      timestampUtc = _readTimestamp(view),
      validityFlags = view.getUint8(11),
      fixStatus = GnssFixStatus.fromCode(view.getUint8(20)),
      fixStatusFlags = view.getUint8(21),
      satellites = view.getUint8(23),
      longitude = view.getInt32(24, Endian.little) * 1e-7,
      latitude = view.getInt32(28, Endian.little) * 1e-7,
      wgsAltitudeM = view.getInt32(32, Endian.little) / 1000,
      mslAltitudeM = view.getInt32(36, Endian.little) / 1000,
      horizontalAccuracyM = view.getUint32(40, Endian.little) / 1000,
      verticalAccuracyM = view.getUint32(44, Endian.little) / 1000,
      speedMps = view.getInt32(motionOffset, Endian.little) / 1000,
      headingDegrees = view.getInt32(motionOffset + 4, Endian.little) * 1e-5,
      speedAccuracyMps = view.getUint32(motionOffset + 8, Endian.little) / 1000,
      headingAccuracyDegrees =
          view.getUint32(motionOffset + 12, Endian.little) * 1e-5,
      pdop = view.getUint16(motionOffset + 16, Endian.little) / 100,
      latLonFlags = view.getUint8(motionOffset + 18);

  /// GPS time of week, in milliseconds.
  ///
  /// The device's own clock rather than the phone's, and the right thing to
  /// align samples on when merging with anything else.
  final int iTowMs;

  /// Wall-clock time from the device, or null when the date fields are not
  /// yet valid — which they are not until the receiver has a fix.
  final DateTime? timestampUtc;

  final GnssFixStatus fixStatus;

  /// Raw Fix Status Flags. [hasValidFix] is the reading that matters.
  final int fixStatusFlags;

  /// Raw Validity Flags — date, time and fully-resolved bits.
  final int validityFlags;

  /// Raw Lat/Lon Flags. Bit 0 **set** means the coordinates are invalid.
  final int latLonFlags;

  final int satellites;

  final double latitude;
  final double longitude;

  /// Height above the WGS84 ellipsoid. Not the same datum as [mslAltitudeM],
  /// and the two can differ by tens of metres.
  final double wgsAltitudeM;

  /// Height above mean sea level — the figure that matches a map.
  final double mslAltitudeM;

  final double horizontalAccuracyM;
  final double verticalAccuracyM;

  final double speedMps;
  final double headingDegrees;
  final double speedAccuracyMps;
  final double headingAccuracyDegrees;

  /// Position dilution of precision. Lower is better; usually tracks the
  /// satellite count.
  final double pdop;

  /// Whether the receiver reports a good location solution.
  ///
  /// The spec's own recommendation, and stricter than reading [fixStatus]
  /// alone: a 3D fix **and** the fix-OK bit. A 2D fix has no usable altitude
  /// and is not what a lap timer should trust.
  bool get hasValidFix =>
      fixStatus == GnssFixStatus.fix3d &&
      (fixStatusFlags & GnssFlags.fixOk) != 0;

  /// Whether the coordinates in this packet may be used.
  ///
  /// Separate from [hasValidFix] because the receiver can invalidate the
  /// coordinates on their own flag while still claiming a fix.
  bool get hasValidPosition =>
      hasValidFix && (latLonFlags & GnssFlags.coordinatesInvalid) == 0;

  double get speedMph => speedMps * 2.236936292;

  double get speedKph => speedMps * 3.6;

  static DateTime? _readTimestamp(ByteData view) {
    final int year = view.getUint16(4, Endian.little);
    // Before a fix the date fields read as zeroes or an epoch default, and a
    // timestamp from those is worse than none.
    if (year < 2000 || year > 2200) return null;

    final DateTime whole = DateTime.utc(
      year,
      view.getUint8(6),
      view.getUint8(7),
      view.getUint8(8),
      view.getUint8(9),
      view.getUint8(10),
    );

    // **The second fields alone are not a timestamp for a 25 Hz stream.** They
    // name the second the fix belongs to; `nano` says where inside it, and
    // without that every packet in a second decodes to the same instant. A
    // consumer timing laps then cannot tell twenty-five distinct positions
    // apart, and one that rejects non-advancing timestamps as duplicates
    // throws twenty-four of them away.
    //
    // Signed, and genuinely negative in practice: the receiver rounds the
    // second to nearest, so a fix just before a tick is reported as the next
    // second minus a fraction.
    final int nanos = view.getInt32(16, Endian.little);
    // Documented range is ±1e9. Anything outside it is an unresolved clock
    // rather than a fraction, and shifting the whole second by it would be
    // worse than ignoring it.
    if (nanos <= -1000000000 || nanos >= 1000000000) return whole;

    return whole.add(Duration(microseconds: (nanos / 1000).round()));
  }

  @override
  String toString() =>
      '$runtimeType(${fixStatus.name}, $latitude, $longitude, '
      '${speedMph.toStringAsFixed(1)} mph)';
}
