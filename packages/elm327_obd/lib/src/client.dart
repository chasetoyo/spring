import 'dart:async';
import 'dart:developer' as developer;

import 'at_commands.dart';
import 'custom_pid.dart';
import 'dtc.dart';
import 'errors.dart';
import 'obd_request.dart';
import 'pid.dart';
import 'pid_definition.dart';
import 'response.dart';
import 'transport.dart';

/// Maps a CAN protocol number (as reported by `ATDPN`, with any leading
/// `A` for auto-search already stripped) to the standard OBD-II
/// functional header for that protocol, per the datasheet's "Setting
/// the Headers" section. Returns `null` for non-CAN protocols, which
/// manage their own headers automatically and are out of scope for the
/// header-restore behavior in [Elm327Client.queryCustomPid].
String? _defaultFunctionalHeaderFor(String? protocolNumber) {
  switch (protocolNumber) {
    case '6':
    case '8':
      return '7DF';
    case '7':
    case '9':
      return '18DB33F1';
    default:
      return null;
  }
}

/// Buffers bytes from an [Elm327Transport] and resolves one [Future]
/// per command with the raw text received before the next `>` prompt
/// byte (0x3E), stripping stray NULL bytes per the datasheet's note
/// that the ELM327 can occasionally emit them.
class _Elm327Connection {
  _Elm327Connection(this._transport) {
    _subscription = _transport.input.listen(_onData);
  }

  final Elm327Transport _transport;
  late final StreamSubscription<List<int>> _subscription;
  final List<int> _buffer = [];
  Completer<String>? _pending;

  Future<String> sendRaw(String command) async {
    if (_pending != null) {
      throw StateError('A command is already in progress');
    }
    final completer = Completer<String>();
    _pending = completer;
    final roundTrip = Stopwatch()..start();
    await _transport.write([...command.codeUnits, 0x0D]);
    final text = await completer.future;
    developer.log(
      '$command ${(roundTrip.elapsedMicroseconds / 1000).toStringAsFixed(1)} ms',
      name: 'elm327',
    );
    return text;
  }

  void _onData(List<int> chunk) {
    for (final byte in chunk) {
      if (byte == 0x00) continue;
      if (byte == 0x3E) {
        final text = String.fromCharCodes(_buffer);
        _buffer.clear();
        final completer = _pending;
        _pending = null;
        completer?.complete(text);
        continue;
      }
      _buffer.add(byte);
    }
  }

  Future<void> dispose() => _subscription.cancel();
}

/// The most PIDs SAE J1979 allows in one request.
const int maxCombinedPids = 6;

/// The main entry point for talking to an ELM327 adapter: builds and
/// sends AT/OBD commands over an [Elm327Transport], serializes them one
/// at a time (matching the ELM327's own prompt-driven, one-command
/// model), and decodes the responses.
class Elm327Client {
  Elm327Client(Elm327Transport transport)
    : _connection = _Elm327Connection(transport);

  final _Elm327Connection _connection;
  Future<void> _lastOperation = Future<void>.value();
  String? _protocolNumber;
  String? _protocolDescription;

  /// The `ATSH` target in force, or null for the protocol's own default.
  String? _header;

  /// How many frames each request was answered with, by header and request.
  final Map<String, int> _replyCounts = {};

  /// Requests in a row that failed with a reply count and worked without.
  int _refusedCounts = 0;

  static const int _maxRefusedCounts = 2;

  /// The human-readable protocol description last reported by `ATDP`
  /// (e.g. `'SAE J1850 VPW'`), or `null` if it has not been queried yet
  /// (no successful OBD request has completed since [connect] or the
  /// last [setProtocol] call).
  String? get currentProtocol => _protocolDescription;

  /// Whether the vehicle's protocol lets one request carry several PIDs, or
  /// null until the first request has found out which protocol it speaks.
  ///
  /// Only the CAN protocols do. Knowing that is not a promise that this
  /// adapter and this car both manage it.
  bool? get allowsCombinedRequests => _protocolNumber == null
      ? null
      : const {'6', '7', '8', '9'}.contains(_protocolNumber);

  /// Resets the adapter and applies this library's default session
  /// settings: echo off, linefeeds off, spaces off, headers off, automatic
  /// protocol search.
  Future<void> connect() => _exclusive(() async {
    await _sendCommand(AtCommands.reset);
    _header = null;
    _replyCounts.clear();
    _refusedCounts = 0;
    await _sendCommand(AtCommands.echo(false));
    await _sendCommand(AtCommands.linefeeds(false));
    try {
      await _sendCommand(AtCommands.spaces(false));
    } on Elm327Exception {
      // Only makes replies shorter. Older adapters lack it.
    }
    await _sendCommand(AtCommands.headers(false));
    await _sendCommand(AtCommands.setProtocol(null));
  });

  /// Forces a specific protocol number (see the datasheet's "Selecting
  /// Protocols" section for the 0-C protocol table), or pass `null` to
  /// return to automatic search.
  Future<void> setProtocol(int? protocolNumber) => _exclusive(() async {
    await _useHeader(null);
    _replyCounts.clear();
    await _sendCommand(AtCommands.setProtocol(protocolNumber));
    await _refreshProtocol();
  });

  Future<void> _refreshProtocol() async {
    final numberRaw = await _sendCommand(AtCommands.describeProtocolNumber);
    _protocolNumber = numberRaw.trim().replaceFirst('A', '');
    final description = await _sendCommand(AtCommands.describeProtocol);
    _protocolDescription = description.trim();
  }

  /// Sends any raw AT or OBD command string and returns the adapter's
  /// raw response text, throwing a typed [Elm327Exception] if the
  /// response is one of the documented error strings.
  Future<String> sendRawCommand(String command) => _exclusive(() async {
    await _useHeader(null);
    // It may be a setting that changes who answers.
    _replyCounts.clear();
    return _sendCommand(command);
  });

  /// Runs [operation] once every earlier one has finished. A query can take
  /// several commands, and another query's must not land between them.
  Future<T> _exclusive<T>(Future<T> Function() operation) {
    final result = _lastOperation.then((_) => operation());
    _lastOperation = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<String> _sendCommand(String command) async {
    final raw = await _connection.sendRaw(command);
    if (isErrorResponse(raw)) throw mapErrorResponse(raw);
    return raw;
  }

  /// Addresses the next request to [target], or to every ECU when null.
  ///
  /// Left in place afterwards, so a run of requests to one ECU sets it once.
  Future<void> _useHeader(String? target) async {
    if (target == _header) return;
    final header = target ?? _defaultFunctionalHeaderFor(_protocolNumber);
    if (header == null) return;
    await _sendCommand(AtCommands.setHeader(header));
    _header = target;
  }

  /// Sends one request and parses the reply.
  ///
  /// An adapter told how many frames to expect returns as soon as it has
  /// them, instead of waiting out its timeout for more. The first reply to a
  /// request gives the number. A counted request that fails is repeated
  /// without the count, and counting stops if the count is what fails.
  Future<T> _query<T>(
    int mode,
    List<int> pidBytes,
    T Function(String raw) parse, {
    String? header,
  }) async {
    await _useHeader(header);
    final request = buildObdRequest(mode, pidBytes);
    final key = '$header $request';
    final count = _replyCounts[key];
    if (count != null) {
      try {
        final result = parse(
          await _sendObdCommand(
            buildObdRequest(mode, pidBytes, expectedResponseCount: count),
          ),
        );
        _refusedCounts = 0;
        return result;
      } on Elm327Exception {
        _replyCounts.remove(key);
      }
    }

    final raw = await _sendObdCommand(request);
    final result = parse(raw);
    if (count != null && ++_refusedCounts >= _maxRefusedCounts) {
      _replyCounts.clear();
    }
    if (_refusedCounts < _maxRefusedCounts) {
      final frames = countReplyFrames(raw);
      // The count is a single hex digit.
      if (frames > 0 && frames <= 0xF) _replyCounts[key] = frames;
    }
    return result;
  }

  /// Sends a request whose number of replies can change from one to the next.
  Future<String> _sendUncounted(String hex) => _exclusive(() async {
    await _useHeader(null);
    return _sendObdCommand(hex);
  });

  Future<String> _sendObdCommand(String hex) async {
    final raw = await _sendCommand(hex);
    if (_protocolDescription == null) {
      await _refreshProtocol();
    }
    return raw;
  }

  /// Requests and decodes one standard Mode 01 PID.
  Future<num> queryPid(Pid pid) => _exclusive(
    () => _query(pid.mode, [pid.pid], (raw) {
      final frame = parseObdResponse(raw).firstFrame;
      final expectedResponseMode = pid.mode + 0x40;
      if (frame.length < 2 ||
          frame[0] != expectedResponseMode ||
          frame[1] != pid.pid) {
        throw Elm327ProtocolException(
          'Unexpected response for ${pid.name}: $frame',
        );
      }
      return pid.decode(frame.sublist(2));
    }),
  );

  /// Requests several Mode 01 PIDs at once and decodes each.
  ///
  /// Takes up to [maxCombinedPids] definitions with different PIDs, all with a
  /// [PidDefinition.sharedWidth]. One the vehicle left out of its reply is
  /// missing from the result; a reply that cannot be split throws.
  Future<Map<PidDefinition, num>> queryCombined(
    List<PidDefinition> definitions,
  ) async {
    final widths = <int, int>{
      for (final definition in definitions)
        definition.pidBytes.single:
            definition.sharedWidth ??
            (throw ArgumentError('$definition cannot share a request')),
    };
    if (widths.length != definitions.length ||
        definitions.length > maxCombinedPids) {
      throw ArgumentError('Needs 1 to $maxCombinedPids different PIDs');
    }
    final values = await _exclusive(
      () => _query(
        0x01,
        widths.keys.toList(),
        (raw) => parseCombinedResponse(raw, widths),
      ),
    );
    return {
      for (final definition in definitions)
        if (values[definition.pidBytes.single] case final bytes?)
          definition: definition.decodeBytes(bytes),
    };
  }

  /// Requests and decodes one manufacturer-specific PID, addressed to
  /// [CustomPid.targetHeader] if set. The header stays until a request needs
  /// a different one, which restores the CAN protocol's default functional
  /// header if need be (see [_defaultFunctionalHeaderFor]).
  Future<num> queryCustomPid(CustomPid pid) => _exclusive(
    () => _query(pid.mode, pid.pidBytes, (raw) {
      final frame = parseObdResponse(raw).firstFrame;
      final expectedResponseMode = pid.mode + 0x40;
      final skip = 1 + pid.pidBytes.length;
      if (frame.isEmpty ||
          frame[0] != expectedResponseMode ||
          frame.length < skip) {
        throw Elm327ProtocolException(
          'Unexpected response for ${pid.name}: $frame',
        );
      }
      return pid.decode(frame.sublist(skip));
    }, header: pid.targetHeader),
  );

  /// Reads diagnostic trouble codes. Defaults to Mode 03 (current
  /// codes); pass `pending: true` for Mode 07, or `permanent: true` for
  /// Mode 0A.
  Future<List<String>> readDtcs({
    bool pending = false,
    bool permanent = false,
  }) async {
    final mode = permanent ? 0x0A : (pending ? 0x07 : 0x03);
    final requestHex = mode.toRadixString(16).padLeft(2, '0').toUpperCase();
    final raw = await _sendUncounted(requestHex);
    final response = parseObdResponse(raw);
    final codes = <String>[];
    for (final frame in response.frames) {
      if (frame.isEmpty) continue;
      codes.addAll(decodeDtcFrame(frame, startIndex: 1));
    }
    return codes;
  }

  /// Sends Mode 04, clearing trouble codes, freeze frame data, and
  /// Mode 06/07 test results — per the datasheet's "Resetting Trouble
  /// Codes" warning, this is more than just the check-engine light.
  Future<void> clearDtcs() async {
    await _sendUncounted('04');
  }

  /// Reads the 17-character vehicle identification number (Mode 09,
  /// PID 02).
  Future<String> readVin() async {
    final raw = await _sendUncounted('0902');
    final frame = parseObdResponse(raw).firstFrame;
    final dataStart =
        (frame.length >= 3 && frame[0] == 0x49 && frame[1] == 0x02) ? 3 : 0;
    return frame
        .sublist(dataStart)
        .where((byte) => byte != 0)
        .map((byte) => String.fromCharCode(byte))
        .join()
        .trim();
  }

  /// Releases the underlying transport subscription.
  Future<void> dispose() => _connection.dispose();
}
