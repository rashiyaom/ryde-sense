import 'dart:convert';

import 'package:drift/drift.dart';

import '../../data/local_db/database.dart';
import '../../data/repositories/supabase_shared_road_event_repository.dart';

bool communityCacheFresh(RoadEvent row) {
  if (!row.source.startsWith('community:')) return true;
  try {
    final time = DateTime.parse(
      (jsonDecode(row.note ?? '{}') as Map)['cachedAt'] as String,
    );
    return DateTime.now().toUtc().difference(time).abs() <
        const Duration(hours: 1);
  } catch (_) {
    return false;
  }
}

Future<void> expireCommunityCache(AppDatabase db) async {
  final rows = await (db.select(
    db.roadEvents,
  )..where((r) => r.source.like('community:%'))).get();
  for (final r in rows.where((r) => !communityCacheFresh(r))) {
    await (db.delete(db.roadEvents)..where((t) => t.id.equals(r.id))).go();
  }
}

Future<void> replaceCommunityCache(
  AppDatabase db,
  List<SharedRoadEvent> hazards,
) => db.transaction(() async {
  final existing = await (db.select(
    db.roadEvents,
  )..where((r) => r.source.like('community:%'))).get();
  final valid = hazards
      .where(
        (h) =>
            h.status == 'verified' &&
            DateTime.now().toUtc().difference(h.lastObservedAt) <
                const Duration(days: 30),
      )
      .toList();
  final sources = valid.map((h) => 'community:${h.id}').toSet();
  for (final row in existing.where((r) => !sources.contains(r.source))) {
    await (db.delete(db.roadEvents)..where((r) => r.id.equals(row.id))).go();
  }
  for (final h in valid) {
    final match = existing.where((r) => r.source == 'community:${h.id}');
    final data = RoadEventsCompanion.insert(
      eventType: h.eventType,
      latitude: h.latitude,
      longitude: h.longitude,
      source: Value('community:${h.id}'),
      detectedAtUtc: h.lastObservedAt,
      // Cache freshness lives in note; alert timestamps belong to the warning engine.
      note: Value(
        jsonEncode({
          'communityId': h.id,
          'cachedAt': DateTime.now().toUtc().toIso8601String(),
        }),
      ),
      confidence: const Value(1),
    );
    if (match.isEmpty) {
      await db.into(db.roadEvents).insert(data);
    } else {
      await (db.update(
        db.roadEvents,
      )..where((r) => r.id.equals(match.first.id))).write(data);
    }
  }
});
