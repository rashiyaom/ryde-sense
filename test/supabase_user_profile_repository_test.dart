import 'package:flutter_test/flutter_test.dart';
import 'package:ride_sensor_capture/data/repositories/supabase_user_profile_repository.dart';

void main() {
  group('SupabaseUserProfileRepository profile validation', () {
    void validate({
      String name = 'Test Rider',
      String email = 'rider@example.com',
      String ageBand = '25–34',
      String ridingExperience = '1–3 years',
      String vehicleDescription = '150 cc commuter motorcycle',
      bool profileConsent = true,
    }) => SupabaseUserProfileRepository.validateProfile(
      name: name,
      email: email,
      ageBand: ageBand,
      ridingExperience: ridingExperience,
      vehicleDescription: vehicleDescription,
      profileConsent: profileConsent,
    );

    test('accepts a complete participant profile', () {
      expect(validate, returnsNormally);
    });

    test('requires a name and valid email', () {
      expect(() => validate(name: 'A'), throwsArgumentError);
      expect(() => validate(email: 'not-an-email'), throwsArgumentError);
    });

    test('accepts only declared age and riding-experience bands', () {
      expect(
        () => validate(ageBand: 'exact date of birth'),
        throwsArgumentError,
      );
      expect(() => validate(ridingExperience: 'unknown'), throwsArgumentError);
    });

    test('requires a vehicle description', () {
      expect(() => validate(vehicleDescription: ' '), throwsArgumentError);
    });

    test('requires explicit consent to store profile fields', () {
      expect(() => validate(profileConsent: false), throwsStateError);
    });
  });
}
