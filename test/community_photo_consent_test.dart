import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ride_sensor_capture/camera/camera_capture_repository.dart';
import 'package:ride_sensor_capture/data/local_db/database.dart';
import 'package:ride_sensor_capture/data/repositories/sensor_repository_impl.dart';
import 'package:ride_sensor_capture/data/repositories/crowd_event_report_repository.dart';
import 'package:ride_sensor_capture/data/repositories/supabase_crowd_event_sync_service.dart';
import 'package:ride_sensor_capture/features/live_events/community_service.dart';

void main() {
  test(
    'photo sharing is opt-in, capped, and never sends local file paths',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final sensors = SensorRepositoryImpl(db);
      addTearDown(sensors.dispose);
      final root = await Directory.systemTemp.createTemp('community-consent-');
      addTearDown(() => root.delete(recursive: true));
      final now = DateTime.now().toUtc();
      final trip = await db
          .into(db.trips)
          .insert(TripsCompanion.insert(startTimeUtc: now));
      final event = await db
          .into(db.eventRecords)
          .insert(
            EventRecordsCompanion.insert(
              eventType: 'bump',
              startTimestamp: now,
              status: 'pending_confirmation',
              tripId: Value(trip),
            ),
          );
      final photos = CameraCaptureRepository(db, sensors, storageRoot: root);
      for (var i = 0; i < 9; i++) {
        await photos.saveJpeg(
          bytes: Uint8List.fromList([255, 216, 255, 217]),
          deviceId: 'phone:rear',
          width: 1,
          height: 1,
          linkedTripId: trip,
          linkedEventId: event,
        );
      }
      expect(
        await buildCommunityEvidence(
          db,
          event,
          '{"peak":2}',
          includePhotos: false,
        ),
        '{"peak":2}',
      );
      final consented = await buildCommunityEvidence(
        db,
        event,
        '{"peak":2}',
        includePhotos: true,
      );
      final evidence = jsonDecode(consented);
      expect(evidence['photoShareConsented'], true);
      expect(evidence['photos'], hasLength(8));
      expect(consented, isNot(contains(root.path)));
      final report = await CrowdEventReportRepository(db).queue(
        CrowdEventReportDraft(
          ownerUid: 'owner',
          eventType: 'bump',
          latitude: 12,
          longitude: 77,
          horizontalAccuracyM: 5,
          observedAtUtc: now,
          source: 'camera',
          evidenceKind: 'rider_confirmed_context',
          evidenceJson: consented,
          driverConfirmed: true,
          locationShareConsented: true,
        ),
      );
      final payload = SupabaseCrowdEventSyncService.toSupabase(report);
      final mapped = payload['evidence'] as Map;
      expect(
        (mapped['photos'] as List).every(
          (p) => (p['path'] as String).startsWith('owner/${report.reportKey}/'),
        ),
        true,
      );
      expect(jsonEncode(payload), isNot(contains(root.path)));
    },
  );
}
