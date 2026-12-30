import 'package:ble_core/testing.dart';
import 'package:elm327_obd_bluetooth/elm327_obd_bluetooth.dart';
import 'package:flutter_test/flutter_test.dart';

/// Connects with [profile], answering every command with [reply], and returns
/// what was sent.
Future<List<String>> _connect(
  DeviceProfile profile, {
  String Function(String command)? reply,
}) async {
  final FakeBleConnection connection = FakeBleConnection(deviceId: 'adapter-1');
  final FakeBleBackend backend = FakeBleBackend()
    ..connections['adapter-1'] = connection;
  final Elm327BleClient client = Elm327BleClient(
    backend: backend,
    deviceId: 'adapter-1',
    profile: profile,
  );
  addTearDown(client.dispose);

  bool connected = false;
  final Future<void> connecting = client.connect().then(
    (_) => connected = true,
  );
  int answered = 0;
  for (int i = 0; i < 50 && !connected; i++) {
    await Future<void>.delayed(Duration.zero);
    if (connection.written.length == answered) continue;
    final String command = _asCommand(connection.written[answered++]);
    connection.emit('${reply?.call(command) ?? 'OK'}\r\r>'.codeUnits);
  }
  await connecting;
  return connection.written.map(_asCommand).toList();
}

String _asCommand(List<int> bytes) => String.fromCharCodes(bytes).trim();

void main() {
  test('the serial comes out of the advertised name', () {
    expect(dauntlessSerialFrom('DauntlessOBD_1a2B3c'), '1A2B3C');
    expect(dauntlessSerialFrom('DauntlessOBD+_1A2B3C'), '1A2B3C');
    for (final String other in <String>[
      'OBDII',
      'VEEPEAK',
      'DauntlessOBD',
      'DauntlessOBD_12',
      '',
    ]) {
      expect(dauntlessSerialFrom(other), isNull, reason: other);
    }
  });

  test('a scan on the profile takes it and leaves generic adapters', () {
    BleDevice named(String name) => BleDevice(
      id: 'adapter-1',
      name: name,
      rssi: -60,
      serviceUuids: const <String>['fff0'],
    );
    expect(dauntlessProfile.matches(named('DauntlessOBD_1A2B3C')), isTrue);
    expect(dauntlessProfile.matches(named('OBDII')), isFalse);
  });

  test('the faster modes go on after the reset that would clear them, '
      'and are never stored', () async {
    final List<String> sent = await _connect(dauntlessProfile);
    expect(sent.first, 'ATZ');
    expect(sent.sublist(6), <String>['DD LEFAST 1', 'DD ACCEL T 1']);
  });

  test('firmware without the faster modes still connects', () async {
    final List<String> sent = await _connect(
      dauntlessProfile,
      reply: (String command) => command.startsWith('DD') ? '?' : 'OK',
    );
    expect(sent, contains('DD ACCEL T 1'));
  });

  test('a generic adapter is sent no Dauntless commands', () async {
    final List<String> sent = await _connect(elm327Profile);
    expect(sent.where((String c) => c.startsWith('DD')), isEmpty);
  });
}
