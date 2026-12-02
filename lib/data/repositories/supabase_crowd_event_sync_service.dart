import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import '../../camera/event_evidence_query.dart';
import '../../camera/phone_evidence_importer.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/config/supabase_config.dart';

import '../local_db/database.dart';
import 'crowd_event_report_repository.dart';

class CrowdEventSyncResult {
  final int uploaded;
  final int failed;

  const CrowdEventSyncResult({required this.uploaded, required this.failed});
}

class CrowdReportServerResult {
  final String resultStatus;
  final String? sharedEventId;
  final String? verificationStatus;
  final String? reasonCode;

  const CrowdReportServerResult({
    required this.resultStatus,
    this.sharedEventId,
    this.verificationStatus,
    this.reasonCode,
  });

  static CrowdReportServerResult? fromMap(Map<String, dynamic> data) {
    final resultStatus = data['resultStatus'];
    if (resultStatus == 'published') {
      final sharedEventId = data['sharedEventId'];
      final verificationStatus = data['verificationStatus'];
      if (sharedEventId is! String ||
          verificationStatus is! String ||
          !const {
            'candidate',
            'corroborated',
            'verified',
            'disputed',
            'withdrawn',
          }.contains(verificationStatus)) {
        return null;
      }
      return CrowdReportServerResult(
        resultStatus: resultStatus,
        sharedEventId: sharedEventId,
        verificationStatus: verificationStatus,
      );
    }
    if (resultStatus == 'rejected' || resultStatus == 'stale') {
      return CrowdReportServerResult(
        resultStatus: resultStatus,
        reasonCode: data['reasonCode'] is String
            ? data['reasonCode'] as String
            : null,
      );
    }
    return null;
  }
}

/// Uploads local reports to a private Supabase inbox. A database function is
/// responsible for validating, corroborating, and publishing shared hazards.
class SupabaseCrowdEventSyncService {
  final CrowdEventReportRepository local;
  final SupabaseClient client;
  SupabaseCrowdEventSyncService({required this.local, SupabaseClient? client})
    : client = client ?? SupabaseConfig.client;

  Future<CrowdEventSyncResult>? _syncing;
  String? _uploadOwner;
  int _uploadCursor = 0;
  Future<CrowdEventSyncResult> syncPendingReports({
    int limit = 50,
    String? prioritizeReportKey,
  }) {
    return _syncing ??=
        _sync(
          limit: limit,
          prioritizeReportKey: prioritizeReportKey,
        ).whenComplete(() {
          _syncing = null;
        });
  }

  Future<CrowdEventSyncResult> _sync({
    int limit = 50,
    String? prioritizeReportKey,
  }) async {
    final user = client.auth.currentUser;
    if (user == null) {
      throw StateError('Sign in before uploading crowd-sourced reports.');
    }

    if (limit < 1 || limit > 200) throw ArgumentError.value(limit, 'limit', 'Use 1..200');
    if (_uploadOwner != user.id) { _uploadOwner = user.id; _uploadCursor = 0; }
    var reports = await local.pendingUploads(limit: limit, ownerUid: user.id, afterId: _uploadCursor);
    if (reports.isEmpty && _uploadCursor != 0) {
      _uploadCursor = 0;
      reports = await local.pendingUploads(limit: limit, ownerUid: user.id);
    }
    if (prioritizeReportKey != null) {
      final prioritized = await local.getByReportKey(prioritizeReportKey);
      if (prioritized.ownerUid != user.id) {
        throw StateError('Report belongs to a different signed-in driver.');
      }
      if (const {
        'queued',
        'uploading',
        'failed',
      }.contains(prioritized.syncStatus)) {
        reports.removeWhere((report) => report.id == prioritized.id);
        reports.insert(0, prioritized);
        if (reports.length > limit) reports.removeLast();
      }
    }
    var uploaded = 0;
    var failed = 0;
    for (final report in reports) {
      _uploadCursor = report.id;
      try {
        if (client.auth.currentUser?.id != user.id) break;
        if (report.ownerUid != user.id) {
          throw StateError('Report belongs to a different signed-in driver.');
        }
        await local.markUploading(report.id);
        final payload = toSupabase(report);
        await client
            .rpc('submit_crowd_report', params: {'report': payload})
            .timeout(const Duration(seconds: 15));
        final evidence = payload['evidence'];
        if (evidence is Map &&
            evidence['photoShareConsented'] == true &&
            evidence['photos'] is List) {
          final outcome = await client
              .from('crowd_report_results')
              .select('resultStatus')
              .eq('reportKey', report.reportKey)
              .single()
              .timeout(const Duration(seconds: 15));
          if (outcome['resultStatus'] != 'published') {
            await local.markUploaded(report.id);
            uploaded++;
            continue;
          }
          for (final raw in evidence['photos'] as List) {
            final photo = Map<String, dynamic>.from(raw as Map);
            final rows =
                await (local.db.select(local.db.cameraCaptures)..where(
                      (r) => r.captureKey.equals(photo['captureKey'] as String),
                    ))
                    .get();
            if (rows.isEmpty || !await File(rows.first.filePath).exists()) {
              throw StateError(
                'A consented photo is unavailable; event details were submitted, photo upload needs attention',
              );
            }
            final bytes = await File(rows.first.filePath).readAsBytes();
            if (bytes.length > 10485760) {
              throw StateError('Photo exceeds 10 MB');
            }
            await client.storage
                .from('community-evidence')
                .uploadBinary(
                  photo['path'] as String,
                  bytes,
                  fileOptions: const FileOptions(
                    contentType: 'image/jpeg',
                    upsert: true,
                  ),
                )
                .timeout(const Duration(seconds: 20));
          }
        }
        await local.markUploaded(report.id);
        uploaded++;
      } catch (error) {
        await local.markFailed(report.id, error.toString());
        failed++;
      }
    }
    return CrowdEventSyncResult(uploaded: uploaded, failed: failed);
  }

  /// Explicitly consented late attachments; immutable report data is unchanged.
  /// Registration is idempotent. Retry this action after a partial upload.
  Future<int> attachLatePhotos(CrowdEventReport report, {required bool consented}) async {
    final owner = client.auth.currentUser?.id;
    if (!consented || owner == null || owner != report.ownerUid) {
      throw StateError('Sign in as the report owner and consent to photo sharing.');
    }
    if (report.localReviewId == null) throw StateError('No local event is linked to this report.');
    final review = await (local.db.select(local.db.liveEventReviews)
      ..where((r) => r.id.equals(report.localReviewId!))).getSingle();
    if (review.eventId == null || review.tripId != report.tripId) throw StateError('Event link unavailable.');
    final trip = await (local.db.select(local.db.trips)
      ..where((r) => r.id.equals(review.tripId))).getSingle();
    if (trip.endTimeUtc == null) throw StateError('End the ride before attaching photos.');
    await reconcileTripPhotoContext(local.db, review.tripId);
    final photos = (await eventEvidenceQuery(local.db, review.eventId!).get()).take(8).toList();
    if (photos.isEmpty) throw StateError('No linked photos are available yet.');
    await client.rpc('attach_crowd_photos', params: {
      'report_key': report.reportKey, 'consented': true,
      'photos': photos.map((p) => {'id': p.id, 'phase': p.trigger,
        'capturedAt': p.capturedAtUtc.toUtc().toIso8601String(), 'sha256': p.sha256}).toList(),
    }).timeout(const Duration(seconds: 15));
    var count = 0;
    for (final photo in photos) {
      if (client.auth.currentUser?.id != owner) throw StateError('Account changed; retry under the report owner.');
      final bytes = await File(photo.filePath).readAsBytes();
      if (bytes.length > 10485760 || sha256.convert(bytes).toString() != photo.sha256) {
        throw StateError('Photo size or checksum changed.');
      }
      await client.storage.from('community-evidence').uploadBinary(
        '$owner/${report.reportKey}/${photo.id}.jpg', bytes,
        fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: true),
      ).timeout(const Duration(seconds: 20));
      count++;
    }
    return count;
  }

  /// Checks pending server outcomes after an upload or when the app resumes.
  /// A report remains locally "candidate" until the function writes its result.
  String? _statusCursor;
  String? _statusOwner;
  Future<int> refreshUploadedResults({int limit = 50}) async {
    final user = client.auth.currentUser;
    if (user == null) {
      throw StateError('Sign in before checking crowd-report results.');
    }
    if (_statusOwner != user.id) { _statusOwner = user.id; _statusCursor = null; }
    final rows = await client
        .rpc('community_report_statuses_page', params: {
          'after_key': _statusCursor, 'page_size': limit.clamp(1, 200),
        })
        .timeout(const Duration(seconds: 15));
    var updated = 0;
    final own = await local.watchForOwner(user.id).first;
    for (final value in rows as List) {
      final data = Map<String, dynamic>.from(value as Map);
      final outcome = CrowdReportServerResult.fromMap(data);
      if (outcome == null) continue;
      final matches = own.where((r) => r.reportKey == data['reportKey']);
      if (matches.isEmpty ||
          (matches.first.syncStatus != 'uploaded' &&
              outcome.verificationStatus != 'withdrawn')) {
        continue;
      }
      await local.applyServerOutcome(
        id: matches.first.id,
        resultStatus: outcome.resultStatus,
        cloudEventId: outcome.sharedEventId,
        verificationStatus: outcome.verificationStatus,
        reasonCode: outcome.reasonCode,
      );
      updated++;
    }
    final page = rows;
    _statusCursor = page.length < limit.clamp(1, 200) ? null : (page.last as Map)['reportKey'] as String;
    return updated;
  }

  /// Waits briefly for the server transaction after the foreground submit action.
  Future<CrowdReportServerResult?> waitForServerResult(
    String reportKey, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final started = DateTime.now();
    try {
      return await (() async {
        while (true) {
          final data = await client
              .from('crowd_report_results')
              .select()
              .eq('reportKey', reportKey)
              .maybeSingle()
              .timeout(timeout - DateTime.now().difference(started));
          if (data != null) return CrowdReportServerResult.fromMap(data);
          await Future<void>.delayed(const Duration(milliseconds: 400));
          if (DateTime.now().difference(started) >= timeout) return null;
        }
      })();
    } on TimeoutException {
      return null;
    } on PostgrestException {
      return null;
    }
  }

  /// Pure payload mapping kept public for schema-level unit tests.
  static Map<String, Object?> toSupabase(CrowdEventReport report) {
    Object? evidence;
    final rawEvidence = report.evidenceJson;
    if (rawEvidence != null && rawEvidence.isNotEmpty) {
      try {
        evidence = jsonDecode(rawEvidence);
      } on FormatException {
        evidence = {'raw': rawEvidence};
      }
    }
    if (evidence is Map &&
        evidence['photoShareConsented'] == true &&
        evidence['photos'] is List) {
      evidence = Map<String, dynamic>.from(evidence);
      evidence['photos'] = (evidence['photos'] as List).take(8).map((raw) {
        final photo = Map<String, dynamic>.from(raw as Map);
        return {
          ...photo,
          'path': '${report.ownerUid}/${report.reportKey}/${photo['id']}.jpg',
        };
      }).toList();
    }
    return {
      'reportKey': report.reportKey,
      'ownerUid': report.ownerUid,
      'tripId': report.tripId,
      'localReviewId': report.localReviewId,
      'eventType': report.eventType,
      'latitude': report.latitude,
      'longitude': report.longitude,
      'horizontalAccuracyM': report.horizontalAccuracyM,
      'observedAtUtc': report.observedAtUtc.toUtc().toIso8601String(),
      'headingDeg': report.headingDeg,
      'speedKmh': report.speedKmh,
      'source': report.source,
      'evidenceKind': report.evidenceKind,
      'evidenceConfidence': report.evidenceConfidence,
      'evidence': evidence,
      'driverConfirmed': report.driverConfirmed,
      'locationShareConsented': report.locationShareConsented,
    };
  }
}
