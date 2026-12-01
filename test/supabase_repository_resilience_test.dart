import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ride_sensor_capture/data/repositories/supabase_shared_road_event_repository.dart';
import 'package:ride_sensor_capture/data/repositories/supabase_user_profile_repository.dart';

const uid = '00000000-0000-0000-0000-000000000001';

Map<String, dynamic> authResponse() {
  final expires =
      DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
      1000;
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return {
    'access_token':
        '${part({'alg': 'HS256', 'typ': 'JWT'})}.${part({'sub': uid, 'exp': expires, 'role': 'authenticated'})}.signature',
    'refresh_token': 'test-refresh-token',
    'token_type': 'bearer',
    'expires_in': 3600,
    'user': {
      'id': uid,
      'aud': 'authenticated',
      'role': 'authenticated',
      'email': 'rider@example.com',
      'created_at': '2026-01-01T00:00:00Z',
      'app_metadata': {},
      'user_metadata': {},
    },
  };
}

void main() {
  test(
    'shared hazards recover after a failed poll and stop when cancelled',
    () async {
      var requests = 0;
      final client = SupabaseClient(
        'https://example.test',
        'test-public-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        postgrestOptions: const PostgrestClientOptions(retryEnabled: false),
        httpClient: MockClient((request) async {
          requests++;
          if (requests == 1) {
            return http.Response(
              '{"message":"temporarily offline"}',
              503,
              request: request,
            );
          }
          return http.Response(
            jsonEncode([
              {
                'id': 'event-id',
                'status': 'verified',
                'latitude': 12.97,
                'longitude': 77.59,
                'independentDriverCount': 2,
                'reportCount': 1,
                'firstObservedAt': '2026-11-29T00:00:00Z',
                'lastObservedAt': '2026-11-29T00:00:00Z',
              },
            ]),
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }),
      );
      addTearDown(client.dispose);
      final received = Completer<List<SharedRoadEvent>>();
      final errors = <Object>[];
      final subscription = SupabaseSharedRoadEventRepository(client)
          .watchNearby(
            const LatLng(12.97, 77.59),
            refreshInterval: const Duration(milliseconds: 10),
          )
          .listen((events) {
            if (!received.isCompleted) received.complete(events);
          }, onError: errors.add);
      final events = await received.future.timeout(const Duration(seconds: 5));
      await subscription.cancel();
      final countOnCancel = requests;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(errors, hasLength(1));
      expect(events.single.id, 'event-id');
      expect(events.single.firstObservedAt.isUtc, isTrue);
      expect(requests, countOnCancel);
    },
  );

  for (final profileExists in [true, false]) {
    test(
      'duplicate profile retry ${profileExists ? "accepts an existing owned profile" : "does not hide an unrelated failure"}',
      () async {
        var inserts = 0;
        final client = SupabaseClient(
          'https://example.test',
          'test-public-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            if (request.url.path.startsWith('/auth/')) {
              return http.Response(
                jsonEncode(authResponse()),
                200,
                headers: {'content-type': 'application/json'},
                request: request,
              );
            }
            if (request.method == 'POST') {
              inserts++;
              return http.Response(
                '{"code":"23505","message":"duplicate profile"}',
                409,
                headers: {'content-type': 'application/json'},
                request: request,
              );
            }
            expect(request.url.queryParameters['uid'], 'eq.$uid');
            return http.Response(
              jsonEncode(
                profileExists
                    ? [
                        {'uid': uid},
                      ]
                    : [],
              ),
              200,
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
        final save = SupabaseUserProfileRepository(client: client)
            .createProfile(
              name: 'Test Rider',
              ageBand: 'Prefer not to say',
              ridingExperience: 'Prefer not to say',
              vehicleDescription: 'Motorcycle',
              profileConsent: true,
            );
        if (profileExists) {
          await save;
        } else {
          await expectLater(save, throwsA(isA<PostgrestException>()));
        }
        expect(inserts, 1);
      },
    );
  }
}
