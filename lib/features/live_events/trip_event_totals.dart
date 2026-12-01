import 'package:drift/drift.dart';
import '../../data/local_db/database.dart';
import '../trips/experimental_ride_score.dart';

/// Keep trip history counts consistent after event confirmation or editing.
Future<void> refreshTripEventTotals(AppDatabase db, int tripId) async {
  final trip = await (db.select(db.trips)..where((t) => t.id.equals(tripId))).getSingleOrNull();
  if (trip == null) return;
  final rows = await (db.select(db.eventRecords)
    ..where((t) => t.tripId.equals(tripId) & t.status.equals('completed'))).get();
  int count(bool Function(EventRecord) matches) => rows.where(matches).length;
  final bumps = count((e) => e.eventType.contains('bump') || e.eventType == 'pothole');
  final turns = count((e) => e.eventType.contains('turn') && (e.classification ?? '').toLowerCase().contains('sharp'));
  final brakes = count((e) => e.eventType.contains('brak') || (e.eventType.toLowerCase() == 'speedtest' && e.classification == 'braking'));
  final distance = trip.distanceMeters / 1000;
  final samples = await db.customSelect('''
    SELECT count(*) AS n FROM sensor_readings WHERE trip_id = ?
      AND device_type = 'watch' AND accel_x IS NOT NULL AND accel_y IS NOT NULL AND accel_z IS NOT NULL
    GROUP BY device_id ORDER BY n DESC LIMIT 1
  ''', variables: [Variable(tripId)], readsFrom: {db.sensorReadings}).getSingleOrNull();
  bool sharp(EventRecord e) => (e.classification ?? '').toLowerCase().contains('sharp');
  final pending = await (db.select(db.liveEventReviews)..where((r) =>
      r.tripId.equals(tripId) & r.confirmed.isNull() & r.reviewStatus.equals('pending'))).get();
  final score = ExperimentalRideScore.calculate(distanceKm: distance,
    durationSeconds: trip.durationSeconds, imuSamples: samples?.read<int>('n') ?? 0,
    harshBrakes: count((e) => e.eventType == 'braking' ||
      (e.eventType.toLowerCase() == 'speedtest' && e.classification == 'braking')),
    harshTurns: count((e) => e.eventType.contains('turn') && sharp(e)),
    harshAccelerations: count((e) => e.eventType == 'acceleration'));
  await (db.update(db.trips)..where((t) => t.id.equals(tripId))).write(TripsCompanion(
    totalEventsCount: Value(rows.length), bumpCount: Value(bumps), harshTurnCount: Value(turns),
    harshBrakeCount: Value(brakes), harshAccelCount: Value(count((e) => e.eventType.contains('accel'))),
    confirmedEventCount: Value(count((e) => e.crossConfirmed)),
    eventsPerKm: Value(distance > .05 ? rows.length / distance : null),
    driverScore: Value(trip.endTimeUtc == null || pending.isNotEmpty ? null : score),
  ));
}
