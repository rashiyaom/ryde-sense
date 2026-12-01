import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../camera/phone_evidence_controller.dart';
import '../../../providers/camera_providers.dart';
import '../../../providers/db_providers.dart';
import '../../events/presentation/event_detail_screen.dart';
import '../../trips/trip_controller.dart';

class CameraCaptureScreen extends ConsumerWidget {
  const CameraCaptureScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(phoneEvidenceProvider);
    final controller = ref.read(phoneEvidenceProvider.notifier);
    final trip = ref.watch(tripControllerProvider);
    final photos = ref.watch(recentCameraCapturesProvider).value ?? [];
    return Scaffold(
      appBar: AppBar(title: const Text('Ride camera')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 110),
        children: [
          const Text(
            'Automatic event photos',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          const Text(
            'Mount the phone with the selected camera facing the road. Start a ride, then enable photos here before switching apps or locking the screen.',
          ),
          const SizedBox(height: 16),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                value: 'rear',
                label: Text('Rear camera'),
                icon: Icon(Icons.camera_rear),
              ),
              ButtonSegment(
                value: 'front',
                label: Text('Front camera'),
                icon: Icon(Icons.camera_front),
              ),
            ],
            selected: {state.lens},
            onSelectionChanged: state.running || state.busy
                ? null
                : (value) => controller.selectLens(value.first),
          ),
          const SizedBox(height: 12),
          if (Platform.isAndroid && state.running)
            const SizedBox(
              height: 280,
              child: ClipRect(
                child: AndroidView(
                  viewType: 'ride_sensor_capture/phone_preview',
                ),
              ),
            )
          else
            const SizedBox(
              height: 150,
              child: Center(child: Icon(Icons.camera_alt_outlined, size: 64)),
            ),
          const SizedBox(height: 8),
          Text(state.message, key: const ValueKey('camera-status')),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: state.busy || !Platform.isAndroid
                ? null
                : state.running
                ? () async {
                    try {
                      await controller.stop();
                    } catch (error) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Could not stop camera: $error'),
                          ),
                        );
                      }
                    }
                  }
                : trip.isJourneyActive && trip.activeTripId != null
                ? () => controller.start(trip.activeTripId!)
                : null,
            icon: Icon(state.running ? Icons.stop : Icons.camera_alt),
            label: Text(
              state.running ? 'Stop ride photos' : 'Enable ride photos',
            ),
          ),
          if (!trip.isJourneyActive)
            const Text(
              'Start a ride on the Dashboard to enable automatic photos.',
            ),
          TextButton(
            onPressed: openAppSettings,
            child: const Text('Camera and location permissions'),
          ),
          const Text(
            'Targets 4 photos before and 4 after each mapped hazard, about 0.5 seconds apart. GPS accuracy, camera speed and interruptions can reduce the set. Previously unknown hazards cannot have advance photos in this mode.',
          ),
          const SizedBox(height: 8),
          const Text(
            'An ongoing Android notification shows when capture is enabled. Force-stop, device shutdown or camera access by another app may interrupt it. Images stay on this phone.',
          ),
          const SizedBox(height: 24),
          const Text(
            'Recent event photos',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          if (photos.isEmpty)
            const Text(
              'Photo sets appear here after you pass a mapped hazard.',
            ),
          for (final eventId
              in photos.map((p) => p.linkedEventId).whereType<int>().toSet())
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text('Event #$eventId'),
              subtitle: Text(
                '${photos.where((p) => p.linkedEventId == eventId).length} recent photos • tap to review',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                final db = ref.read(appDatabaseProvider);
                final event = await (db.select(
                  db.eventRecords,
                )..where((t) => t.id.equals(eventId))).getSingleOrNull();
                if (context.mounted && event != null) {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => EventDetailScreen(event: event),
                    ),
                  );
                }
              },
            ),
        ],
      ),
    );
  }
}
