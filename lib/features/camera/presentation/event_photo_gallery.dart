import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../data/local_db/database.dart';
import '../../../providers/camera_providers.dart';

class EventPhotoGallery extends ConsumerWidget {
  const EventPhotoGallery({
    super.key,
    required this.eventId,
    this.evidenceJson,
  });
  final int eventId;
  final String? evidenceJson;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Map<String, dynamic>? evidence;
    try {
      evidence =
          (jsonDecode(evidenceJson ?? '{}')
                  as Map<String, dynamic>)['photo_evidence']
              as Map<String, dynamic>?;
    } catch (_) {}
    final photos = ref.watch(cameraCapturesForEventProvider(eventId));
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: photos.when(
          loading: () => const CircularProgressIndicator(),
          error: (error, _) => Text('Could not load photos: $error'),
          data: (rows) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Event photos',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Text(
                'Before / after refer to the GPS-estimated crossing. Inspect the images to confirm the road condition.',
              ),
              if (evidence != null) ...[
                Text('Capture: ${evidence['outcome']}'),
                Text(
                  'Before: ${rows.where((p) => p.trigger == 'before').length}/4 • After: ${rows.where((p) => p.trigger == 'after').length}/4',
                ),
              ],
              if (rows.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: Text('No photos were saved for this event.'),
                ),
              for (final phase in ['before', 'after', 'other']) ...[
                if (rows.any(
                  (p) => phase == 'other'
                      ? p.trigger != 'before' && p.trigger != 'after'
                      : p.trigger == phase,
                )) ...[
                  const SizedBox(height: 12),
                  Text(
                    phase == 'before'
                        ? 'Before'
                        : phase == 'after'
                        ? 'After'
                        : 'Other photos',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  SizedBox(
                    height: 135,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        for (final photo in rows.where(
                          (p) => phase == 'other'
                              ? p.trigger != 'before' && p.trigger != 'after'
                              : p.trigger == phase,
                        ))
                          _PhotoTile(photo: photo),
                      ],
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _PhotoTile extends StatelessWidget {
  const _PhotoTile({required this.photo});
  final CameraCapture photo;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 8, top: 6),
    child: InkWell(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(
              title: Text(
                '${photo.trigger.toUpperCase()} • ${DateFormat('HH:mm:ss.SSS').format(photo.capturedAtUtc.toLocal())}',
              ),
            ),
            backgroundColor: Colors.black,
            body: Center(
              child: InteractiveViewer(
                minScale: .5,
                maxScale: 5,
                child: Image.file(
                  File(photo.filePath),
                  errorBuilder: (_, _, _) =>
                      const Text('Photo file unavailable'),
                ),
              ),
            ),
          ),
        ),
      ),
      child: SizedBox(
        width: 150,
        child: Column(
          children: [
            Expanded(
              child: Image.file(
                File(photo.filePath),
                fit: BoxFit.cover,
                cacheWidth: 400,
                errorBuilder: (_, _, _) =>
                    const Icon(Icons.broken_image_outlined),
              ),
            ),
            Text(
              DateFormat('HH:mm:ss.SSS').format(photo.capturedAtUtc.toLocal()),
            ),
          ],
        ),
      ),
    ),
  );
}
