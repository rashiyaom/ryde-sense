import '../../core/config/supabase_config.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../../data/repositories/supabase_shared_road_event_repository.dart';

final sharedRoadEventsProvider = StreamProvider.autoDispose
    .family<List<SharedRoadEvent>, ({double latitude, double longitude})?>((
      ref,
      viewport,
    ) {
      if (!SupabaseConfig.isConfigured || viewport == null) {
        return const Stream.empty();
      }
      final repository = SupabaseSharedRoadEventRepository(
        SupabaseConfig.client,
      );
      return repository.watchNearby(
        LatLng(viewport.latitude, viewport.longitude),
      );
    });
