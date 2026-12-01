import 'dart:async';
import 'dart:math' as math;

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:latlong2/latlong.dart';

class SharedRoadEvent {
  final String eventType;
  final String id;
  final String status;
  final double latitude;
  final double longitude;
  final int independentDriverCount;
  final int reportCount;
  final DateTime firstObservedAt;
  final DateTime lastObservedAt;

  const SharedRoadEvent({
    this.eventType = 'road_impact',
    required this.id,
    required this.status,
    required this.latitude,
    required this.longitude,
    required this.independentDriverCount,
    required this.reportCount,
    required this.firstObservedAt,
    required this.lastObservedAt,
  });
}

/// Read-only driver feed. Client apps cannot create or update shared hazards.
class SupabaseSharedRoadEventRepository {
  static const radiusM = 10000.0;
  static const maxResults = 200;

  final SupabaseClient client;

  SupabaseSharedRoadEventRepository(this.client);

  Stream<List<SharedRoadEvent>> watchNearby(
    LatLng center, {
    Duration refreshInterval = const Duration(seconds: 20),
  }) {
    late StreamController<List<SharedRoadEvent>> controller;
    Timer? timer;
    var cancelled = false;
    Future<void> refresh() async {
      try {
        final events = await fetchNearby(center);
        if (!cancelled) controller.add(events);
      } catch (error, stackTrace) {
        // Keep the subscription alive after an offline request. The next poll
        // can recover without moving the map or reopening the screen.
        if (!cancelled) controller.addError(error, stackTrace);
      } finally {
        if (!cancelled) timer = Timer(refreshInterval, refresh);
      }
    }

    controller = StreamController<List<SharedRoadEvent>>(
      onListen: refresh,
      onCancel: () {
        cancelled = true;
        timer?.cancel();
      },
    );
    return controller.stream;
  }

  Future<List<SharedRoadEvent>> fetchNearby(LatLng center) async {
    final rows = await client
        .rpc(
          'nearby_road_events',
          params: {'lat': center.latitude, 'lon': center.longitude},
        )
        .timeout(const Duration(seconds: 15));
    return (rows as List)
        .map((row) {
          final data = Map<String, dynamic>.from(row as Map);
          return SharedRoadEvent(
            id: data['id'] as String,
            eventType: data['eventType'] as String? ?? 'road_impact',
            status: data['status'] as String,
            latitude: (data['latitude'] as num).toDouble(),
            longitude: (data['longitude'] as num).toDouble(),
            independentDriverCount: (data['independentDriverCount'] as num)
                .toInt(),
            reportCount: (data['reportCount'] as num).toInt(),
            firstObservedAt: DateTime.parse(data['firstObservedAt'] as String)
                .toUtc(),
            lastObservedAt: DateTime.parse(data['lastObservedAt'] as String)
                .toUtc(),
          );
        })
        .where(
          (event) =>
              event.status == 'verified' &&
              _distanceM(center, LatLng(event.latitude, event.longitude)) <=
                  radiusM,
        )
        .toList();
  }

  static double _distanceM(LatLng a, LatLng b) {
    const earthRadiusM = 6371008.8;
    final lat1 = a.latitude * math.pi / 180;
    final lat2 = b.latitude * math.pi / 180;
    final dLat = lat2 - lat1;
    final dLon = (b.longitude - a.longitude) * math.pi / 180;
    final h =
        math.pow(math.sin(dLat / 2), 2) +
        math.cos(lat1) * math.cos(lat2) * math.pow(math.sin(dLon / 2), 2);
    return 2 * earthRadiusM * math.asin(math.min(1, math.sqrt(h)));
  }
}
