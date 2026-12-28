import 'package:ble_core/ble_core.dart';
import 'package:ble_core/src/flutter_blue_plus_backend.dart'
    show bleFailureFrom;
import 'package:flutter_blue_plus/flutter_blue_plus.dart'
    show ErrorPlatform, FlutterBluePlusException;
import 'package:flutter_test/flutter_test.dart';

bool _asksForPairing(ErrorPlatform platform, String function, int code) =>
    bleFailureFrom(
          FlutterBluePlusException(platform, function, code, 'refused'),
          'Write failed',
        )
        is BlePairingRequiredException;

void main() {
  test('a refusal for want of pairing is told apart from a dead link', () {
    for (final int code in <int>[5, 15, 137]) {
      expect(
        _asksForPairing(ErrorPlatform.android, 'setNotifyValue', code),
        isTrue,
        reason: '$code',
      );
    }
    expect(
      _asksForPairing(ErrorPlatform.apple, 'writeCharacteristic', 15),
      isTrue,
    );
    // 133 is Android's catch-all, and the usual one for out of range.
    expect(_asksForPairing(ErrorPlatform.android, 'connect', 133), isFalse);
    // The plugin's own codes are a different numbering altogether.
    expect(_asksForPairing(ErrorPlatform.fbp, 'connect', 5), isFalse);
  });

  test('iOS code 14 means a cleared pairing only while connecting', () {
    expect(_asksForPairing(ErrorPlatform.apple, 'connect', 14), isTrue);
    expect(
      _asksForPairing(ErrorPlatform.apple, 'writeCharacteristic', 14),
      isFalse,
    );
  });
}
