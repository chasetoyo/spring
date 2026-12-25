/// What every u-blox based GNSS logger shares: UBX framing, the fields of a
/// fix, and the client that turns a BLE byte stream into readings.
///
/// A device package supplies a `DeviceProfile`, a payload decoder and any
/// session setup it needs.
library;

export 'package:ble_core/ble_core.dart';

export 'src/gnss_reading.dart';
export 'src/ubx_frame.dart';
export 'src/ubx_stream_client.dart';
