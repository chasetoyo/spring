import 'package:elm327_obd_vehicle_pids/subaru.dart';
import 'package:elm327_obd_vehicle_pids/toyota.dart';
import 'package:test/test.dart';

void main() {
  test(
    'toyota and subaru profiles for the Gen 2 platform share one PidSet',
    () {
      expect(
        identical(toyotaProfiles.first.pidSet, subaruProfiles.first.pidSet),
        isTrue,
      );
    },
  );

  test('oil temperature is left to the standard PID', () {
    // A BRZ refused the manufacturer request and answered 015C.
    for (final profile in [toyotaProfiles.first, subaruProfiles.first]) {
      expect(profile.pidSet.pids.map((p) => p.requestHex), ['2129']);
      expect(profile.pidDefinitions, isEmpty);
    }
  });

  test('fuel level builds a mode 21 request with header 7C0', () {
    final pidSet = toyotaProfiles.first.pidSet;
    final fuelLevel = pidSet.pids.firstWhere(
      (p) => p.name == 'Fuel Level (manufacturer-specific)',
    );
    expect(fuelLevel.mode, 0x21);
    expect(fuelLevel.requestHex, '2129');
    expect(fuelLevel.targetHeader, '7C0');
  });
}
