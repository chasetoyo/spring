/// Dragy GNSS performance meter client, for the DRG70, Pro and Lite.
///
/// Built on `ubx_gnss`, which it re-exports along with `ble_core` so a
/// consumer needs one import. The package owns only what is Dragy-specific:
/// the GATT profile, the handshake, the battery read and the message decode.
///
/// There is no official public protocol document. This follows
/// https://github.com/jremick/dragy-dash (observed on a real device),
/// https://github.com/mylordkaz/trakio/pull/22 (from vendor documents) and
/// https://github.com/ezl0l/dragy-ble (from the vendor's Android app).
library;

export 'package:ubx_gnss/ubx_gnss.dart';

export 'src/dragy_client.dart';
export 'src/dragy_data.dart';
export 'src/dragy_profile.dart';
export 'src/dragy_session.dart';
