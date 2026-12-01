import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../data/local_db/database.dart';
import '../providers/db_providers.dart';
import '../providers/camera_providers.dart';
import 'phone_evidence_importer.dart';
import '../features/live_events/community_cache.dart';

class PhoneEvidenceState {
  const PhoneEvidenceState({
    this.running = false,
    this.busy = false,
    this.message = 'Camera off',
    this.lens = 'rear',
  });
  final bool running;
  final bool busy;
  final String message;
  final String lens;
}

final phoneEvidenceProvider =
    StateNotifierProvider<PhoneEvidenceController, PhoneEvidenceState>((ref) {
      final db = ref.watch(appDatabaseProvider);
      return PhoneEvidenceController(
        db,
        PhoneEvidenceImporter(db, ref.watch(cameraCaptureRepositoryProvider)),
      );
    });

class PhoneEvidenceController extends StateNotifier<PhoneEvidenceState> {
  PhoneEvidenceController(this.db, this.importer)
    : super(const PhoneEvidenceState()) {
    if (Platform.isAndroid) {
      _timer = Timer.periodic(const Duration(seconds: 2), (_) => refresh());
      unawaited(refresh());
      _hazards = db.select(db.roadEvents).watch().listen((rows) {
        _hazardJson = jsonEncode(
          rows
              .where(communityCacheFresh)
              .where(
                (r) =>
                    !kReleaseMode ||
                    (r.source != 'benchmark' &&
                        !(r.note?.startsWith('Benchmark Track:') ?? false)),
              )
              .map(
                (r) => {
                  'id': r.id,
                  if (r.source.startsWith('community:'))
                    'validUntil': DateTime.parse(
                      (jsonDecode(r.note!) as Map)['cachedAt'] as String,
                    ).add(const Duration(hours: 1)).millisecondsSinceEpoch,
                  'type': r.eventType,
                  'latitude': r.latitude,
                  'longitude': r.longitude,
                },
              )
              .toList(),
        );
        if (state.running) unawaited(_updateHazards());
      });
    }
  }
  static const channel = MethodChannel('ride_sensor_capture/phone_evidence');
  final AppDatabase db;
  final PhoneEvidenceImporter importer;
  Timer? _timer;
  StreamSubscription<List<RoadEvent>>? _hazards;
  String _hazardJson = '[]';
  bool _refreshing = false;

  void selectLens(String lens) {
    if (state.running || state.busy) return;
    state = PhoneEvidenceState(lens: lens);
  }

  Future<void> start(int tripId) async {
    if (!Platform.isAndroid || state.busy || state.running) return;
    final lens = state.lens;
    state = PhoneEvidenceState(
      busy: true,
      lens: lens,
      message: 'Requesting camera and precise GPS access',
    );
    try {
      final permissions = await [
        Permission.camera,
        Permission.locationWhenInUse,
      ].request();
      if (!(permissions[Permission.camera]?.isGranted ?? false) ||
          !(permissions[Permission.locationWhenInUse]?.isGranted ?? false)) {
        throw StateError(
          'Camera and precise location access are needed. Allow them in app settings, then retry.',
        );
      }
      await Permission.notification.request();
      await channel.invokeMethod<void>('start', {
        'tripId': tripId,
        'lens': lens,
        'hazards': _hazardJson,
      });
      if (mounted) {
        state = PhoneEvidenceState(
          running: true,
          lens: lens,
          message: 'Starting camera',
        );
      }
    } catch (error) {
      if (mounted) state = PhoneEvidenceState(lens: lens, message: '$error');
    }
  }

  Future<void> stop() async {
    if (!Platform.isAndroid) return;
    await channel.invokeMethod<void>('stop');
    // The service finishes its durable manifests on its worker before exiting.
    var stopped = false;
    for (var i = 0; i < 30; i++) {
      final status = await channel.invokeMapMethod<String, dynamic>('status');
      if (status?['running'] != true) {
        stopped = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!stopped) {
      throw StateError('Camera is still stopping; retry in a moment.');
    }
    while (_refreshing) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await refresh();
    final remaining = await channel.invokeListMethod<String>('pending') ?? [];
    if (remaining.isNotEmpty) {
      throw StateError('Photos are still awaiting import; retry ending the ride.');
    }
  }

  Future<void> _updateHazards() async {
    try {
      await channel.invokeMethod<void>('hazards', _hazardJson);
    } catch (error) {
      if (mounted) {
        state = PhoneEvidenceState(
          running: state.running,
          lens: state.lens,
          message: 'Hazard sync failed: $error',
        );
      }
    }
  }

  Future<void> refresh() async {
    if (_refreshing || !mounted || !Platform.isAndroid || state.busy) return;
    _refreshing = true;
    try {
      final status = await channel.invokeMapMethod<String, dynamic>('status');
      if (!mounted || state.busy) return;
      state = PhoneEvidenceState(
        running: status?['running'] == true,
        lens: status?['lens'] as String? ?? state.lens,
        message: status?['message'] as String? ?? 'Camera off',
      );
      final pending = await channel.invokeListMethod<String>('pending') ?? [];
      Object? recoveryError;
      for (final raw in pending) {
        try {
          final data = jsonDecode(raw) as Map<String, dynamic>;
          await importer.importEncounter(data);
          await channel.invokeMethod<void>('acknowledge', data['key']);
        } catch (error) {
          recoveryError = error;
        }
      }
      if (recoveryError != null) throw recoveryError;
    } catch (error) {
      if (mounted) {
        state = PhoneEvidenceState(
          running: state.running,
          lens: state.lens,
          message: 'Photo recovery needs attention: $error',
        );
      }
    } finally {
      _refreshing = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _hazards?.cancel();
    // The foreground service deliberately survives Activity destruction.
    super.dispose();
  }
}
