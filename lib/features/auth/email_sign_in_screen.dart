import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/config/supabase_config.dart';

class EmailSignInScreen extends StatefulWidget {
  const EmailSignInScreen({super.key});
  @override
  State<EmailSignInScreen> createState() => _EmailSignInScreenState();
}

class _EmailSignInScreenState extends State<EmailSignInScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _register = false;
  bool _busy = false;
  String? _message;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit({bool reset = false, bool resend = false}) async {
    final email = _email.text.trim().toLowerCase();
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)) {
      setState(() => _message = 'Enter a valid email address.');
      return;
    }
    if (!reset && !resend && _password.text.length < 8) {
      setState(() => _message = 'Password must contain at least 8 characters.');
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final auth = SupabaseConfig.client.auth;
      if (reset) {
        await auth.resetPasswordForEmail(
          email,
          redirectTo: SupabaseConfig.authRedirectUrl,
        );
        if (mounted) {
          setState(
            () => _message =
                'If an account exists, a password reset email is on its way.',
          );
        }
      } else if (resend) {
        await auth.resend(
          type: OtpType.signup,
          email: email,
          emailRedirectTo: SupabaseConfig.authRedirectUrl,
        );
        if (mounted) {
          setState(
            () => _message = 'Check your inbox for the confirmation email.',
          );
        }
      } else if (_register) {
        final response = await auth.signUp(
          email: email,
          password: _password.text,
          emailRedirectTo: SupabaseConfig.authRedirectUrl,
        );
        if (mounted && response.session == null) {
          setState(
            () => _message =
                'Check your email to confirm your account, then sign in.',
          );
        }
      } else {
        await auth.signInWithPassword(email: email, password: _password.text);
      }
    } on AuthException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'Could not connect. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('rydeSense')),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: AutofillGroup(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(24),
            children: [
              Text(
                _register ? 'Create your account' : 'Sign in with email',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 24),
              TextField(
                controller: _email,
                enabled: !_busy,
                keyboardType: TextInputType.emailAddress,
                autocorrect: false,
                autofillHints: const [AutofillHints.email],
                decoration: const InputDecoration(labelText: 'Email'),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _password,
                enabled: !_busy,
                obscureText: true,
                autofillHints: [
                  _register
                      ? AutofillHints.newPassword
                      : AutofillHints.password,
                ],
                decoration: const InputDecoration(
                  labelText: 'Password (8+ characters)',
                ),
              ),
              const SizedBox(height: 20),
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Text(_message!),
                ),
              FilledButton(
                onPressed: _busy ? null : () => _submit(),
                child: Text(
                  _busy
                      ? 'Please wait…'
                      : _register
                      ? 'Create account'
                      : 'Sign in',
                ),
              ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _register = !_register;
                        _message = null;
                      }),
                child: Text(
                  _register
                      ? 'Already have an account? Sign in'
                      : 'Create an account',
                ),
              ),
              TextButton(
                onPressed: _busy ? null : () => _submit(reset: true),
                child: const Text('Forgot password?'),
              ),
              TextButton(
                onPressed: _busy ? null : () => _submit(resend: true),
                child: const Text('Resend confirmation email'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class ResetPasswordScreen extends StatefulWidget {
  const ResetPasswordScreen({super.key});
  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;
  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_password.text.length < 8) {
      setState(() => _error = 'Password must contain at least 8 characters.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await SupabaseConfig.client.auth.updateUser(
        UserAttributes(password: _password.text),
      );
      await SupabaseConfig.client.auth.signOut();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Could not reset password. Try again or request a new link.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Reset password')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        TextField(
          controller: _password,
          obscureText: true,
          enabled: !_busy,
          autofillHints: const [AutofillHints.newPassword],
          decoration: const InputDecoration(
            labelText: 'New password (8+ characters)',
          ),
        ),
        if (_error != null) Text(_error!),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: const Text('Save password and sign in'),
        ),
        TextButton(
          onPressed: _busy ? null : () => SupabaseConfig.client.auth.signOut(),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
}
