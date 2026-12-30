import 'errors.dart';

/// The decoded result of one OBD-II request: zero or more data-byte
/// "frames". With headers off (this library's default), a single-frame
/// reply is one frame; a multi-ECU reply is one frame per responding
/// ECU; a multiline CAN/ISO-TP reply (see the datasheet's "Multiline
/// Responses" section) is reassembled into a single merged frame.
class ObdResponse {
  const ObdResponse(this.frames);

  final List<List<int>> frames;

  /// The first frame, or an empty list if there were no data frames at
  /// all (e.g. the adapter reported `NO DATA`, which callers should have
  /// already turned into an [Elm327TimeoutException] before reaching
  /// here).
  List<int> get firstFrame => frames.isNotEmpty ? frames.first : const [];
}

final _segmentLine = RegExp(r'^([0-9A-Fa-f]):\s*(.*)$');

bool _isInformationalLine(String line) {
  if (line == 'OK') return true;
  return line.startsWith('SEARCHING') || line.startsWith('BUS INIT');
}

List<int> _hexBytes(String text) {
  final hex = text.replaceAll(' ', '');
  final bytes = <int>[];
  for (var i = 0; i + 2 <= hex.length; i += 2) {
    bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return bytes;
}

/// Parses the raw text of one ELM327 response (already stripped of the
/// trailing `>` prompt by the connection layer) into an [ObdResponse].
ObdResponse parseObdResponse(String raw) {
  final lines = raw
      .split(RegExp(r'[\r\n]+'))
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .where((line) => !_isInformationalLine(line))
      .toList();

  if (lines.isEmpty) return const ObdResponse([]);

  final isMultiline = lines.any((line) => _segmentLine.hasMatch(line));

  if (isMultiline) {
    final segments = <int, List<int>>{};
    for (final line in lines) {
      final match = _segmentLine.firstMatch(line);
      if (match == null) continue; // the leading total-length line
      final sequence = int.parse(match.group(1)!, radix: 16);
      segments[sequence] = _hexBytes(match.group(2)!);
    }
    final orderedKeys = segments.keys.toList()..sort();
    final merged = <int>[for (final key in orderedKeys) ...segments[key]!];
    return ObdResponse([merged]);
  }

  return ObdResponse([for (final line in lines) _hexBytes(line)]);
}

final _lengthLine = RegExp(r'^[0-9A-Fa-f]{3}$');

/// How many frames the vehicle sent in [raw]: every line but the adapter's
/// own messages and the length line above a multiline reply.
int countReplyFrames(String raw) => raw
    .split(RegExp(r'[\r\n]+'))
    .map((line) => line.trim())
    .where(
      (line) =>
          line.isNotEmpty &&
          !_isInformationalLine(line) &&
          !_lengthLine.hasMatch(line),
    )
    .length;

final _dataLine = RegExp(r'^(?:[0-9A-Fa-f]{2}\s*)+$');

/// Splits the reply to one request for several Mode 01 PIDs into the data
/// bytes of each, given how many bytes every requested PID answers with.
///
/// A PID the vehicle left out is missing from the result. Anything that does
/// not add up throws: the values sit back to back, so one misread width would
/// turn every later value into a plausible wrong number. That includes two
/// ECUs answering at once with multiline replies, whose segments cannot be
/// told apart with headers off.
///
/// When several ECUs answer the same PID, the one that answered most wins.
Map<int, List<int>> parseCombinedResponse(String raw, Map<int, int> widths) {
  Never reject(String why) =>
      throw Elm327ProtocolException('Combined reply $why: ${raw.trim()}');

  final frames = <List<int>>[];
  final segments = <int>[];
  int? total;
  var nextSegment = 0;

  for (final line in raw.split(RegExp(r'[\r\n]+')).map((l) => l.trim())) {
    if (line.isEmpty || _isInformationalLine(line)) continue;
    final segment = _segmentLine.firstMatch(line);
    if (segment != null) {
      if (total == null) reject('has no length');
      if (int.parse(segment.group(1)!, radix: 16) != nextSegment % 16) {
        reject('is out of order');
      }
      nextSegment++;
      final data = segment.group(2)!;
      if (!_dataLine.hasMatch(data)) reject('is not hex');
      segments.addAll(_hexBytes(data));
    } else if (_lengthLine.hasMatch(line)) {
      if (total != null) reject('has two lengths');
      total = int.parse(line, radix: 16);
    } else if (_dataLine.hasMatch(line)) {
      frames.add(_hexBytes(line));
    } else {
      reject('is not hex');
    }
  }

  if (total != null) {
    if (segments.length < total) reject('is cut short');
    // The last CAN frame is padded to eight bytes.
    frames.add(segments.sublist(0, total));
  }
  frames.sort((a, b) => b.length.compareTo(a.length));

  final values = <int, List<int>>{};
  for (final frame in frames) {
    if (frame.isEmpty || frame.first != 0x41) continue;
    final seen = <int>{};
    var i = 1;
    while (i < frame.length) {
      final pid = frame[i++];
      final width = widths[pid];
      if (width == null || !seen.add(pid)) reject('has an unexpected PID');
      if (i + width > frame.length) reject('is cut short');
      values.putIfAbsent(pid, () => frame.sublist(i, i + width));
      i += width;
    }
  }
  return values;
}
