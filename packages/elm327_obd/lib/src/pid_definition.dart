import 'custom_pid.dart';
import 'errors.dart';
import 'obd_request.dart';
import 'pid.dart';

/// A PID described entirely by data, so it can be stored, edited and shipped
/// across a process boundary.
///
/// [Pid] and [CustomPid] both carry a [PidDecoder] closure, which is fine for
/// a catalogue compiled into an app and impossible for one a user types in — a
/// function does not survive JSON. This describes the decode instead:
///
/// ```text
/// raw   = big-endian integer over the first [byteCount] data bytes
/// value = raw * scale + offset
/// ```
///
/// That shape covers essentially every PID published on a forum or in a
/// manufacturer table: engine RPM is `scale: 0.25`, coolant temperature is
/// `offset: -40`, a throttle percentage is `scale: 100 / 255`, and a boost PID
/// quoted as `(A*256+B)/8 - 48` is `byteCount: 2, scale: 0.125, offset: -48`.
///
/// It deliberately cannot express bitfields or piecewise formulas. Supporting
/// those means shipping an expression parser, and a parser turns a typo in a
/// settings field into a failure in the middle of a recorded session.
class PidDefinition {
  const PidDefinition({
    required this.name,
    required this.unit,
    required this.mode,
    required this.pidBytes,
    this.byteCount = 1,
    this.signed = false,
    this.scale = 1,
    this.offset = 0,
    this.header,
    this.minInterval = Duration.zero,
    this.sharedOnly = false,
    this.alternatePidBytes,
  });

  factory PidDefinition.fromJson(Map<String, Object?> json) {
    return PidDefinition(
      name: json['name']! as String,
      unit: (json['unit'] as String?) ?? '',
      mode: (json['mode'] as num).toInt(),
      pidBytes: parsePidHex(json['pid']! as String),
      byteCount: (json['bytes'] as num?)?.toInt() ?? 1,
      signed: (json['signed'] as bool?) ?? false,
      scale: (json['scale'] as num?)?.toDouble() ?? 1,
      offset: (json['offset'] as num?)?.toDouble() ?? 0,
      header: json['header'] as String?,
      minInterval: Duration(
        milliseconds: (json['min_interval_ms'] as num?)?.toInt() ?? 0,
      ),
      sharedOnly: (json['shared_only'] as bool?) ?? false,
      alternatePidBytes: switch (json['alternate_pid']) {
        final String hex => parsePidHex(hex),
        _ => null,
      },
    );
  }

  /// Doubles as the exported channel name, so it is written the way it should
  /// read in a column header rather than as an identifier.
  final String name;
  final String unit;
  final int mode;

  /// The PID itself, one byte for a standard Mode 01 request and typically two
  /// for a manufacturer-specific Mode 22 one.
  final List<int> pidBytes;

  /// How many response bytes make up the value.
  final int byteCount;

  /// Whether those bytes are two's-complement. Rare, but a handful of
  /// temperature and trim PIDs need it, and reading one unsigned turns a small
  /// negative into a very large positive rather than failing visibly.
  final bool signed;

  final double scale;
  final double offset;

  /// `ATSH` target for a physically-addressed PID, or null to leave the
  /// protocol's functional header alone.
  final String? header;

  /// The floor on this channel's polling period.
  ///
  /// An ELM327 answers one command at a time, so every channel in the rotation
  /// costs every other channel. Coolant temperature moves over minutes and
  /// does not deserve the same share of a slow link as throttle position.
  final Duration minInterval;

  /// Whether this is only worth polling when it can share a request.
  ///
  /// `PidPoller` leaves it out on a link where every channel costs a request
  /// of its own, so adding it never slows the channels that matter more. A
  /// poller given nothing else still polls it.
  final bool sharedOnly;

  /// A second PID that carries the same value in the same form, for the few
  /// readings the standard lets a car report under either. `PidPoller` turns
  /// to it when the vehicle refuses [pidBytes].
  final List<int>? alternatePidBytes;

  /// This channel read through [alternatePidBytes], or null without one.
  PidDefinition? get alternate => switch (alternatePidBytes) {
    final List<int> bytes => PidDefinition(
      name: name,
      unit: unit,
      mode: mode,
      pidBytes: bytes,
      byteCount: byteCount,
      signed: signed,
      scale: scale,
      offset: offset,
      header: header,
      minInterval: minInterval,
      sharedOnly: sharedOnly,
    ),
    null => null,
  };

  /// How many data bytes a vehicle sends for this PID, or null when it cannot
  /// share a request.
  ///
  /// A combined reply is one run of bytes with nothing between the values, so
  /// a PID can only be in one if its full width is known. That is the width
  /// the standard gives it, not [byteCount], which may read just part of it.
  int? get sharedWidth {
    if (mode != 0x01 || pidBytes.length != 1 || header != null) return null;
    final width = _mode01Widths[pidBytes.single];
    return width != null && byteCount <= width ? width : null;
  }

  /// The hex the adapter is actually sent, e.g. `'010C'`.
  String get requestHex => buildObdRequest(mode, pidBytes);

  /// Whether this has to go through [Elm327Client.queryCustomPid].
  ///
  /// A single-byte PID with no header override is better served by
  /// [Elm327Client.queryPid], which also checks the PID echo in the reply and
  /// so catches a response that belongs to a different request.
  bool get needsCustomQuery => pidBytes.length != 1 || header != null;

  /// Turns response bytes — mode and PID echo already stripped — into a value.
  num decodeBytes(List<int> bytes) {
    if (bytes.length < byteCount) {
      throw Elm327ProtocolException(
        '$name: expected $byteCount data byte(s), got ${bytes.length}',
      );
    }

    var raw = 0;
    for (var i = 0; i < byteCount; i++) {
      raw = (raw << 8) | (bytes[i] & 0xFF);
    }

    if (signed) {
      final signBit = 1 << (byteCount * 8 - 1);
      if ((raw & signBit) != 0) raw -= signBit << 1;
    }

    return raw * scale + offset;
  }

  Pid toPid() {
    if (pidBytes.length != 1) {
      throw ArgumentError('$name: toPid needs a single-byte PID');
    }
    return Pid(
      name: name,
      mode: mode,
      pid: pidBytes.single,
      unit: unit,
      decode: decodeBytes,
    );
  }

  CustomPid toCustomPid() => CustomPid(
    name: name,
    mode: mode,
    pidBytes: pidBytes,
    unit: unit,
    decode: decodeBytes,
    targetHeader: header,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'unit': unit,
    'mode': mode,
    'pid': formatPidHex(pidBytes),
    'bytes': byteCount,
    'signed': signed,
    'scale': scale,
    'offset': offset,
    if (header != null) 'header': header,
    'min_interval_ms': minInterval.inMilliseconds,
    if (sharedOnly) 'shared_only': true,
    if (alternatePidBytes case final bytes?)
      'alternate_pid': formatPidHex(bytes),
  };

  PidDefinition copyWith({String? name, Duration? minInterval}) {
    return PidDefinition(
      name: name ?? this.name,
      unit: unit,
      mode: mode,
      pidBytes: pidBytes,
      byteCount: byteCount,
      signed: signed,
      scale: scale,
      offset: offset,
      header: header,
      minInterval: minInterval ?? this.minInterval,
      sharedOnly: sharedOnly,
      alternatePidBytes: alternatePidBytes,
    );
  }

  @override
  String toString() => 'PidDefinition($name, $requestHex)';

  /// The Mode 01 channels a consumer app can offer for any OBD-II vehicle.
  ///
  /// The same set as [StandardPids], restated declaratively so a standard
  /// channel and a hand-entered one travel the same code path — there is no
  /// second decoder to keep in step.
  static const List<PidDefinition> standardCatalogue = <PidDefinition>[
    PidDefinition(
      name: 'Engine RPM',
      unit: 'rpm',
      mode: 0x01,
      pidBytes: <int>[0x0C],
      byteCount: 2,
      scale: 0.25,
    ),
    PidDefinition(
      name: 'Throttle (%)',
      unit: '%',
      mode: 0x01,
      pidBytes: <int>[0x11],
      scale: 100 / 255,
    ),
    PidDefinition(
      name: 'Engine Load (%)',
      unit: '%',
      mode: 0x01,
      pidBytes: <int>[0x04],
      scale: 100 / 255,
    ),
    PidDefinition(
      name: 'MAF (g/s)',
      unit: 'g/s',
      mode: 0x01,
      pidBytes: <int>[0x10],
      byteCount: 2,
      scale: 0.01,
    ),
    // Slow channels. These move over minutes, and every request one makes is a
    // request throttle position does not get.
    PidDefinition(
      name: 'Coolant Temp (C)',
      unit: 'C',
      mode: 0x01,
      pidBytes: <int>[0x05],
      offset: -40,
      minInterval: Duration(seconds: 5),
    ),
    PidDefinition(
      name: 'Intake Air Temp (C)',
      unit: 'C',
      mode: 0x01,
      pidBytes: <int>[0x0F],
      offset: -40,
      minInterval: Duration(seconds: 5),
    ),
    // Not every car implements this one; PidPoller retires it on those that
    // do not.
    PidDefinition(
      name: 'Engine Oil Temperature',
      unit: 'C',
      mode: 0x01,
      pidBytes: <int>[0x5C],
      offset: -40,
      minInterval: Duration(seconds: 5),
    ),
    PidDefinition(
      name: 'Fuel Level (%)',
      unit: '%',
      mode: 0x01,
      pidBytes: <int>[0x2F],
      scale: 100 / 255,
      minInterval: Duration(seconds: 30),
    ),
    // Extras, polled only where a request can carry several channels at once.
    PidDefinition(
      name: 'Accelerator Pedal (%)',
      unit: '%',
      mode: 0x01,
      pidBytes: <int>[0x49],
      scale: 100 / 255,
      sharedOnly: true,
    ),
    // A share of the reference torque below. The two and engine speed give power.
    PidDefinition(
      name: 'Engine Torque (%)',
      unit: '%',
      mode: 0x01,
      pidBytes: <int>[0x62],
      offset: -125,
      sharedOnly: true,
    ),
    PidDefinition(
      name: 'Reference Torque (Nm)',
      unit: 'Nm',
      mode: 0x01,
      pidBytes: <int>[0x63],
      byteCount: 2,
      minInterval: Duration(seconds: 30),
      sharedOnly: true,
    ),
    // A second request's worth, read a few times a second so that RPM and
    // throttle keep most of the link.
    PidDefinition(
      name: 'Timing Advance (deg)',
      unit: 'deg',
      mode: 0x01,
      pidBytes: <int>[0x0E],
      scale: 0.5,
      offset: -64,
      minInterval: Duration(milliseconds: 250),
      sharedOnly: true,
    ),
    PidDefinition(
      name: 'Manifold Pressure (kPa)',
      unit: 'kPa',
      mode: 0x01,
      pidBytes: <int>[0x0B],
      minInterval: Duration(milliseconds: 250),
      sharedOnly: true,
    ),
    // Both ratios arrive as lambda, scaled here for petrol: 1.0 is 14.7.
    PidDefinition(
      name: 'Air-Fuel Ratio',
      unit: '',
      mode: 0x01,
      pidBytes: <int>[0x24],
      alternatePidBytes: <int>[0x34],
      byteCount: 2,
      scale: 14.7 * 2 / 65536,
      minInterval: Duration(milliseconds: 250),
      sharedOnly: true,
    ),
    PidDefinition(
      name: 'Target Air-Fuel Ratio',
      unit: '',
      mode: 0x01,
      pidBytes: <int>[0x44],
      byteCount: 2,
      scale: 14.7 * 2 / 65536,
      minInterval: Duration(milliseconds: 250),
      sharedOnly: true,
    ),
    PidDefinition(
      name: 'Short Fuel Trim Bank 1 (%)',
      unit: '%',
      mode: 0x01,
      pidBytes: <int>[0x06],
      scale: 100 / 128,
      offset: -100,
      minInterval: Duration(milliseconds: 500),
      sharedOnly: true,
    ),
    PidDefinition(
      name: 'Long Fuel Trim Bank 1 (%)',
      unit: '%',
      mode: 0x01,
      pidBytes: <int>[0x07],
      scale: 100 / 128,
      offset: -100,
      minInterval: Duration(seconds: 5),
      sharedOnly: true,
    ),
    PidDefinition(
      name: 'Battery Voltage (V)',
      unit: 'V',
      mode: 0x01,
      pidBytes: <int>[0x42],
      byteCount: 2,
      scale: 0.001,
      minInterval: Duration(seconds: 10),
      sharedOnly: true,
    ),
    PidDefinition(
      name: 'Outside Air Temp (C)',
      unit: 'C',
      mode: 0x01,
      pidBytes: <int>[0x46],
      offset: -40,
      minInterval: Duration(seconds: 30),
      sharedOnly: true,
    ),
    PidDefinition(
      name: 'Barometric Pressure (kPa)',
      unit: 'kPa',
      mode: 0x01,
      pidBytes: <int>[0x33],
      minInterval: Duration(seconds: 30),
      sharedOnly: true,
    ),
    // Present so it can be enabled deliberately, absent from [defaultSelection]
    // because GPS measures road speed better than the drivetrain reports it.
    PidDefinition(
      name: 'Vehicle Speed (km/h)',
      unit: 'km/h',
      mode: 0x01,
      pidBytes: <int>[0x0D],
      minInterval: Duration(seconds: 1),
    ),
  ];

  /// What to poll when nobody has chosen.
  static List<PidDefinition> get defaultSelection => standardCatalogue
      .where((d) => d.name != 'Vehicle Speed (km/h)')
      .toList(growable: false);
}

/// Parses `'221E1C'` into `[0x22, 0x1E, 0x1C]`… minus the mode, which is
/// stored separately — so this takes only the PID digits, e.g. `'1E1C'`.
List<int> parsePidHex(String hex) {
  final cleaned = hex.replaceAll(RegExp(r'[\s:]'), '');
  if (cleaned.isEmpty || cleaned.length.isOdd) {
    throw FormatException('PID must be whole bytes of hex', hex);
  }
  final bytes = <int>[];
  for (var i = 0; i < cleaned.length; i += 2) {
    final byte = int.tryParse(cleaned.substring(i, i + 2), radix: 16);
    if (byte == null) throw FormatException('Not hex', hex, i);
    bytes.add(byte);
  }
  return bytes;
}

String formatPidHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join();

/// Data bytes per Mode 01 PID, from SAE J1979. PIDs that are missing here are
/// polled one at a time.
const Map<int, int> _mode01Widths = <int, int>{
  0x04: 1, // Engine load
  0x05: 1, // Coolant temperature
  0x06: 1, 0x07: 1, 0x08: 1, 0x09: 1, // Fuel trims
  0x0A: 1, // Fuel pressure
  0x0B: 1, // Manifold pressure
  0x0C: 2, // Engine speed
  0x0D: 1, // Vehicle speed
  0x0E: 1, // Timing advance
  0x0F: 1, // Intake air temperature
  0x10: 2, // Mass air flow
  0x11: 1, // Throttle position
  0x1F: 2, // Run time
  0x23: 2, // Fuel rail pressure
  0x24: 4, // Air-fuel sensor 1, with voltage
  0x2C: 1, 0x2D: 1, 0x2E: 1, // EGR and purge
  0x2F: 1, // Fuel level
  0x33: 1, // Barometric pressure
  0x34: 4, // Air-fuel sensor 1, with current
  0x3C: 2, 0x3D: 2, 0x3E: 2, 0x3F: 2, // Catalyst temperatures
  0x42: 2, // Module voltage
  0x43: 2, // Absolute load
  0x44: 2, // Commanded equivalence ratio
  0x45: 1, // Relative throttle position
  0x46: 1, // Ambient air temperature
  0x47: 1, 0x48: 1, 0x49: 1, 0x4A: 1, 0x4B: 1, 0x4C: 1, // Throttle and pedal
  0x52: 1, // Ethanol
  0x5A: 1, // Relative pedal position
  0x5C: 1, // Oil temperature
  0x5E: 2, // Fuel rate
  0x61: 1, 0x62: 1, // Demanded and actual torque
  0x63: 2, // Reference torque
};
