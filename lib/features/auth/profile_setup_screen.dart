import '../../core/config/supabase_config.dart';

import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../data/repositories/supabase_user_profile_repository.dart';

class ProfileSetupScreen extends StatefulWidget {
  const ProfileSetupScreen({super.key, required this.onSaved});
  final VoidCallback onSaved;

  @override
  State<ProfileSetupScreen> createState() => _ProfileSetupScreenState();
}

class _ProfileSetupScreenState extends State<ProfileSetupScreen> {
  final _repository = SupabaseUserProfileRepository();
  final _name = TextEditingController();
  final _vehicle = TextEditingController();
  String? _ageBand;
  String? _ridingExperience;
  String? _error;
  bool _busy = false;
  bool _profileConsent = false;

  @override
  void dispose() {
    _name.dispose();
    _vehicle.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final ageBand = _ageBand;
    final ridingExperience = _ridingExperience;
    if (ageBand == null || ridingExperience == null) {
      setState(() => _error = 'Choose an age band and riding experience.');
      return;
    }
    if (!_profileConsent) {
      setState(() => _error = 'Agree to profile storage before continuing.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _repository.createProfile(
        name: _name.text,
        ageBand: ageBand,
        ridingExperience: ridingExperience,
        vehicleDescription: _vehicle.text,
        profileConsent: _profileConsent,
      );
      if (mounted) widget.onSaved();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error.toString().replaceFirst('ArgumentError: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final email = SupabaseConfig.client.auth.currentUser?.email ?? '';
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Participant profile'),
        automaticallyImplyLeading: false,
        actions: [
          TextButton(
            onPressed: _busy ? null : SupabaseConfig.client.auth.signOut,
            child: const Text('Sign out'),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                Text('Email: $email'),
                const SizedBox(height: 8),
                const Text(
                  'Complete your study profile. '
                  'Use vehicle type or make/model only; do not enter a registration plate.',
                ),
                const SizedBox(height: 20),
                TextField(
                  controller: _name,
                  textCapitalization: TextCapitalization.words,
                  autofillHints: const [AutofillHints.name],
                  decoration: const InputDecoration(labelText: 'Name'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _ageBand,
                  decoration: const InputDecoration(labelText: 'Age band'),
                  items: SupabaseUserProfileRepository.ageBands
                      .map(
                        (value) =>
                            DropdownMenuItem(value: value, child: Text(value)),
                      )
                      .toList(),
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _ageBand = value),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _ridingExperience,
                  decoration: const InputDecoration(
                    labelText: 'Riding experience',
                  ),
                  items: SupabaseUserProfileRepository.ridingExperienceBands
                      .map(
                        (value) =>
                            DropdownMenuItem(value: value, child: Text(value)),
                      )
                      .toList(),
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _ridingExperience = value),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _vehicle,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Vehicle type or make/model',
                    hintText: 'e.g. commuter motorcycle, 150 cc',
                  ),
                ),
                const SizedBox(height: 12),
                CheckboxListTile(
                  value: _profileConsent,
                  onChanged: _busy
                      ? null
                      : (value) =>
                            setState(() => _profileConsent = value ?? false),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    'I agree to store my name, email, age band, riding experience, and vehicle description in the RideSense Supabase project for participant account and study-record management.',
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: const TextStyle(color: Colors.redAccent),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : _save,
                  child: _busy
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Save profile'),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Your profile is stored separately from ride event data. '
                  'Supabase Auth manages your password; the app does not store it.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
