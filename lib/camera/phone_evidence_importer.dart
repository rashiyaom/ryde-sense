import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:latlong2/latlong.dart';

import '../data/local_db/database.dart';
import 'camera_capture_repository.dart';

/// Imports the native spool using explicit encounter, trip and event identities.
/// A retry after process death cannot duplicate a frame or attach it to a new ride.
class PhoneEvidenceImporter {
  PhoneEvidenceImporter(this.db, this.captures);
  final AppDatabase db;
  final CameraCaptureRepository captures;

  Future<int?> importEncounter(Map<String, dynamic> data) async {
    final key = data['key'] as String;
    final tripId = data['tripId'] as int;
    final trip = await (db.select(
      db.trips,
    )..where((t) => t.id.equals(tripId))).getSingleOrNull();
    // A deleted ride must not be resurrected by an old spool entry.
    if (trip == null) return null;
    final trigger = 'phone_gps:$key';
    var event =
        await (db.select(db.eventRecords)..where(
              (t) => t.tripId.equals(tripId) & t.triggerPhrase.equals(trigger),
            ))
            .getSingleOrNull();
    final photos = (data['photos'] as List).cast<Map<String, dynamic>>();
    final start = DateTime.fromMillisecondsSinceEpoch(
      data['startedAt'] as int,
      isUtc: true,
    );
    final lastFrameMs = photos.fold<int>(
      data['startedAt'] as int,
      (latest, photo) => (photo['capturedAt'] as int) > latest
          ? photo['capturedAt'] as int
          : latest,
    );
    final end = DateTime.fromMillisecondsSinceEpoch(
      data['endedAt'] as int? ?? lastFrameMs,
      isUtc: true,
    );
    if (event == null) {
      final id = await db
          .into(db.eventRecords)
          .insert(
            EventRecordsCompanion.insert(
              eventType: data['type'] as String,
              startTimestamp: start,
              endTimestamp: Value(end),
              tripId: Value(tripId),
              status: 'pending_confirmation',
              triggerPhrase: Value(trigger),
              classification: const Value('GPS photo context • unconfirmed'),
              startGpsLat: Value((data['latitude'] as num).toDouble()),
              startGpsLng: Value((data['longitude'] as num).toDouble()),
              computedParameters: Value(
                jsonEncode({
                  'photo_evidence': {
                    'encounter': key,
                    'road_event_id': data['roadEventId'],
                    'outcome': data['outcome'],
                    'frames': photos.map((p) => {...p}..remove('file')).toList(),
                    'expected_before': 4,
                    'expected_after': 4,
                    'timing': 'GPS estimated crossing; not proof of a detected impact',
                  },
                }),
              ),
            ),
          );
      event = await (db.select(
        db.eventRecords,
      )..where((t) => t.id.equals(id))).getSingle();
    }
    final directory = data['directory'] as String;
    for (final photo in photos) {
      final name = photo['file'] as String;
      if (p.basename(name) != name ||
          !RegExp(r'^(before|after)_[1-4]\.jpg$').hasMatch(name)) {
        throw const FormatException('Invalid photo spool filename');
      }
      final phase = photo['phase'] as String;
      if (phase != 'before' && phase != 'after' && phase != 'uncertain') {
        throw const FormatException('Invalid photo phase');
      }
      await captures.saveJpeg(
        bytes: await File(p.join(directory, name)).readAsBytes(),
        deviceId: 'phone:${data['lens']}',
        width: photo['width'] as int,
        height: photo['height'] as int,
        capturedAtUtc: DateTime.fromMillisecondsSinceEpoch(
          photo['capturedAt'] as int,
          isUtc: true,
        ),
        trigger: phase,
        linkedTripId: tripId,
        linkedEventId: event.id,
        stableCaptureKey: 'phone:$key:${photo['plannedPhase'] ?? phase}:${photo['index']}',
      );
    }
    await reconcilePhotoContext(db, event);
    return event.id;
  }
}

/// May run again after late sensor writes; no image files need re-importing.
Future<void> reconcilePhotoContext(AppDatabase db, EventRecord event) async {
  if (event.tripId == null || event.startGpsLat == null || event.startGpsLng == null) return;
    // Associate only a unique same-kind detection in the encounter interval,
    // with a nearby accepted GPS fix. Preserve both original event identities.
    final candidates = await (db.select(db.eventRecords)..where((r) =>
        r.tripId.equals(event.tripId!) & r.eventType.equals(event.eventType) &
        r.triggerPhrase.equals('live_sensor') &
        r.startTimestamp.isSmallerOrEqualValue(event.endTimestamp ?? event.startTimestamp) &
        r.endTimestamp.isBiggerOrEqualValue(event.startTimestamp))).get();
    final nearby = candidates.where((r) => r.startGpsLat != null && r.startGpsLng != null &&
        const Distance().as(LengthUnit.Meter,
          LatLng(r.startGpsLat!, r.startGpsLng!),
          LatLng(event.startGpsLat!, event.startGpsLng!)) <= 15).toList();
    final metadata = jsonDecode(event.computedParameters ?? '{}') as Map<String, dynamic>;
    final evidence = Map<String, dynamic>.from(metadata['photo_evidence'] as Map);
    evidence['sensor_event_id'] = nearby.length == 1 ? nearby.single.id : null;
    evidence['association'] = nearby.length == 1
        ? 'unique same-type event within encounter and 15 m; context only'
        : nearby.isEmpty ? 'no matching sensor event' : 'ambiguous; not linked';
    metadata['photo_evidence'] = evidence;
    await (db.update(db.eventRecords)..where((r) => r.id.equals(event.id)))
        .write(EventRecordsCompanion(computedParameters: Value(jsonEncode(metadata))));

}

Future<void> reconcileTripPhotoContext(AppDatabase db, int tripId) async {
  final events = await (db.select(db.eventRecords)..where((e) =>
      e.tripId.equals(tripId) & e.triggerPhrase.like('phone_gps:%'))).get();
  for (final event in events) { await reconcilePhotoContext(db, event); }
}
