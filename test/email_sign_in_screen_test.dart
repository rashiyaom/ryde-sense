import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ride_sensor_capture/features/auth/email_sign_in_screen.dart';

void main() {
  testWidgets('Email sign-in rejects invalid email before contacting auth', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: EmailSignInScreen()));
    await tester.enterText(find.byType(TextField).first, 'invalid');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pump();
    expect(find.text('Enter a valid email address.'), findsOneWidget);
  });

  testWidgets('Sign-up validates password and exposes email recovery', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: EmailSignInScreen()));
    await tester.tap(find.text('Create an account'));
    await tester.pump();
    expect(find.text('Create your account'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'rider@example.com');
    await tester.enterText(find.byType(TextField).last, 'short');
    await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
    await tester.pump();
    expect(
      find.text('Password must contain at least 8 characters.'),
      findsOneWidget,
    );
    expect(find.text('Forgot password?'), findsOneWidget);
    expect(find.text('Resend confirmation email'), findsOneWidget);
  });

  testWidgets('Recovery rejects short password before updating user', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: ResetPasswordScreen()));
    await tester.enterText(find.byType(TextField), 'short');
    await tester.tap(find.text('Save password and sign in'));
    await tester.pump();
    expect(
      find.text('Password must contain at least 8 characters.'),
      findsOneWidget,
    );
  });
}
