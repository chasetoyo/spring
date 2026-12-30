import 'package:elm327_obd/elm327_obd.dart';
import 'package:test/test.dart';

import 'support/fake_transport.dart';

void main() {
  late FakeElm327Transport transport;
  late Elm327Client client;

  Future<Elm327Client> connectedClient(Map<String, String> responses) async {
    transport = FakeElm327Transport({
      'ATZ': 'ELM327 v2.0',
      'ATE0': 'OK',
      'ATL0': 'OK',
      'ATH0': 'OK',
      'ATSP0': 'OK',
      ...responses,
    });
    client = Elm327Client(transport);
    await client.connect();
    return client;
  }

  tearDown(() => transport.dispose());

  test('connect runs the default init sequence in order', () async {
    await connectedClient({});
    expect(transport.sentCommands, [
      'ATZ',
      'ATE0',
      'ATL0',
      'ATS0',
      'ATH0',
      'ATSP0',
    ]);
  });

  test('queryPid sends the request and decodes the response', () async {
    final client = await connectedClient({'010C': '41 0C 1A F8'});
    expect(await client.queryPid(StandardPids.engineRpm), 1726);
  });

  test('queryPid throws a typed exception on NO DATA', () async {
    final client = await connectedClient({'010C': 'NO DATA'});
    await expectLater(
      client.queryPid(StandardPids.engineRpm),
      throwsA(isA<Elm327TimeoutException>()),
    );
  });

  test('readDtcs decodes the mode 03 datasheet example', () async {
    final client = await connectedClient({'03': '43 01 33 00 00 00 00'});
    expect(await client.readDtcs(), ['P0133']);
  });

  test(
    'clearDtcs sends mode 04 and does not throw on a plain OK/44 reply',
    () async {
      final client = await connectedClient({
        '04': '44',
        'ATDPN': '0',
        'ATDP': 'AUTO',
      });
      await client.clearDtcs();
      expect(transport.sentCommands, contains('04'));
    },
  );

  test('readVin reassembles the multiline datasheet example', () async {
    final client = await connectedClient({
      '0902':
          '014\r0: 49 02 01 31 44 34\r1: 47 50 30 30 52 35 35\r'
          '2: 42 31 32 33 34 35 36',
    });
    expect(await client.readVin(), '1D4GP00R55B123456');
  });

  test('setProtocol updates currentProtocol from ATDP', () async {
    final client = await connectedClient({
      'ATSP2': 'OK',
      'ATDPN': '2',
      'ATDP': 'SAE J1850 VPW',
    });
    await client.setProtocol(2);
    expect(client.currentProtocol, 'SAE J1850 VPW');
  });

  final boost = CustomPid(
    name: 'Manifold Relative Pressure',
    mode: 0x22,
    pidBytes: [0x11, 0x01],
    unit: 'psi',
    decode: (bytes) => bytes[0] / 10,
    targetHeader: '7E0',
  );
  const customReplies = {
    'ATSH7E0': 'OK',
    'ATSH7DF': 'OK',
    '221101': '62110119',
    '2211011': '62110119',
    '010C': '410C1AF8',
    '010C1': '410C1AF8',
    'ATDPN': '6',
    'ATDP': 'ISO 15765-4 (CAN 11/500)',
  };

  test('the header is set once per run of requests to one ECU', () async {
    final client = await connectedClient(customReplies);
    expect(await client.queryCustomPid(boost), closeTo(2.5, 0.001));
    transport.sentCommands.clear();
    await client.queryCustomPid(boost);
    await client.queryPid(StandardPids.engineRpm);
    await client.queryPid(StandardPids.engineRpm);
    expect(transport.sentCommands, ['2211011', 'ATSH7DF', '010C', '010C1']);
  });

  test('raw commands and trouble codes go to every ECU again', () async {
    final client = await connectedClient({...customReplies, '03': '4300'});
    for (final next in [
      () => client.sendRawCommand('010C'),
      () => client.readDtcs(),
    ]) {
      await client.queryCustomPid(boost);
      transport.sentCommands.clear();
      await next();
      expect(transport.sentCommands.first, 'ATSH7DF');
    }
  });

  test('queries started together keep their own headers', () async {
    final client = await connectedClient(customReplies);
    await client.queryPid(StandardPids.engineRpm);
    transport.sentCommands.clear();
    await Future.wait([
      client.queryCustomPid(boost),
      client.queryPid(StandardPids.engineRpm),
    ]);
    expect(transport.sentCommands, ['ATSH7E0', '221101', 'ATSH7DF', '010C1']);
  });

  test('waits for as many frames as the first reply had', () async {
    final client = await connectedClient({
      '010C': '410C1AF8\r410C1AF8',
      '010C2': '410C1AF8\r410C1AF8',
    });
    await client.queryPid(StandardPids.engineRpm);
    expect(await client.queryPid(StandardPids.engineRpm), 1726);
    expect(transport.sentCommands.last, '010C2');
  });

  test('stops counting on an adapter that refuses it', () async {
    final client = await connectedClient({'010C': '410C1AF8', '010C1': '?'});
    for (var i = 0; i < 6; i++) {
      expect(await client.queryPid(StandardPids.engineRpm), 1726);
    }
    expect(transport.sentCommands.where((c) => c == '010C1').length, 2);
    expect(transport.sentCommands.last, '010C');
  });

  test('connects to an adapter without ATS0', () async {
    final client = await connectedClient({'ATS0': '?', '010C': '41 0C 1A F8'});
    expect(await client.queryPid(StandardPids.engineRpm), 1726);
  });
}
