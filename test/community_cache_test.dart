import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ride_sensor_capture/data/local_db/database.dart';
import 'package:ride_sensor_capture/data/repositories/supabase_shared_road_event_repository.dart';
import 'package:ride_sensor_capture/features/live_events/community_cache.dart';
import 'package:ride_sensor_capture/prealert/road_event_registry.dart';

void main() {
  late AppDatabase db;
  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() => db.close());
  SharedRoadEvent hazard(String id, {String status = 'verified'}) =>
      SharedRoadEvent(
        id: id,
        eventType: 'bump',
        status: status,
        latitude: 12.97,
        longitude: 77.59,
        independentDriverCount: 2,
        reportCount: 2,
        firstObservedAt: DateTime.now().toUtc(),
        lastObservedAt: DateTime.now().toUtc(),
      );
  test('only verified community hazards reach warning and camera source with stable IDs', () async {
    await replaceCommunityCache(db, [
      hazard('a'),
      hazard('b', status: 'candidate'),
    ]);
    final first = await db.select(db.roadEvents).get();
    expect(first, hasLength(1));
    final alerts = await RoadEventRegistry(db)
        .loadCandidates(latitude: 12.97, longitude: 77.59, radiusMeters: 1000);
    expect(alerts, hasLength(1));
    await replaceCommunityCache(db, [hazard('a')]);
    expect((await db.select(db.roadEvents).get()).single.id, first.single.id);
  });
  test(
    'withdrawn remote hazards are removed but personal hazards survive',
    () async {
      await db
          .into(db.roadEvents)
          .insert(
            RoadEventsCompanion.insert(
              eventType: 'bump',
              latitude: 12.97,
              longitude: 77.59,
              detectedAtUtc: DateTime.now(),
            ),
          );
      await replaceCommunityCache(db, [hazard('a')]);
      await replaceCommunityCache(db, []);
      expect(await db.select(db.roadEvents).get(), hasLength(1));
    },
  );
  test(
    'stale community cache cannot trigger warnings even before cleanup',
    () async {
      await replaceCommunityCache(db, [hazard('a')]);
      await db
          .update(db.roadEvents)
          .write(
            RoadEventsCompanion(
              note: Value(
                jsonEncode({
                  'cachedAt': DateTime.now()
                      .subtract(const Duration(hours: 2))
                      .toIso8601String(),
                }),
              ),
            ),
          );
      expect(
        await RoadEventRegistry(
          db,
        ).loadCandidates(latitude: 12.97, longitude: 77.59, radiusMeters: 1000),
        isEmpty,
      );
      await expireCommunityCache(db);
      expect(await db.select(db.roadEvents).get(), isEmpty);
    },
  );
}
