import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// GATT layout of the Ares service.
///
/// | Handle | Attribute                       | UUID                                   | Properties |
/// |--------|---------------------------------|----------------------------------------|------------|
/// | 0x0001 | Ares Service Declaration        | `f2765f1d-d570-48cf-a6b7-985ff6af492c` |            |
/// | 0x0003 | Chunks Characteristic Value     | `f2765f1e-d570-48cf-a6b7-985ff6af492c` | Indicate   |
/// | 0x0006 | Image Characteristic Value      | `f2765f1f-d570-48cf-a6b7-985ff6af492c` | Indicate   |
class AresProtocol {
  AresProtocol._();

  static final Guid serviceUuid = Guid('f2765f1d-d570-48cf-a6b7-985ff6af492c');
  static final Guid chunksCharUuid = Guid(
    'f2765f1e-d570-48cf-a6b7-985ff6af492c',
  );
  static final Guid imageCharUuid = Guid(
    'f2765f1f-d570-48cf-a6b7-985ff6af492c',
  );

  static String charName(Guid uuid) {
    if (uuid == chunksCharUuid) return 'Chunks';
    if (uuid == imageCharUuid) return 'Image';
    return uuid.str;
  }
}
