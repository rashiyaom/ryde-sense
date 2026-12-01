import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/config/supabase_config.dart';

/// Adds a verified phone to the existing email account, preserving its user ID.
class PhoneVerificationScreen extends StatefulWidget {
  const PhoneVerificationScreen({super.key, this.client});
  final SupabaseClient? client;

  @override
  State<PhoneVerificationScreen> createState() =>
      _PhoneVerificationScreenState();
}

class _PhoneVerificationScreenState extends State<PhoneVerificationScreen> {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  late final SupabaseClient _client;
  String? _pendingPhone;
  String? _message;
  bool _busy = false;
  int _resendSeconds = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _client = widget.client ?? SupabaseConfig.client;
    _phone.text = _client.auth.currentUser?.phone ?? '';
  }

  @override
  void dispose() {
    _timer?.cancel();
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  void _startCooldown() {
    _timer?.cancel();
    _resendSeconds = 60;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() => _resendSeconds--);
      if (_resendSeconds <= 0) timer.cancel();
    });
  }

  Future<void> _send() async {
    final phone = _phone.text.trim().replaceAll(RegExp(r'[\s()-]'), '');
    if (!RegExp(r'^\+[1-9]\d{7,14}$').hasMatch(phone)) {
      setState(
        () => _message =
            'Enter your phone with country code, for example +919876543210.',
      );
      return;
    }
    if (_client.auth.currentUser == null) {
      setState(
        () => _message = 'Sign in with email before verifying your phone.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await _client.auth.updateUser(UserAttributes(phone: phone));
      if (!mounted) return;
      setState(() {
        _pendingPhone = phone;
        _code.clear();
        _message = 'Enter the SMS code sent to $phone.';
        _startCooldown();
      });
    } on AuthException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'Could not send the code. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify() async {
    final phone = _pendingPhone;
    final code = _code.text.trim();
    if (phone == null || !RegExp(r'^\d{6,10}$').hasMatch(code)) {
      setState(() => _message = 'Enter the complete code from your SMS.');
      return;
    }
    final owner = _client.auth.currentUser?.id;
    if (owner == null) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await _client.auth.verifyOTP(
        phone: phone,
        token: code,
        type: OtpType.phoneChange,
      );
      final user = (await _client.auth.getUser()).user;
      if (user?.id != owner ||
          user?.phoneConfirmedAt == null ||
          user?.phone?.replaceFirst('+', '') != phone.replaceFirst('+', '')) {
        throw StateError('Phone confirmation was not completed.');
      }
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on AuthException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'Could not confirm your phone. Try again or request a new code.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Verify phone')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text(
          'Verify your phone number for your existing RideSense account. You will continue to sign in with email.',
        ),
        const SizedBox(height: 20),
        TextField(
          controller: _phone,
          enabled: !_busy && _pendingPhone == null,
          keyboardType: TextInputType.phone,
          autofillHints: const [AutofillHints.telephoneNumber],
          decoration: const InputDecoration(
            labelText: 'Phone with country code',
            hintText: '+919876543210',
          ),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _busy || _resendSeconds > 0 ? null : _send,
          child: Text(
            _resendSeconds > 0
                ? 'Resend in ${_resendSeconds}s'
                : _pendingPhone == null
                ? 'Send verification SMS'
                : 'Resend code',
          ),
        ),
        if (_pendingPhone != null) ...[
          const SizedBox(height: 16),
          TextField(
            controller: _code,
            enabled: !_busy,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(10),
            ],
            autofillHints: const [AutofillHints.oneTimeCode],
            decoration: const InputDecoration(labelText: 'SMS code'),
          ),
          FilledButton(
            onPressed: _busy ? null : _verify,
            child: const Text('Verify phone'),
          ),
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                    _pendingPhone = null;
                    _code.clear();
                    _message = null;
                  }),
            child: const Text('Use a different number'),
          ),
        ],
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(_message!),
          ),
      ],
    ),
  );
}
