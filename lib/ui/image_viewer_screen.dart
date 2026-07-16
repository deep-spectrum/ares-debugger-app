import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../util/image_type.dart';

/// Full-screen viewer for a received image: pinch-zoom / pan via
/// [InteractiveViewer], and share via the platform share sheet.
class ImageViewerScreen extends StatelessWidget {
  const ImageViewerScreen({super.key, required this.imageBytes});

  final Uint8List imageBytes;

  Future<void> _share(BuildContext context) async {
    // sharePositionOrigin anchors the iPad share popover; harmless elsewhere.
    final box = context.findRenderObject() as RenderBox?;
    final origin = box != null
        ? box.localToGlobal(Offset.zero) & box.size
        : Rect.zero;
    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile.fromData(imageBytes, mimeType: imageMimeType(imageBytes)),
        ],
        fileNameOverrides: ['ares_image.${imageFileExtension(imageBytes)}'],
        sharePositionOrigin: origin,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text('${imageBytes.length} bytes'),
        actions: [
          Builder(
            builder: (context) => IconButton(
              icon: const Icon(Icons.share),
              tooltip: 'Share image',
              onPressed: () => _share(context),
            ),
          ),
        ],
      ),
      body: InteractiveViewer(
        minScale: 0.5,
        maxScale: 10,
        child: Center(
          child: Image.memory(
            imageBytes,
            errorBuilder: (context, e, _) => Text(
              'Could not decode image: $e',
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}
