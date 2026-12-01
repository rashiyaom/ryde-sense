import 'dart:async';
import '../../camera/event_evidence_query.dart';
import '../../camera/phone_evidence_importer.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/config/supabase_config.dart';
import '../../data/local_db/database.dart';
import '../../data/repositories/crowd_event_report_repository.dart';
import '../../data/repositories/supabase_crowd_event_sync_service.dart';
import '../../data/repositories/supabase_shared_road_event_repository.dart';
import '../../providers/db_providers.dart';
import '../../providers/pre_alert_providers.dart';
import '../../location/location_service.dart';
import 'live_event_providers.dart';
import 'community_cache.dart';

final communityServiceProvider = Provider<CommunityService?>((ref) {
  if (!SupabaseConfig.isConfigured) return null;
  final service = CommunityService(
    ref.watch(appDatabaseProvider),
    ref.watch(crowdEventReportRepositoryProvider),
    ref.watch(crowdEventSyncServiceProvider),
    ref.watch(locationServiceProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});
final communityStatusProvider = StreamProvider<String>(
  (ref) =>
      ref.watch(communityServiceProvider)?.messages.stream ??
      const Stream.empty(),
);

/// App-wide durable outbox retries and verified-hazard cache, independent of map navigation.
class CommunityService with WidgetsBindingObserver {
  CommunityService(this.db, this.outbox, this.sync, this.location) {
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 20), (_) => run());
    _reviews = db.select(db.liveEventReviews).watch().listen((_) {
      unawaited(_queueConfirmed());
      unawaited(run());
    });
    _auth = SupabaseConfig.client.auth.onAuthStateChange.listen((_) {
      _owner = null;
      run();
    });
    unawaited(run());
  }
  final AppDatabase db;
  final CrowdEventReportRepository outbox;
  final SupabaseCrowdEventSyncService sync;
  final LocationService location;
  final messages = StreamController<String>.broadcast();
  Timer? _timer;
  StreamSubscription? _reviews, _auth;
  bool _busy = false, _disposed = false;
  bool _queueing = false;
  bool _uploading = false;
  String? _owner;
  DateTime _sessionStart = DateTime.now().toUtc();
  Map<String, dynamic> _settings = {};
  File? _file;
  Future<void>? _loading;
  Future<void> _writes = Future.value();
  bool get enabled => _owner != null && _settings['enabled:$_owner'] == true;
  Future<void> _load() => _loading ??= _loadSettings();
  Future<void> _loadSettings() async {
    if (_file != null) return;
    _file = File(
      '${(await getApplicationSupportDirectory()).path}/community_preferences.json',
    );
    if (await _file!.exists()) {
      _settings =
          jsonDecode(await _file!.readAsString()) as Map<String, dynamic>;
    }
  }

  Future<void> _save() {
    final snapshot = jsonEncode(_settings);
    final next = _writes.catchError((Object _) {}).then((_) async {
      final file = _file!;
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.partial');
      await temp.writeAsString(snapshot, flush: true);
      await temp.rename(file.path);
    });
    _writes = next;
    return next;
  }

  bool get photosEnabled =>
      _owner != null && _settings['photos:$_owner'] == true;
  Future<void> setPhotosEnabled(bool value) async {
    await _load();
    final uid = SupabaseConfig.client.auth.currentUser?.id;
    if (uid == null) return;
    _settings['photos:$uid'] = value;
    await _save();
  }

  Future<void> setEnabled(bool value) async {
    await _load();
    final uid = SupabaseConfig.client.auth.currentUser?.id;
    if (uid == null) return;
    _owner = uid;
    _settings['enabled:$uid'] = value;
    _settings['since:$uid'] = DateTime.now().toUtc().toIso8601String();
    await _save();
    if (!messages.isClosed) {
      messages.add(
        value
            ? 'Automatic sharing enabled for new confirmed events'
            : 'Automatic sharing off',
      );
    }
    await run();
  }

  Future<void> withdraw(String key) async {
    await _load();
    final uid = SupabaseConfig.client.auth.currentUser?.id;
    if (uid == null) return;
    _settings['withdraw:$uid:$key'] = true;
    await _save();
    await run();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(run());
  }

  Future<void> _queueConfirmed() async {
    if (_queueing || _disposed) return;
    _queueing = true;
    try {
      await _load();
      final uid = SupabaseConfig.client.auth.currentUser?.id;
      if (uid == null) return;
      if (_owner != uid) {
        _owner = uid;
        _sessionStart = DateTime.now().toUtc();
      }
      if (enabled) {
        final optedAt =
            DateTime.tryParse(_settings['since:$uid'] as String? ?? '') ??
            _sessionStart;
        final rows = await db.select(db.liveEventReviews).get();
        for (final r in rows) {
          // Ownership is captured in the same transaction as the detection.
          // Historical rows without an owner cannot be silently claimed on login.
          final event = r.eventId == null ? null : await (db.select(db.eventRecords)
            ..where((t) => t.id.equals(r.eventId!))).getSingleOrNull();
          final metadata = jsonDecode(event?.computedParameters ?? '{}') as Map;
          final trip = await (db.select(db.trips)
            ..where((t) => t.id.equals(r.tripId))).getSingleOrNull();
          if (metadata['capture_owner_uid'] != uid ||
              r.detectedAtUtc.isBefore(optedAt) ||
              trip?.endTimeUtc == null ||
              r.confirmed != true ||
              r.reviewStatus == 'discarded' ||
              r.latitude == null ||
              r.longitude == null ||
              r.gpsAccuracyM == null ||
              r.gpsAccuracyM! <= 0 ||
              r.gpsAccuracyM! > 15 ||
              await outbox.hasReportForReview(r.id)) {
            continue;
          }
          await reconcileTripPhotoContext(db, r.tripId);
          await outbox.queue(
            CrowdEventReportDraft(
              ownerUid: uid,
              eventType: r.eventType,
              localReviewId: r.id,
              tripId: r.tripId,
              latitude: r.latitude!,
              longitude: r.longitude!,
              horizontalAccuracyM: r.gpsAccuracyM!,
              observedAtUtc: r.detectedAtUtc,
              source: 'ml',
              evidenceKind: 'imu_impact',
              evidenceConfidence: r.confidence,
              evidenceJson: await buildCommunityEvidence(
                db,
                r.eventId,
                r.sensorFeaturesJson,
                includePhotos: photosEnabled,
              ),
              driverConfirmed: true,
              locationShareConsented: true,
            ),
          );
        }
      }
    } catch (error) {
      if (!messages.isClosed) {
        messages.add('Could not queue an observation: $error');
      }
    } finally {
      _queueing = false;
    }
  }

  Future<void> run() async {
    if (_busy || _disposed) return;
    _busy = true;
    try {
      await _load();
      final client = SupabaseConfig.client;
      final uid = client.auth.currentUser?.id;
      if (uid == null) return;
      if (_owner != uid) {
        _owner = uid;
        _sessionStart = DateTime.now().toUtc();
      }
      await _queueConfirmed();
      for (final key
          in _settings.keys
              .where((k) => k.startsWith('withdraw:$uid:'))
              .toList()) {
        await client
            .rpc(
              'withdraw_crowd_report',
              params: {'report_key': key.substring('withdraw:$uid:'.length)},
            )
            .timeout(const Duration(seconds: 15));
        _settings.remove(key);
        await _save();
      }
      await sync.refreshUploadedResults();
      final fix = location.currentFix;
      if (fix != null &&
          DateTime.now().toUtc().difference(fix.timestampUtc).abs() <
              const Duration(minutes: 2)) {
        final hazards = await SupabaseSharedRoadEventRepository(client)
            .fetchNearby(LatLng(fix.latitude, fix.longitude));
        if (_disposed || client.auth.currentUser?.id != uid) return;
        await replaceCommunityCache(db, hazards);
      }
      // Uploads have their own worker so a slow JPEG cannot block the next
      // withdrawal/cache tick. The sync service also coalesces concurrent calls.
      if (!_uploading) {
        _uploading = true;
        unawaited(sync.syncPendingReports(limit: 1).then((uploaded) {
          if (!messages.isClosed) messages.add(uploaded.failed > 0
              ? 'Reports saved locally; retrying automatically'
              : 'Community sync up to date');
        }).catchError((Object error) {
          if (!messages.isClosed) messages.add('Upload will retry: $error');
        }).whenComplete(() => _uploading = false));
      }
    } catch (error) {
      if (!messages.isClosed) messages.add('Community sync will retry: $error');
    } finally {
      // Never keep remote hazards usable indefinitely when offline.
      try {
        await expireCommunityCache(db);
      } catch (_) {}
      _busy = false;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _reviews?.cancel();
    _auth?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    messages.close();
  }
}

Future<String> buildCommunityEvidence(
  AppDatabase db,
  int? eventId,
  String sensorJson, {
  required bool includePhotos,
}) async {
  if (!includePhotos || eventId == null) return sensorJson;
  final photos = await eventEvidenceQuery(db, eventId).get();
  return jsonEncode({
    'sensor': jsonDecode(sensorJson),
    'photoShareConsented': true,
    'photos': photos
        .take(8)
        .map(
          (p) => {
            'id': p.id,
            'captureKey': p.captureKey,
            'phase': p.trigger,
            'capturedAt': p.capturedAtUtc.toIso8601String(),
          },
        )
        .toList(),
  });
}
