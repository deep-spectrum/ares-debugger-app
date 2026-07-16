import 'dart:io';

import 'package:flutter/material.dart';

import '../storage/image_store.dart';
import 'image_viewer_screen.dart';

/// Plain list of auto-saved images (filename + size), newest first.
/// Tapping a row opens the image in the zoom/share viewer.
class SavedImagesScreen extends StatefulWidget {
  const SavedImagesScreen({super.key});

  @override
  State<SavedImagesScreen> createState() => _SavedImagesScreenState();
}

class _SavedImagesScreenState extends State<SavedImagesScreen> {
  final AresImageStore _store = AresImageStore();
  late Future<List<File>> _files;

  @override
  void initState() {
    super.initState();
    _files = _store.list();
  }

  Future<void> _open(File file) async {
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => ImageViewerScreen(imageBytes: bytes)),
    );
  }

  Future<void> _delete(File file) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete image?'),
        content: Text(file.uri.pathSegments.last),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await file.delete();
    setState(() => _files = _store.list());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Saved images')),
      body: FutureBuilder<List<File>>(
        future: _files,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(child: Text('Could not list images: ${snap.error}'));
          }
          final files = snap.data ?? const [];
          if (files.isEmpty) {
            return const Center(
              child: Text(
                'No saved images yet.\n'
                'Images are saved automatically when a transfer completes.',
                textAlign: TextAlign.center,
              ),
            );
          }
          return ListView.builder(
            itemCount: files.length,
            itemBuilder: (context, i) {
              final f = files[i];
              return ListTile(
                leading: const Icon(Icons.image_outlined),
                title: Text(f.uri.pathSegments.last),
                subtitle: Text('${f.statSync().size} bytes'),
                onTap: () => _open(f),
                onLongPress: () => _delete(f),
              );
            },
          );
        },
      ),
    );
  }
}
