import 'package:elm327_obd/elm327_obd.dart';

/// Manufacturer-specific Mode $21 ("request manufacturer-specific data")
/// PIDs for the Toyota GR86 / Subaru BRZ (Gen 2, 2022+, FA24 engine). The
/// two cars are mechanically identical rebadges of the same platform, so
/// this one catalog is shared by both `toyota.dart` and `subaru.dart`.
///
/// **Provenance:** these are community-reverse-engineered via the Torque
/// app's custom-PID mechanism, not from an official Toyota/Subaru service
/// manual — see the individual PID doc comments for sourcing and
/// confidence level. Verify against your specific vehicle (send the raw
/// request via the demo app's terminal screen and check the response)
/// before relying on these beyond experimentation.
///
/// Oil temperature is deliberately not here. The community request for it
/// (`2101` to header `7E0`) was tried on a BRZ and refused with `7F 21 11`,
/// "service not supported", while the standard
/// [StandardPids.engineOilTemp] (`015C`) answered on the same car.
final gr86Brz2022PidSet = PidSet('Toyota GR86 / Subaru BRZ (Gen 2, 2022+)', [
  // Community source: ft86club.com "OFFICIAL Torque Android app
  // PID/Misc Thread". Formula derived from the fuel tank capacity
  // (13.2 US gal ≈ 50 L): raw byte already reads as a 0-100 percentage
  // (mirrors the standard Mode 01 PID 2F fuel-level formula, just under
  // a manufacturer-specific PID/header instead). Byte offset 10 (0xA)
  // per a separate, independent report of this PID's response layout —
  // **the offset's exact meaning (relative to the raw response vs. the
  // response with the mode/PID echo already stripped, as this library
  // does) isn't confirmed, so this is the least certain PID here.**
  // Not confirmed on Gen 2 (2022+ FA24).
  CustomPid(
    name: 'Fuel Level (manufacturer-specific)',
    mode: 0x21,
    pidBytes: [0x29],
    unit: '%',
    decode: (bytes) => bytes[10].toDouble(),
    targetHeader: '7C0',
  ),
]);
