import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/config/supabase_config.dart';

class SupabaseUserProfileRepository {
  SupabaseUserProfileRepository({SupabaseClient? client})
    : _client = client ?? SupabaseConfig.client;
  final SupabaseClient _client;

  Future<Map<String, dynamic>?> getCurrentProfile() async {
    final user = _client.auth.currentUser;
    if (user == null) return null;
    return _client
        .from('user_profiles')
        .select()
        .eq('uid', user.id)
        .maybeSingle();
  }

  Future<void> createProfile({
    required String name,
    required String ageBand,
    required String ridingExperience,
    required String vehicleDescription,
    required bool profileConsent,
  }) async {
    final user = _client.auth.currentUser;
    if (user == null || user.email == null) {
      throw StateError('Sign in with email before creating a profile.');
    }
    validateProfile(
      name: name,
      email: user.email!,
      ageBand: ageBand,
      ridingExperience: ridingExperience,
      vehicleDescription: vehicleDescription,
      profileConsent: profileConsent,
    );
    try {
      await _client.from('user_profiles').insert({
        'uid': user.id,
        'name': name.trim(),
        'email': user.email!,
        'ageBand': ageBand,
        'ridingExperience': ridingExperience,
        'vehicleDescription': vehicleDescription.trim(),
        'profileConsent': true,
      });
    } on PostgrestException catch (error) {
      // A prior insert can have committed even if the response was lost.
      // Only an existing profile owned by this session makes a retry complete.
      if (error.code != '23505' || await getCurrentProfile() == null) rethrow;
    }
  }

  static const ageBands = <String>[
    '18–24',
    '25–34',
    '35–44',
    '45–54',
    '55+',
    'Prefer not to say',
  ];

  static const ridingExperienceBands = <String>[
    'Less than 1 year',
    '1–3 years',
    '4–7 years',
    '8+ years',
    'Prefer not to say',
  ];

  static void validateProfile({
    required String name,
    required String email,
    required String ageBand,
    required String ridingExperience,
    required String vehicleDescription,
    required bool profileConsent,
  }) {
    if (!profileConsent) {
      throw StateError(
        'Consent to storing the participant profile is required.',
      );
    }
    if (name.trim().length < 2 || name.trim().length > 100) {
      throw ArgumentError('Enter your name (2–100 characters).');
    }
    if (email.length > 254 ||
        !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email.trim())) {
      throw ArgumentError('Enter a valid email address.');
    }
    if (!ageBands.contains(ageBand)) {
      throw ArgumentError.value(ageBand, 'ageBand');
    }
    if (!ridingExperienceBands.contains(ridingExperience)) {
      throw ArgumentError.value(ridingExperience, 'ridingExperience');
    }
    if (vehicleDescription.trim().length < 2 ||
        vehicleDescription.trim().length > 120) {
      throw ArgumentError(
        'Enter vehicle type or make/model (2–120 characters).',
      );
    }
  }
}
