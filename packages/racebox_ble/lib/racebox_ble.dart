/// RaceBox Mini / Micro GNSS data logger client.
///
/// Built on `ubx_gnss`, which it re-exports along with `ble_core` so a
/// consumer needs one import. The package owns only what is RaceBox-specific:
/// the GATT profile and the data message.
library;

export 'package:ubx_gnss/ubx_gnss.dart';

export 'src/racebox_client.dart';
export 'src/racebox_data.dart';
export 'src/racebox_profile.dart';
