import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ride_sensor_capture/features/auth/phone_verification_screen.dart';

import 'supabase_repository_resilience_test.dart' show authResponse, uid;

void main() {
  testWidgets('phone verification validates number before requesting an SMS', (
    tester,
  ) async {
    var requests = 0;
    final client = (await tester.runAsync(
      () async => SupabaseClient(
        'https://example.test',
        'public-test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          requests++;
          return http.Response('{}', 500, request: request);
        }),
      ),
    ))!;
    addTearDown(() => tester.runAsync(client.dispose));
    await tester.pumpWidget(
      MaterialApp(home: PhoneVerificationScreen(client: client)),
    );
    await tester.enterText(find.byType(TextField), '123');
    await tester.tap(find.text('Send verification SMS'));
    await tester.pump();
    expect(
      find.textContaining('Enter your phone with country code'),
      findsOneWidget,
    );
    expect(requests, 0);
  });

  testWidgets(
    'phone update uses the existing account and verifies phone_change',
    (tester) async {
      var sent = false;
      var verified = false;
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.test',
          'public-test-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            final body = request.body.isEmpty
                ? <String, dynamic>{}
                : jsonDecode(request.body) as Map<String, dynamic>;
            final session = authResponse();
            final user = session['user'] as Map<String, dynamic>;
            if (request.url.path.endsWith('/user') && request.method == 'PUT') {
              expect(body['phone'], '+919876543210');
              sent = true;
              user['new_phone'] = '919876543210';
              return http.Response(
                jsonEncode(user),
                200,
                headers: {'content-type': 'application/json'},
                request: request,
              );
            }
            if (request.url.path.endsWith('/verify')) {
              expect(body['type'], 'phone_change');
              expect(body['phone'], '+919876543210');
              expect(body['token'], '123456');
              verified = true;
            }
            if (verified) {
              user['phone'] = '919876543210';
              user['phone_confirmed_at'] = '2026-11-29T00:00:00Z';
            }
            return http.Response(
              jsonEncode(request.url.path.endsWith('/user') ? user : session),
              200,
              headers: {'content-type': 'application/json'},
              request: request,
            );
          }),
        ),
      ))!;
      addTearDown(() => tester.runAsync(client.dispose));
      await tester.runAsync(
        () => client.auth.signInWithPassword(
          email: 'rider@example.com',
          password: 'password123',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PhoneVerificationScreen(client: client),
                  ),
                ),
                child: const Text('Open verification'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open verification'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '+91 98765 43210');
      await tester.runAsync(() async {
        await tester.tap(find.text('Send verification SMS'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      expect(sent, isTrue);
      expect(find.text('Resend in 60s'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, '123456');
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(FilledButton, 'Verify phone'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pumpAndSettle();
      expect(verified, isTrue);
      expect(client.auth.currentUser?.id, uid);
      expect(find.text('Open verification'), findsOneWidget);
    },
  );
}
