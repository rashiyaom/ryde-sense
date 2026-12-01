import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/config/supabase_config.dart';
import '../../data/repositories/supabase_user_profile_repository.dart';

import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import 'phone_verification_screen.dart';

class AccountSettingsScreen extends StatefulWidget {
  const AccountSettingsScreen({super.key});

  @override
  State<AccountSettingsScreen> createState() => _AccountSettingsScreenState();
}

class _AccountSettingsScreenState extends State<AccountSettingsScreen> {
  final _currentPassword = TextEditingController();
  final _newPassword = TextEditingController();
  bool _busy = false;
  String? _message;
  bool _isError = false;

  @override
  void dispose() {
    _currentPassword.dispose();
    _newPassword.dispose();
    super.dispose();
  }

  Future<void> _changePassword() async {
    final user = SupabaseConfig.client.auth.currentUser;
    final email = user?.email;
    if (user == null || email == null) {
      _showMessage(
        'This account does not have an email/password sign-in.',
        error: true,
      );
      return;
    }
    if (_newPassword.text.length < 8) {
      _showMessage(
        'New password must contain at least 8 characters.',
        error: true,
      );
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await SupabaseConfig.client.auth.signInWithPassword(
        email: email,
        password: _currentPassword.text,
      );
      await SupabaseConfig.client.auth.updateUser(
        UserAttributes(password: _newPassword.text),
      );
      _currentPassword.clear();
      _newPassword.clear();
      _showMessage('Password changed.');
    } on AuthException catch (error) {
      _showMessage(error.message, error: true);
    } catch (_) {
      _showMessage('Could not connect. Please try again.', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetPassword() async {
    final email = SupabaseConfig.client.auth.currentUser?.email;
    if (email == null) {
      _showMessage('This account has no recovery email.', error: true);
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await SupabaseConfig.client.auth.resetPasswordForEmail(
        email,
        redirectTo: SupabaseConfig.authRedirectUrl,
      );
      _showMessage('Password reset email sent to $email.');
    } on AuthException catch (error) {
      _showMessage(error.message, error: true);
    } catch (_) {
      _showMessage('Could not connect. Please try again.', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showMessage(String message, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _message = message;
      _isError = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final user = SupabaseConfig.client.auth.currentUser;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: const Text('Account settings')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                FutureBuilder<Map<String, dynamic>?>(
                  future: SupabaseUserProfileRepository().getCurrentProfile(),
                  builder: (context, snapshot) {
                    final profile = snapshot.data;
                    if (profile == null) return const SizedBox.shrink();
                    return Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              profile['name'] as String? ?? 'Participant',
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              profile['email'] as String? ?? user?.email ?? '',
                            ),
                            Text('Age band: ${profile['ageBand'] ?? '—'}'),
                            Text(
                              'Riding experience: ${profile['ridingExperience'] ?? '—'}',
                            ),
                            Text(
                              'Vehicle: ${profile['vehicleDescription'] ?? '—'}',
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
                if (SupabaseConfig.phoneVerificationEnabled) ...[
                  const SizedBox(height: 16),
                  ListTile(
                    title: const Text('Phone verification'),
                    subtitle: Text(
                      user?.phoneConfirmedAt != null
                          ? 'Verified: ${user?.phone ?? ""}'
                          : 'No verified phone number',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _busy
                        ? null
                        : () async {
                            final verified = await Navigator.of(context)
                                .push<bool>(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        const PhoneVerificationScreen(),
                                  ),
                                );
                            if (mounted && verified == true) {
                              setState(() {});
                              _showMessage('Phone number verified.');
                            }
                          },
                  ),
                ],
                const SizedBox(height: 16),
                Text(
                  'Change password',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _currentPassword,
                  obscureText: true,
                  autofillHints: const [AutofillHints.password],
                  decoration: const InputDecoration(
                    labelText: 'Current password',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _newPassword,
                  obscureText: true,
                  autofillHints: const [AutofillHints.newPassword],
                  decoration: const InputDecoration(
                    labelText: 'New password (8+ characters)',
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _busy ? null : _changePassword,
                  child: const Text('Change password'),
                ),
                TextButton(
                  onPressed: _busy ? null : _resetPassword,
                  child: const Text('Send password reset email'),
                ),
                if (_message != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _message!,
                    style: TextStyle(
                      color: _isError
                          ? Colors.redAccent
                          : AppColors.textSecondary,
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          await SupabaseConfig.client.auth.signOut();
                          if (context.mounted) {
                            Navigator.of(context)
                                .popUntil((route) => route.isFirst);
                          }
                        },
                  icon: const Icon(Icons.logout),
                  label: const Text('Sign out'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
