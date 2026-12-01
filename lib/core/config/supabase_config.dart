import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

class SupabaseConfig {
  static const url = String.fromEnvironment('SUPABASE_URL');
  static const anonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  static const phoneVerificationEnabled = bool.fromEnvironment(
    'SUPABASE_PHONE_VERIFICATION_ENABLED',
    defaultValue: false,
  );
  static const authRedirectUrl = 'io.ridesense.app://auth-callback';
  static bool get isConfigured => url.isNotEmpty && anonKey.isNotEmpty;
  static SupabaseClient get client => Supabase.instance.client;

  static StreamSubscription<AuthState>? _authObserver;
  static bool recoveryPending = false;

  /// Attach immediately after initialization, before the first widget frame,
  /// so a fast cold-start recovery callback cannot be missed by the auth gate.
  static void observeAuthCallbacks() {
    _authObserver ??= client.auth.onAuthStateChange.listen(
      (state) {
        if (state.event == AuthChangeEvent.passwordRecovery) {
          recoveryPending = true;
        } else if (state.event == AuthChangeEvent.signedOut) {
          recoveryPending = false;
        }
      },
      onError: (Object error) {
        // The mounted auth gate presents errors. This observer only retains
        // recovery intent during the startup gap before the gate subscribes.
      },
    );
  }
}
