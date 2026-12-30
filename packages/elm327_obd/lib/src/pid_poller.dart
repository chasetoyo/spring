import 'dart:async';

import 'client.dart';
import 'errors.dart';
import 'pid_definition.dart';

/// One decoded value from one channel.
class ObdReading {
  const ObdReading({required this.name, required this.value, required this.at});

  /// [PidDefinition.name], which is also the exported column header.
  final String name;
  final num value;
  final DateTime at;

  @override
  String toString() => 'ObdReading($name = $value @ $at)';
}

/// Polls a set of [PidDefinition]s over an [Elm327Client], forever.
///
/// An ELM327 is strictly request/response and answers one command at a time,
/// so there is no such thing as subscribing to engine data — something has to
/// ask, repeatedly, and every channel in the rotation costs every other
/// channel. This is that something.
///
/// Three behaviours matter more than the loop itself:
///
/// * **Channels share requests where they can.** On CAN one request may name
///   up to six PIDs, for about the cost of one. Cheap adapters and some cars
///   get this wrong, so it is dropped as soon as it loses channels that answer
///   alone: first to replies that fit one CAN frame, then to one at a time.
/// * **Channels have their own minimum period.** Coolant temperature at the
///   same rate as throttle position would spend a third of a slow link on a
///   number that moves over minutes.
/// * **A channel that keeps failing is retired.** A vehicle that does not
///   implement a PID answers `NO DATA` every single time, and retrying it once
///   a cycle forever is a permanent tax on the channels that do work. Retired
///   names stay readable through [retired] so a UI can say which, and why.
class PidPoller {
  PidPoller({
    required Elm327Client client,
    required List<PidDefinition> definitions,
    this.maxConsecutiveFailures = 3,
    this.idleDelay = const Duration(milliseconds: 50),
    DateTime Function()? now,
  }) : _client = client,
       _now = now ?? DateTime.now,
       _entries = definitions.map(_Entry.new).toList(growable: false);

  final Elm327Client _client;
  final DateTime Function() _now;
  final List<_Entry> _entries;

  /// How many consecutive failures retire a channel.
  final int maxConsecutiveFailures;

  /// How long to wait when every channel is inside its own minimum period.
  /// Without it the loop spins on a stopwatch.
  final Duration idleDelay;

  bool _stopped = false;

  _Sharing _sharing = _Sharing.full;

  /// Combined requests in a row that lost a channel which then answered alone.
  int _combinedFailures = 0;

  static const int _maxCombinedFailures = 2;

  /// What one CAN frame holds after its own length byte.
  static const int _singleFrameBytes = 7;

  /// Channels given up on, newest last. Never re-tried: the failure that
  /// causes retirement is a vehicle that does not have the PID at all.
  List<PidDefinition> get retired => <PidDefinition>[
    for (final entry in _entries)
      if (entry.retired) entry.definition,
  ];

  /// Whether anything is still being polled.
  bool get isExhausted => _entries.every((entry) => entry.retired);

  /// Channels left out because they are [PidDefinition.sharedOnly] and this
  /// adapter or vehicle has turned out not to answer combined requests.
  List<PidDefinition> get skipped => <PidDefinition>[
    for (final entry in _entries)
      if (!entry.retired && _isSkipped(entry)) entry.definition,
  ];

  /// Readings as fast as the adapter will produce them.
  ///
  /// Every pass asks for all the channels with no minimum period, plus at most
  /// one request's worth of slower ones, so a pile of slow channels falling
  /// due together cannot hold the fast ones up.
  ///
  /// Ends when every channel has been retired, when [stop] is called, or when
  /// the link itself fails — an [Elm327Exception] is a vehicle-level answer
  /// and retires a channel, while anything else is the transport dying and is
  /// rethrown, because there is nothing left to poll over.
  Stream<ObdReading> readings() async* {
    while (!_stopped && !isExhausted) {
      final requests = _nextPass();

      for (final request in requests) {
        if (_stopped) return;
        final at = _now();
        for (final entry in request) {
          entry.lastAttempt = at;
        }

        var unanswered = request;
        if (request.length > 1) {
          final values = await _queryCombined(request);
          for (final entry in request) {
            final value = values[entry.definition];
            if (value == null) continue;
            entry.failures = 0;
            if (_stopped) return;
            yield ObdReading(name: entry.definition.name, value: value, at: at);
          }
          unanswered = <_Entry>[
            for (final entry in request)
              if (!values.containsKey(entry.definition)) entry,
          ];
          if (unanswered.isEmpty) _combinedFailures = 0;
        }

        // Asked for alone, either because that is the plan or to find out
        // whether the car or the combining is at fault.
        var answeredAlone = false;
        for (final entry in unanswered) {
          if (_stopped) return;
          final askedAt = _now();
          final num value;
          try {
            value = await _query(entry.definition);
          } on Elm327Exception {
            entry.failures++;
            if (entry.failures >= maxConsecutiveFailures) entry.giveUp();
            continue;
          }
          entry.failures = 0;
          entry.hasAnswered = true;
          answeredAlone = true;
          if (_stopped) return;
          yield ObdReading(
            name: entry.definition.name,
            value: value,
            at: askedAt,
          );
        }

        if (request.length > 1 && answeredAlone) {
          _combinedFailures++;
          if (_combinedFailures >= _maxCombinedFailures) {
            _combinedFailures = 0;
            _sharing = _sharing == _Sharing.full
                ? _Sharing.singleFrame
                : _Sharing.off;
            break; // The rest of this pass was planned for the old limit.
          }
        }
      }

      // A zero-duration delay is still a Timer, and that is the point: it
      // hands control back to the event loop once per cycle. Every `await` in
      // the body above can resolve on the microtask queue alone — a transport
      // that answers without a real async gap would otherwise let this loop
      // spin forever without a single timer ever firing, starving the rest of
      // the isolate. When nothing was due, wait properly instead.
      await Future<void>.delayed(
        requests.isNotEmpty ? Duration.zero : idleDelay,
      );
    }
  }

  /// The requests to make next, each a list of channels to ask for together.
  List<List<_Entry>> _nextPass() {
    final at = _now();
    final due = <_Entry>[
      for (final entry in _entries)
        if (!entry.retired && !_isSkipped(entry) && entry.isDue(at)) entry,
    ];

    final requests = <List<_Entry>>[];
    for (final entry in due.where((e) => e.isFast)) {
      if (!_addToExisting(requests, entry)) requests.add(<_Entry>[entry]);
    }

    // Longest overdue first, so none is starved. Ties keep the caller's order.
    final slow = due.where((e) => !e.isFast).toList();
    final order = <_Entry, int>{
      for (final (index, entry) in slow.indexed) entry: index,
    };
    slow.sort((a, b) {
      final overdue = b.overdueBy(at).compareTo(a.overdueBy(at));
      return overdue != 0 ? overdue : order[a]!.compareTo(order[b]!);
    });
    List<_Entry>? extra;
    for (final entry in slow) {
      if (_addToExisting(requests, entry)) continue;
      if (extra != null) continue;
      requests.add(extra = <_Entry>[entry]);
    }

    // Changing the header costs a round trip, so ask each ECU in one run.
    final byHeader = <String?, List<List<_Entry>>>{};
    for (final request in requests) {
      (byHeader[request.first.definition.header] ??= []).add(request);
    }
    return [for (final group in byHeader.values) ...group];
  }

  bool _addToExisting(List<List<_Entry>> requests, _Entry entry) {
    for (final request in requests) {
      if (_fits(request, entry)) {
        request.add(entry);
        return true;
      }
    }
    return false;
  }

  bool _fits(List<_Entry> request, _Entry entry) {
    if (_sharing == _Sharing.off || _client.allowsCombinedRequests != true) {
      return false;
    }
    if (request.length >= maxCombinedPids) return false;
    // A channel shares only once it has answered alone. Some vehicles refuse a
    // whole request over one PID they lack.
    if (!entry.canShare || !request.first.canShare) return false;
    if (request.any((e) => e.pid == entry.pid)) return false;
    if (_sharing == _Sharing.full) return true;
    final bytes = <_Entry>[
      ...request,
      entry,
    ].fold(1, (sum, e) => sum + 1 + e.definition.sharedWidth!);
    return bytes <= _singleFrameBytes;
  }

  bool _isSkipped(_Entry entry) {
    if (!entry.definition.sharedOnly) return false;
    if (_sharing != _Sharing.off && _client.allowsCombinedRequests == true) {
      return false;
    }
    return _entries.any((e) => !e.retired && !e.definition.sharedOnly);
  }

  Future<Map<PidDefinition, num>> _queryCombined(List<_Entry> request) async {
    try {
      return await _client.queryCombined(<PidDefinition>[
        for (final entry in request) entry.definition,
      ]);
    } on Elm327Exception {
      return const <PidDefinition, num>{};
    }
  }

  /// Ends [readings] after the command in flight resolves.
  void stop() => _stopped = true;

  Future<num> _query(PidDefinition definition) {
    return definition.needsCustomQuery
        ? _client.queryCustomPid(definition.toCustomPid())
        : _client.queryPid(definition.toPid());
  }
}

/// How much a combined request may ask for.
enum _Sharing {
  /// Up to [maxCombinedPids], with a reply spanning several CAN frames.
  full,

  /// Only what is answered in one CAN frame.
  singleFrame,

  /// One channel per request.
  off,
}

class _Entry {
  _Entry(this.definition);

  PidDefinition definition;
  DateTime? lastAttempt;
  int failures = 0;
  bool hasAnswered = false;
  bool retired = false;

  bool isDue(DateTime at) {
    final last = lastAttempt;
    if (last == null) return true;
    return at.difference(last) >= definition.minInterval;
  }

  /// Turns to the channel's other PID if it has one, else retires it.
  void giveUp() {
    final alternate = hasAnswered ? null : definition.alternate;
    if (alternate == null) {
      retired = true;
      return;
    }
    definition = alternate;
    failures = 0;
  }

  bool get isFast => definition.minInterval == Duration.zero;

  bool get canShare => hasAnswered && definition.sharedWidth != null;

  int get pid => definition.pidBytes.single;

  Duration overdueBy(DateTime at) {
    final last = lastAttempt;
    // Never asked comes before anything that has been.
    if (last == null) return const Duration(days: 1);
    return at.difference(last) - definition.minInterval;
  }
}
