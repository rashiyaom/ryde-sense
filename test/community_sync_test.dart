import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ride_sensor_capture/data/local_db/database.dart';
import 'package:ride_sensor_capture/data/repositories/crowd_event_report_repository.dart';
import 'package:ride_sensor_capture/data/repositories/supabase_crowd_event_sync_service.dart';

import 'supabase_repository_resilience_test.dart' show authResponse, uid;

void main() {
  test('a permanently failing first report cannot starve later uploads', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CrowdEventReportRepository(db);
    Future<CrowdEventReport> queue() => repo.queue(CrowdEventReportDraft(
      ownerUid: uid, eventType: 'bump', latitude: 12, longitude: 77,
      horizontalAccuracyM: 5, observedAtUtc: DateTime.now().toUtc(),
      source: 'manual', evidenceKind: 'observation', driverConfirmed: true,
      locationShareConsented: true));
    final first = await queue();
    final second = await queue();
    final attempted = <String>[];
    final client = SupabaseClient('https://example.test', 'test-public-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      postgrestOptions: const PostgrestClientOptions(retryEnabled: false),
      httpClient: MockClient((request) async {
        if (request.url.path.startsWith('/auth/')) {
          return http.Response(jsonEncode(authResponse()), 200, headers: {'content-type': 'application/json'}, request: request);
        }
        final key = jsonDecode(request.body)['report']['reportKey'] as String;
        attempted.add(key);
        return http.Response(key == first.reportKey ? '{"message":"permanent failure"}' : 'null',
          key == first.reportKey ? 400 : 200, headers: {'content-type': 'application/json'}, request: request);
      }));
    addTearDown(client.dispose);
    await client.auth.signInWithPassword(email: 'rider@example.com', password: 'password123');
    final sync = SupabaseCrowdEventSyncService(local: repo, client: client);
    expect((await sync.syncPendingReports(limit: 1)).failed, 1);
    final next = await sync.syncPendingReports(limit: 1);
    expect(next.uploaded, 1, reason: (await repo.getById(second.id)).lastSyncError);
    expect((await repo.getById(second.id)).syncStatus, 'uploaded');
    expect((await sync.syncPendingReports(limit: 1)).failed, 1);
    expect(attempted, [first.reportKey, second.reportKey, first.reportKey]);
  });

  test('retries one immutable report and refreshes its status after later contributors', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = CrowdEventReportRepository(db);
    final report = await repo.queue(
      CrowdEventReportDraft(
        ownerUid: uid,
        eventType: 'pothole',
        latitude: 12.97,
        longitude: 77.59,
        horizontalAccuracyM: 8,
        observedAtUtc: DateTime.now().toUtc(),
        source: 'manual',
        evidenceKind: 'rider_observation',
        driverConfirmed: true,
        locationShareConsented: true,
      ),
    );
    var failUpload = true;
    var submits = 0;
    var currentStatus = 'candidate';
    final payloads = <String>[];
    final client = SupabaseClient(
      'https://example.test',
      'test-public-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      postgrestOptions: const PostgrestClientOptions(retryEnabled: false),
      httpClient: MockClient((request) async {
        Object? body;
        var code = 200;
        if (request.url.path.startsWith('/auth/')) {
          body = authResponse();
        } else if (request.url.path.endsWith('submit_crowd_report')) {
          submits++;
          payloads.add(request.body);
          if (failUpload) {
            code = 503;
            body = {'message': 'offline'};
          } else {
            body = null;
          }
        } else {
          expect(request.url.path, endsWith('community_report_statuses_page'));
          body = [
            {
              'reportKey': report.reportKey,
              'resultStatus': 'published',
              'sharedEventId': 'hazard-id',
              'verificationStatus': currentStatus,
            },
          ];
        }
        return http.Response(
          jsonEncode(body),
          code,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
    addTearDown(client.dispose);
    await client.auth.signInWithPassword(
      email: 'rider@example.com',
      password: 'password123',
    );
    final sync = SupabaseCrowdEventSyncService(local: repo, client: client);
    expect((await sync.syncPendingReports()).failed, 1);
    expect((await repo.getById(report.id)).syncStatus, 'failed');
    failUpload = false;
    expect((await sync.syncPendingReports()).uploaded, 1);
    await sync.refreshUploadedResults();
    expect((await repo.getById(report.id)).verificationStatus, 'candidate');
    currentStatus = 'verified';
    await sync.refreshUploadedResults();
    expect((await repo.getById(report.id)).verificationStatus, 'verified');
    currentStatus = 'withdrawn';
    await sync.refreshUploadedResults();
    expect((await repo.getById(report.id)).verificationStatus, 'withdrawn');
    expect(submits, 2);
    expect(payloads.first, payloads.last);
    expect(jsonDecode(payloads.last)['report']['eventType'], 'pothole');
  });
}
