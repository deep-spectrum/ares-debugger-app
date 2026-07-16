import 'dart:typed_data';

/// File extension guessed from magic bytes, so saved/shared files open
/// correctly even if the firmware ever sends something other than PNG.
String imageFileExtension(Uint8List data) {
  if (data.length >= 8 &&
      data[0] == 0x89 &&
      data[1] == 0x50 &&
      data[2] == 0x4e &&
      data[3] == 0x47) {
    return 'png';
  }
  if (data.length >= 3 && data[0] == 0xff && data[1] == 0xd8) {
    return 'jpg';
  }
  return 'bin';
}

String imageMimeType(Uint8List data) {
  switch (imageFileExtension(data)) {
    case 'png':
      return 'image/png';
    case 'jpg':
      return 'image/jpeg';
    default:
      return 'application/octet-stream';
  }
}
