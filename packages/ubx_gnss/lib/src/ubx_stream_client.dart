import 'dart:async';

import 'package:ble_core/ble_core.dart';
import 'package:flutter/foundation.dart';

import 'gnss_reading.dart';
import 'ubx_frame.dart';

/// A GNSS logger that streams UBX packets, as a [BleDeviceClient].
///
/// The opposite interaction model to an ELM327, which answers questions one at
/// a time: a logger volunteers packets many times a second. A device family
/// says how to [decode] one and, if it needs waking first, how to
/// [startSession].
abstract class UbxStreamClient<T extends GnssReading>
    implements BleDeviceClient {
  /// A client that opens its own link and closes it again.
  UbxStreamClient({
    required BleBackend backend,
    required String deviceId,
    required DeviceProfile profile,
  }) : _open = (() => backend.connect(deviceId, profile)),
       _ownsLink = true;

  /// A client that borrows [connection], which stays the caller's to close.
  ///
  /// [disconnect] and [dispose] cancel only this client's own subscriptions,
  /// so several consumers can share one link. [connect] is still required: it
  /// attaches to the stream and runs any session setup. Once the link has
  /// dropped, make a new client over the new link.
  UbxStreamClient.over(BleConnection connection)
    : _open = (() async {
        if (!connection.currentState.isConnected) {
          throw BleConnectionException(
            'Link to ${connection.deviceId} is not connected',
          );
        }
        return connection;
      }),
      _ownsLink = false;

  final Future<BleConnection> Function() _open;
  final bool _ownsLink;

  final UbxFramer _framer = UbxFramer();
  final StreamController<T> _data = StreamController<T>.broadcast();
  final StreamController<UbxFrame> _frames =
      StreamController<UbxFrame>.broadcast();
  final StreamController<BleConnectionState> _state =
      StreamController<BleConnectionState>.broadcast();

  BleConnection? _connection;
  StreamSubscription<List<int>>? _inputSubscription;
  StreamSubscription<BleConnectionState>? _stateSubscription;

  /// The reading in [frame], or null when it is some other message.
  @protected
  T? decode(UbxFrame frame);

  /// Whatever the device needs before it will stream. Nothing, by default.
  @protected
  Future<void> startSession(BleConnection connection) async {}

  /// The link this client is attached to, or null.
  @protected
  BleConnection? get connection => _connection;

  /// Readings as they arrive.
  ///
  /// Broadcast and unbuffered: a listener attached late gets the next packet,
  /// not a backlog. At 25 Hz a backlog is stale within a heartbeat, and
  /// replaying it would put a car somewhere it no longer is.
  Stream<T> get data => _data.stream;

  /// Every framed packet, including ones this package does not decode.
  ///
  /// Useful for diagnostics against a device whose firmware sends messages
  /// this version has never seen.
  Stream<UbxFrame> get frames => _frames.stream;

  @override
  Stream<BleConnectionState> get connectionState => _state.stream;

  @override
  bool get isConnected => _connection?.currentState.isConnected ?? false;

  @override
  Future<void> connect() async {
    if (_connection != null) return;

    _state.add(BleConnectionState.connecting);
    // Anything left in the framer belongs to a previous link and can only
    // corrupt the first packet of this one.
    _framer.reset();

    try {
      final BleConnection connection = await _open();
      _connection = connection;
      _inputSubscription = connection.input.listen(_onBytes);
      await startSession(connection);
      // Disconnected while the session was starting.
      if (!identical(_connection, connection)) return;
      // Only now, so "connected" means the session is ready, not just the link.
      _stateSubscription = connection.state.listen(_state.add);
    } catch (_) {
      await disconnect();
      rethrow;
    }
  }

  void _onBytes(List<int> chunk) {
    for (final UbxFrame frame in _framer.add(chunk)) {
      if (!_frames.isClosed) _frames.add(frame);
      final T? reading = decode(frame);
      if (reading != null && !_data.isClosed) _data.add(reading);
    }
  }

  @override
  Future<void> disconnect() async {
    final BleConnection? connection = _connection;
    _connection = null;
    await _inputSubscription?.cancel();
    _inputSubscription = null;
    await _stateSubscription?.cancel();
    _stateSubscription = null;
    if (_ownsLink) await connection?.disconnect();
    _framer.reset();
    if (!_state.isClosed) _state.add(BleConnectionState.disconnected);
  }

  @override
  Future<void> dispose() async {
    await disconnect();
    await _data.close();
    await _frames.close();
    await _state.close();
  }
}
