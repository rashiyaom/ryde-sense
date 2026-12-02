import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'supabase_repository_resilience_test.dart' show authResponse, uid;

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
      await (db.update(db.trips)..where((t) => t.id.equals(trip))).write(TripsCompanion(endTimeUtc: Value(now)));
      final reviewId = await db.into(db.liveEventReviews).insert(LiveEventReviewsCompanion.insert(
        tripId: trip, eventId: Value(event), eventType: 'bump', detectedAtUtc: now,
        confidence: .9, sensorFeaturesJson: '{}'));
      final report = await CrowdEventReportRepository(db).queue(
        CrowdEventReportDraft(
          ownerUid: uid,
          tripId: trip,
          localReviewId: reviewId,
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
          (p) => (p['path'] as String).startsWith('$uid/${report.reportKey}/'),
        ),
        true,
      );
      expect(jsonEncode(payload), isNot(contains(root.path)));
      var registered = 0;
      var failPhoto = true;
      final client = SupabaseClient('https://example.test', 'public-test',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        postgrestOptions: const PostgrestClientOptions(retryEnabled: false),
        httpClient: MockClient((request) async {
          dynamic body;
          var code = 200;
          if (request.url.path.startsWith('/auth/')) { body = authResponse(); }
          else if (request.url.path.endsWith('attach_crowd_photos')) {
            registered++;
            final args = jsonDecode(request.body);
            expect(args['consented'], true);
            expect(args['photos'], hasLength(8));
            expect(request.body, isNot(contains(root.path)));
            body = [];
          } else {
            expect(request.url.path, contains('/storage/v1/object/community-evidence/$uid/'));
            code = failPhoto ? 400 : 200;
            body = failPhoto ? {'message':'test failure','statusCode':'400','error':'Bad Request'} : {'Key':'saved'};
          }
          return http.Response(jsonEncode(body),code,headers:{'content-type':'application/json'},request:request);
        }));
      addTearDown(client.dispose);
      await client.auth.signInWithPassword(email:'rider@example.com',password:'password123');
      final sync = SupabaseCrowdEventSyncService(local:CrowdEventReportRepository(db),client:client);
      await expectLater(sync.attachLatePhotos(report,consented:false),throwsStateError);
      expect(registered,0);
      await expectLater(sync.attachLatePhotos(report,consented:true),throwsA(isA<StorageException>()));
      failPhoto=false;
      expect(await sync.attachLatePhotos(report,consented:true),8);
      expect(registered,2);
      expect((await CrowdEventReportRepository(db).getById(report.id)).evidenceJson,consented);

    },
  );
}
