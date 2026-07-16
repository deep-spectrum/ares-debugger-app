import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../util/image_type.dart';

/// Persists received images to disk, named by receive time down to the
/// second: `ares_2026-07-16_15-39-05.png` (with a `-2`, `-3`, … suffix if
/// several images land in the same second).
///
/// On Android this uses the app-specific external directory
/// (`Android/data/<app id>/files/ares_images/`), which is browsable over
/// USB without any storage permissions. Elsewhere (iOS) it falls back to
/// the app documents directory.
class AresImageStore {
  AresImageStore({
    Future<Directory> Function()? baseDirProvider,
    DateTime Function()? clock,
  }) : _baseDirProvider = baseDirProvider ?? _defaultBaseDir,
       _clock = clock ?? DateTime.now;

  final Future<Directory> Function() _baseDirProvider;
  final DateTime Function() _clock;

  static const String subdirName = 'ares_images';

  static Future<Directory> _defaultBaseDir() async {
    if (Platform.isAndroid) {
      final ext = await getExternalStorageDirectory();
      if (ext != null) return ext;
    }
    return getApplicationDocumentsDirectory();
  }

  Future<Directory> _imagesDir() async {
    final base = await _baseDirProvider();
    final dir = Directory('${base.path}${Platform.pathSeparator}$subdirName');
    await dir.create(recursive: true);
    return dir;
  }

  /// Saves [bytes] and returns the written file.
  Future<File> save(Uint8List bytes) async {
    final dir = await _imagesDir();
    final t = _clock();
    final stamp =
        '${t.year.toString().padLeft(4, '0')}-'
        '${t.month.toString().padLeft(2, '0')}-'
        '${t.day.toString().padLeft(2, '0')}_'
        '${t.hour.toString().padLeft(2, '0')}-'
        '${t.minute.toString().padLeft(2, '0')}-'
        '${t.second.toString().padLeft(2, '0')}';
    final ext = imageFileExtension(bytes);

    var file = File('${dir.path}${Platform.pathSeparator}ares_$stamp.$ext');
    for (var n = 2; await file.exists(); n++) {
      file = File('${dir.path}${Platform.pathSeparator}ares_$stamp-$n.$ext');
    }
    return file.writeAsBytes(bytes, flush: true);
  }

  /// All saved images, newest first (timestamp names sort chronologically).
  Future<List<File>> list() async {
    final dir = await _imagesDir();
    final files = await dir
        .list()
        .where((e) => e is File)
        .cast<File>()
        .toList();
    files.sort((a, b) => b.path.compareTo(a.path));
    return files;
  }
}
