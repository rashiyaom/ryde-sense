import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ride_sensor_capture/camera/camera_capture_repository.dart';
import 'package:ride_sensor_capture/camera/phone_evidence_importer.dart';
import 'package:ride_sensor_capture/data/local_db/database.dart';
import 'package:ride_sensor_capture/data/repositories/sensor_repository_impl.dart';

void main() {
  late AppDatabase db;
  late SensorRepositoryImpl sensors;
  late Directory root;
  late CameraCaptureRepository captures;
  late PhoneEvidenceImporter importer;
  late int trip;
  late Map<String, dynamic> manifest;
  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    sensors = SensorRepositoryImpl(db);
    root = await Directory.systemTemp.createTemp('phone-evidence-test');
    captures = CameraCaptureRepository(
      db,
      sensors,
      storageRoot: Directory('${root.path}/saved'),
    );
    importer = PhoneEvidenceImporter(db, captures);
    trip = await db
        .into(db.trips)
        .insert(TripsCompanion.insert(startTimeUtc: DateTime.utc(2026)));
    final photos = <Map<String, dynamic>>[];
    for (final phase in ['before', 'after']) {
      for (var index = 1; index <= 4; index++) {
        final name = '${phase}_$index.jpg';
        await File('${root.path}/$name')
            .writeAsBytes([0xff, 0xd8, index, 0xff, 0xd9]);
        photos.add({
          'file': name,
          'phase': phase,
          'index': index,
          'capturedAt': 1000 + index,
          'width': 1280,
          'height': 720,
        });
      }
    }
    manifest = {
      'key': 'encounter-a',
      'tripId': trip,
      'roadEventId': 42,
      'type': 'bump',
      'latitude': 19.0,
      'longitude': 72.0,
      'startedAt': 1000,
      'endedAt': 8000,
      'lens': 'rear',
      'outcome': 'complete',
      'directory': root.path,
      'photos': photos,
    };
  });
  tearDown(() async {
    sensors.dispose();
    await db.close();
    await root.delete(recursive: true);
  });

  test('imports eight frames with stable links and does not confirm a GPS prediction', () async {
    final eventId = await importer.importEncounter(manifest);
    final rows = await captures.watchForEvent(eventId!).first;
    expect(rows, hasLength(8));
    expect(rows.where((r) => r.trigger == 'before'), hasLength(4));
    expect(rows.where((r) => r.trigger == 'after'), hasLength(4));
    expect(rows.every((r) => r.tripId == trip), isTrue);
    final event = await (db.select(
      db.eventRecords,
    )..where((t) => t.id.equals(eventId))).getSingle();
    expect(event.status, 'pending_confirmation');
    expect(event.crossConfirmed, isFalse);
    expect(await importer.importEncounter(manifest), eventId);
    expect(await db.select(db.cameraCaptures).get(), hasLength(8));
    expect(await db.select(db.eventRecords).get(), hasLength(1));
  });

  test('unique sensor event exposes context without merging labels', () async {
    final sensorId = await db.into(db.eventRecords).insert(EventRecordsCompanion.insert(
      eventType: 'bump', startTimestamp: DateTime.fromMillisecondsSinceEpoch(2000, isUtc: true),
      endTimestamp: Value(DateTime.fromMillisecondsSinceEpoch(4000, isUtc: true)),
      tripId: Value(trip), status: 'pending_confirmation',
      triggerPhrase: const Value('live_sensor'),
      startGpsLat: const Value(19), startGpsLng: const Value(72)));
    final contextId = await importer.importEncounter(manifest);
    expect(contextId, isNot(sensorId));
    expect(await captures.watchForEvent(sensorId).first, hasLength(8));
    expect(await captures.watchForEvent(contextId!).first, hasLength(8));
    expect((await db.select(db.eventRecords).get()).every((e) => e.status == 'pending_confirmation'), true);
  });

  test('uncertain phases retain eight distinct planned frame identities', () async {
    for (final photo in manifest['photos'] as List) {
      photo['plannedPhase'] = photo['phase'];
      photo['phase'] = 'uncertain';
    }
    final id = await importer.importEncounter(manifest);
    final rows = await captures.watchForEvent(id!).first;
    expect(rows, hasLength(8));
    expect(rows.map((r) => r.captureKey).toSet(), hasLength(8));
    expect(rows.every((r) => r.trigger == 'uncertain'), true);
    await importer.importEncounter(manifest);
    expect(await captures.watchForEvent(id).first, hasLength(8));
  });
  test('ambiguous nearby detections never borrow each others photo evidence', () async {
    final ids = <int>[];
    for (var i = 0; i < 2; i++) {
      ids.add(await db.into(db.eventRecords).insert(EventRecordsCompanion.insert(
        eventType: 'bump', startTimestamp: DateTime.fromMillisecondsSinceEpoch(2000 + i * 500, isUtc: true),
        endTimestamp: Value(DateTime.fromMillisecondsSinceEpoch(4000 + i * 500, isUtc: true)),
        tripId: Value(trip), status: 'pending_confirmation', triggerPhrase: const Value('live_sensor'),
        startGpsLat: const Value(19), startGpsLng: const Value(72))));
    }
    final context = await importer.importEncounter(manifest);
    expect(await captures.watchForEvent(context!).first, hasLength(8));
    for (final id in ids) { expect(await captures.watchForEvent(id).first, isEmpty); }
  });

  test('recovery after a partial import resumes without duplicates', () async {
    final broken = File('${root.path}/after_3.jpg');
    await broken.delete();
    await expectLater(
      importer.importEncounter(manifest),
      throwsA(isA<FileSystemException>()),
    );
    expect(await db.select(db.cameraCaptures).get(), hasLength(6));
    await broken.writeAsBytes([0xff, 0xd8, 3, 0xff, 0xd9]);
    await importer.importEncounter(manifest);
    expect(await db.select(db.cameraCaptures).get(), hasLength(8));
    expect(await db.select(db.eventRecords).get(), hasLength(1));
  });

  test(
    'nearby encounters stay separate even when another ride is active',
    () async {
      final newer = await db
          .into(db.trips)
          .insert(TripsCompanion.insert(startTimeUtc: DateTime.utc(2027)));
      sensors.setActiveTripId(newer);
      final first = await importer.importEncounter(manifest);
      final second = await importer.importEncounter({
        ...manifest,
        'key': 'encounter-b',
        'roadEventId': 43,
      });
      expect(first, isNot(second));
      final rows = await db.select(db.cameraCaptures).get();
      expect(rows, hasLength(16));
      expect(rows.every((r) => r.tripId == trip), isTrue);
      expect(await captures.watchForEvent(first!).first, hasLength(8));
      expect(await captures.watchForEvent(second!).first, hasLength(8));
    },
  );

  test('does not resurrect a deleted ride', () async {
    await (db.delete(db.trips)..where((t) => t.id.equals(trip))).go();
    expect(await importer.importEncounter(manifest), isNull);
    expect(await db.select(db.eventRecords).get(), isEmpty);
  });

  test('rejects cross-trip event links', () async {
    final event = await importer.importEncounter(manifest);
    await expectLater(
      captures.saveJpeg(
        bytes: Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]),
        deviceId: 'phone:rear',
        width: 1,
        height: 1,
        linkedTripId: trip + 1,
        linkedEventId: event,
      ),
      throwsStateError,
    );
  });

  test('records an interrupted encounter even with no usable photos', () async {
    final id = await importer.importEncounter({
      ...manifest,
      'photos': <Map<String, dynamic>>[],
      'outcome': 'incomplete: app interrupted',
    });
    expect(id, isNotNull);
    expect(await captures.watchForEvent(id!).first, isEmpty);
    final event = await (db.select(
      db.eventRecords,
    )..where((t) => t.id.equals(id))).getSingle();
    expect(event.computedParameters, contains('app interrupted'));
  });
  test(
    'interrupted recovery uses the last saved frame for the event end',
    () async {
      manifest.remove('endedAt');
      final id = await importer.importEncounter(manifest);
      final event = await (db.select(
        db.eventRecords,
      )..where((t) => t.id.equals(id!))).getSingle();
      expect(
        event.endTimestamp,
        DateTime.fromMillisecondsSinceEpoch(1004, isUtc: true),
      );
    },
  );
}
