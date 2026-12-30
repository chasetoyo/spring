import 'dart:async';
import 'dart:math';

import 'package:elm327_obd/elm327_obd.dart';
import 'package:test/test.dart';

/// How an adapter or vehicle can mishandle a request for several PIDs.
enum Combining { works, singleFrameOnly, firstPidOnly, refused }

/// A CAN car behind an ELM327, on a clock that moves [roundTrip] per request.
class SimulatedCar implements Elm327Transport {
  SimulatedCar({
    this.combining = Combining.works,
    this.protocol = '6',
    this.missing = const {},
  });

  static const roundTrip = Duration(milliseconds: 100);

  final Combining combining;
  final String protocol;
  final Set<int> missing;

  DateTime now = DateTime.utc(2026, 12, 28);
  final requests = <String>[];
  final _output = StreamController<List<int>>.broadcast();

  @override
  Stream<List<int>> get input => _output.stream;

  @override
  Future<void> write(List<int> bytes) async {
    final command = String.fromCharCodes(bytes.where((b) => b != 0x0D));
    _output.add([..._answer(command).codeUnits, 0x0D, 0x3E]);
  }

  String _answer(String command) {
    if (command == 'ATDPN') return 'A$protocol';
    if (command.startsWith('AT')) return 'OK';
    // An odd digit at the end is the number of frames to wait for.
    if (command.length.isOdd) {
      command = command.substring(0, command.length - 1);
    }
    requests.add(command);
    now = now.add(roundTrip);

    var pids = parsePidHex(command.substring(2));
    if (pids.length > 1) {
      if (combining == Combining.refused) return 'NO DATA';
      if (combining == Combining.firstPidOnly) pids = [pids.first];
    }
    final reply = <int>[0x41];
    for (final pid in pids) {
      if (missing.contains(pid)) continue;
      reply.addAll([pid, ...List.filled(_width(pid), 0x40)]);
    }
    if (reply.length == 1) return 'NO DATA';
    if (reply.length <= 7) return _hex(reply);
    if (combining == Combining.singleFrameOnly) return 'CAN ERROR';
    return multiline(reply);
  }

  static int _width(int pid) => PidDefinition.standardCatalogue
      .expand((d) => [d, ?d.alternate])
      .firstWhere((d) => d.pidBytes.single == pid)
      .sharedWidth!;
}

String _hex(List<int> bytes) => bytes
    .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
    .join(' ');

/// An ISO-TP reply the way an ELM327 prints it with headers off.
String multiline(List<int> reply) {
  final padded = [...reply];
  while ((padded.length - 6) % 7 != 0) {
    padded.add(0x55);
  }
  final lines = [
    reply.length.toRadixString(16).padLeft(3, '0').toUpperCase(),
    '0: ${_hex(padded.sublist(0, 6))}',
  ];
  for (var i = 6; i < padded.length; i += 7) {
    final n = ((i - 6) ~/ 7 + 1) % 16;
    lines.add(
      '${n.toRadixString(16).toUpperCase()}: '
      '${_hex(padded.sublist(i, min(i + 7, padded.length)))}',
    );
  }
  return lines.join('\r');
}

PidDefinition named(String name) =>
    PidDefinition.standardCatalogue.firstWhere((d) => d.name == name);

void main() {
  /// Polls [definitions] for a simulated minute.
  Future<({Map<String, int> counts, PidPoller poller})> pollForAMinute(
    SimulatedCar car,
    List<PidDefinition> definitions,
  ) async {
    final client = Elm327Client(car);
    await client.connect();
    final poller = PidPoller(
      client: client,
      definitions: definitions,
      idleDelay: Duration.zero,
      now: () => car.now,
    );
    final end = car.now.add(const Duration(minutes: 1));
    final counts = <String, int>{};
    await for (final reading in poller.readings()) {
      counts.update(reading.name, (n) => n + 1, ifAbsent: () => 1);
      if (!car.now.isBefore(end)) poller.stop();
    }
    return (counts: counts, poller: poller);
  }

  final everything = PidDefinition.defaultSelection;
  final withoutExtras = everything.where((d) => !d.sharedOnly).toList();
  const fast = ['Engine RPM', 'Throttle (%)', 'Engine Load (%)', 'MAF (g/s)'];

  /// What the fast channels got when every channel cost its own request.
  Future<int> fewestFastReadingsBefore() async {
    final run = await pollForAMinute(
      SimulatedCar(combining: Combining.refused, protocol: '3'),
      withoutExtras,
    );
    return fast.map((name) => run.counts[name]!).reduce(min);
  }

  group('PidPoller', () {
    test(
      'reads every channel, with the fast ones fresher than before',
      () async {
        final before = await fewestFastReadingsBefore();
        final run = await pollForAMinute(SimulatedCar(), everything);

        expect(run.counts.keys, unorderedEquals(everything.map((d) => d.name)));
        expect(run.poller.skipped, isEmpty);
        for (final name in fast) {
          expect(run.counts[name], greaterThan(before * 2), reason: name);
        }
      },
    );

    for (final (car, why) in [
      (SimulatedCar(combining: Combining.refused), 'a refusal'),
      (SimulatedCar(combining: Combining.firstPidOnly), 'a partial answer'),
      (SimulatedCar(protocol: '3'), 'a protocol that is not CAN'),
    ]) {
      test('falls back to one at a time after $why', () async {
        final before = await fewestFastReadingsBefore();
        final run = await pollForAMinute(car, everything);

        expect(run.poller.retired, isEmpty);
        expect(run.poller.skipped, everything.where((d) => d.sharedOnly));
        for (final name in fast) {
          // The trial itself costs a few requests, once.
          expect(run.counts[name], greaterThanOrEqualTo(before - 8));
        }
        final late = car.requests.skip(car.requests.length ~/ 2);
        expect(late.every((r) => r.length == 4), isTrue);
      });
    }

    test('settles for single-frame replies when longer ones fail', () async {
      final before = await fewestFastReadingsBefore();
      final car = SimulatedCar(combining: Combining.singleFrameOnly);
      final run = await pollForAMinute(car, everything);

      expect(run.counts.keys, unorderedEquals(everything.map((d) => d.name)));
      for (final name in fast) {
        expect(run.counts[name], greaterThanOrEqualTo(before), reason: name);
      }
      final late = car.requests.skip(car.requests.length ~/ 2);
      expect(late.any((r) => r.length > 4), isTrue);
    });

    test(
      'a PID the car lacks does not cost the others their sharing',
      () async {
        final car = SimulatedCar(missing: {0x10, 0x5C});
        final run = await pollForAMinute(car, everything);

        expect(run.poller.retired.map((d) => d.name), [
          'MAF (g/s)',
          'Engine Oil Temperature',
        ]);
        expect(run.poller.skipped, isEmpty);
        expect(car.requests.last.length, greaterThan(4));
      },
    );

    test(
      'turns to the other air-fuel request when the first is refused',
      () async {
        final car = SimulatedCar(missing: {0x24});
        final run = await pollForAMinute(car, everything);

        expect(run.poller.retired, isEmpty);
        expect(run.counts['Air-Fuel Ratio'], greaterThan(100));

        final neither = SimulatedCar(missing: {0x24, 0x34});
        final without = await pollForAMinute(neither, everything);
        expect(without.poller.retired.map((d) => d.name), ['Air-Fuel Ratio']);
      },
    );

    test('an extra polled by itself is never left out', () async {
      final run = await pollForAMinute(SimulatedCar(protocol: '3'), [
        named('Engine Torque (%)'),
      ]);
      expect(run.counts['Engine Torque (%)'], greaterThan(100));
    });

    test(
      'slow channels falling due together do not hold up fast ones',
      () async {
        final car = SimulatedCar(protocol: '3');
        await pollForAMinute(car, withoutExtras);
        final gaps = <int>[];
        for (var i = 0, last = 0; i < car.requests.length; i++) {
          if (car.requests[i] != '010C') continue;
          gaps.add(i - last);
          last = i;
        }
        // Four fast channels and one slow one.
        expect(gaps.reduce(max), 5);
      },
    );
  });

  group('parseCombinedResponse', () {
    const widths = {0x0C: 2, 0x11: 1, 0x04: 1};

    test('splits a single-frame reply', () {
      expect(parseCombinedResponse('41 0C 1A F8 11 80', widths), {
        0x0C: [0x1A, 0xF8],
        0x11: [0x80],
      });
    });

    test('splits a multiline reply and drops the padding', () {
      expect(
        parseCombinedResponse(
          '008\r0: 41 0C 1A F8 11 80\r1: 04 33 00 00 00 00 00',
          widths,
        ),
        {
          0x0C: [0x1A, 0xF8],
          0x11: [0x80],
          0x04: [0x33],
        },
      );
    });

    test('prefers the ECU that answered most', () {
      expect(
        parseCombinedResponse('41 0C 00 00\r41 0C 1A F8 11 80', widths)[0x0C],
        [0x1A, 0xF8],
      );
    });

    for (final (raw, why) in [
      (
        '008\r008\r0: 41 0C 1A F8 11 80\r0: 41 0C 1A F8 11 80\r'
            '1: 04 33 00 00 00 00 00\r1: 04 33 00 00 00 00 00',
        'two multiline replies mixed together',
      ),
      ('008\r0: 41 0C 1A F8 11 80', 'a lost frame'),
      ('41 0C 1A F8 11', 'a value cut short'),
      ('41 0C 1A F8 05 80', 'a PID nobody asked for'),
      ('41 0C 1A F8 1', 'half a byte'),
    ]) {
      test('rejects $why', () {
        expect(
          () => parseCombinedResponse(raw, widths),
          throwsA(isA<Elm327ProtocolException>()),
        );
      });
    }
  });

  test('every extra decodes to the range its name promises', () {
    num decode(String name, List<int> bytes) => named(name).decodeBytes(bytes);

    expect(decode('Accelerator Pedal (%)', [0xFF]), closeTo(100, 1e-9));
    expect(decode('Engine Torque (%)', [225]), 100);
    expect(decode('Engine Torque (%)', [100]), -25);
    expect(decode('Reference Torque (Nm)', [0x00, 0xFA]), 250);
    expect(decode('Timing Advance (deg)', [0x80]), 0);
    expect(decode('Manifold Pressure (kPa)', [101]), 101);
    expect(decode('Air-Fuel Ratio', [0x80, 0, 0, 0]), closeTo(14.7, 1e-9));
    expect(decode('Target Air-Fuel Ratio', [0x6C, 0xCD]), closeTo(12.5, 0.01));
    expect(decode('Short Fuel Trim Bank 1 (%)', [0x80]), 0);
    expect(decode('Long Fuel Trim Bank 1 (%)', [0x70]), -12.5);
    expect(decode('Battery Voltage (V)', [0x36, 0xB0]), closeTo(14, 1e-9));
    expect(decode('Outside Air Temp (C)', [60]), 20);
    expect(decode('Barometric Pressure (kPa)', [101]), 101);
  });

  test('shared_only and the alternate survive json', () {
    final extra = named('Timing Advance (deg)');
    expect(PidDefinition.fromJson(extra.toJson()).sharedOnly, isTrue);
    expect(
      PidDefinition.fromJson(
        named('Air-Fuel Ratio').toJson(),
      ).alternatePidBytes,
      [0x34],
    );
    expect(
      PidDefinition.fromJson(named('Engine RPM').toJson()).sharedOnly,
      isFalse,
    );
  });
}
