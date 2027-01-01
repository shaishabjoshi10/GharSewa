import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../services/auth_service.dart';
import '../utils/validators.dart';
import '../widgets/password_checklist.dart';

enum _Step { phone, code, account, password }

/// Forgot Password: enter the phone number, verify the texted code, then set a
/// new password. If the number has both a customer and a provider account, the
/// person picks which one. Pops the role that was changed.
class ForgotPasswordPage extends StatefulWidget {
  /// The role selected on the login screen; preselected if the number has both.
  final String initialRole;
  final String initialPhone;

  const ForgotPasswordPage({super.key, required this.initialRole, this.initialPhone = ''});

  @override
  State<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _ForgotPasswordPageState extends State<ForgotPasswordPage> {
  final _formKey = GlobalKey<FormState>();
  late final _phoneController = TextEditingController(text: widget.initialPhone);
  final _codeController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();

  _Step _step = _Step.phone;
  bool _busy = false;
  bool _obscure = true;
  String? _error;
  String? _info;
  Map<String, String> _tokens = const {}; // role -> reset token
  late String _role = widget.initialRole;

  Timer? _ticker;
  DateTime _expiresAt = DateTime.now();
  DateTime _resendAt = DateTime.now();
  int _resendsRemaining = 0;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _step == _Step.code) setState(() {}); // countdowns
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _phoneController.dispose();
    _codeController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  int _secondsUntil(DateTime t) {
    final s = t.difference(DateTime.now()).inSeconds;
    return s < 0 ? 0 : s;
  }

  /// Runs one server call with the shared busy and error handling.
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      await action();
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendCode({bool resend = false}) => _run(() async {
    final otp = await AuthService.requestPasswordReset(phone: _phoneController.text);
    if (!mounted) return;
    setState(() {
      final now = DateTime.now();
      _expiresAt = now.add(Duration(seconds: otp.expiresInSeconds));
      _resendAt = now.add(Duration(seconds: otp.resendAfterSeconds));
      _resendsRemaining = otp.resendsRemaining;
      _codeController.clear();
      _step = _Step.code;
      if (resend) _info = 'A new code has been sent.';
    });
  });

  Future<void> _verifyCode() => _run(() async {
    final tokens = await AuthService.verifyResetOtp(
      phone: _phoneController.text,
      otpCode: _codeController.text,
    );
    if (!mounted) return;
    setState(() {
      _tokens = tokens;
      if (!tokens.containsKey(_role)) _role = tokens.keys.first;
      _step = tokens.length > 1 ? _Step.account : _Step.password;
    });
  });

  Future<void> _savePassword() => _run(() async {
    await AuthService.resetPassword(resetToken: _tokens[_role]!, newPassword: _passwordController.text);
    if (mounted) Navigator.pop(context, _role);
  });

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    switch (_step) {
      case _Step.phone:
        _sendCode();
      case _Step.code:
        if (_secondsUntil(_expiresAt) > 0) _verifyCode();
      case _Step.account:
        setState(() => _step = _Step.password);
      case _Step.password:
        _savePassword();
    }
  }

  void _back() {
    if (_step == _Step.phone) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _step = _Step.phone;
      _tokens = const {};
      _passwordController.clear();
      _confirmController.clear();
      _error = null;
      _info = null;
    });
  }

  InputDecoration _decoration(String hint, IconData icon, {Widget? suffix}) {
    OutlineInputBorder border(Color color) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: color),
    );
    return InputDecoration(
      hintText: hint,
      prefixIcon: Icon(icon, color: kPrimaryGreen),
      suffixIcon: suffix,
      filled: true,
      fillColor: Colors.white,
      border: border(Colors.grey.shade300),
      enabledBorder: border(Colors.grey.shade300),
      focusedBorder: border(kPrimaryGreen),
    );
  }

  Widget _banner(String message, MaterialColor color) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 16),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: color.shade50,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: color.shade200),
    ),
    child: Text(message, style: TextStyle(fontSize: 14, color: color.shade700)),
  );

  String _label(String role) => role == 'customer' ? 'Customer' : 'Service Provider';

  List<Widget> _fields() {
    switch (_step) {
      case _Step.phone:
        return [
          TextFormField(
            key: const ValueKey('phone'),
            controller: _phoneController,
            enabled: !_busy,
            keyboardType: TextInputType.phone,
            validator: validateMobileNumber,
            onFieldSubmitted: (_) => _submit(),
            decoration: _decoration('Mobile number', Icons.phone_outlined),
          ),
        ];
      case _Step.code:
        final expiresIn = _secondsUntil(_expiresAt);
        final resendIn = _secondsUntil(_resendAt);
        return [
          TextFormField(
            key: const ValueKey('code'),
            controller: _codeController,
            enabled: !_busy,
            keyboardType: TextInputType.number,
            maxLength: 6,
            autofillHints: const [AutofillHints.oneTimeCode],
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            validator: (v) => (v ?? '').length == 6 ? null : 'Enter the 6-digit code',
            onFieldSubmitted: (_) => _submit(),
            decoration: _decoration('6-digit code', Icons.sms_outlined),
          ),
          Text(
            expiresIn == 0
                ? 'This code has expired — request a new one.'
                : 'Code expires in ${expiresIn ~/ 60}:${(expiresIn % 60).toString().padLeft(2, '0')}',
            style: TextStyle(fontSize: 14, color: expiresIn == 0 ? Colors.red.shade600 : Colors.grey.shade700),
          ),
          TextButton(
            onPressed: (!_busy && resendIn == 0 && _resendsRemaining > 0) ? () => _sendCode(resend: true) : null,
            child: Text(
              _resendsRemaining == 0
                  ? 'No resends left. Try again later.'
                  : resendIn > 0
                  ? 'Resend code in ${resendIn}s'
                  : 'Resend code',
            ),
          ),
        ];
      case _Step.account:
        return [
          for (final role in _tokens.keys)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                role == _role ? Icons.radio_button_checked : Icons.radio_button_off,
                color: kPrimaryGreen,
              ),
              title: Text('${_label(role)} account'),
              onTap: () => setState(() => _role = role),
            ),
        ];
      case _Step.password:
        return [
          TextFormField(
            key: const ValueKey('password'),
            controller: _passwordController,
            enabled: !_busy,
            obscureText: _obscure,
            validator: validateNewPassword,
            decoration: _decoration(
              'New password',
              Icons.lock_outline_rounded,
              suffix: IconButton(
                icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          const SizedBox(height: 8),
          PasswordChecklist(controller: _passwordController),
          const SizedBox(height: 16),
          TextFormField(
            key: const ValueKey('confirm'),
            controller: _confirmController,
            enabled: !_busy,
            obscureText: _obscure,
            validator: (v) => v == _passwordController.text ? null : 'Passwords do not match',
            onFieldSubmitted: (_) => _submit(),
            decoration: _decoration('Confirm new password', Icons.lock_outline_rounded),
          ),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final (title, help, action) = switch (_step) {
      _Step.phone => ('Forgot Password', 'We will text a code to your registered mobile number.', 'Send Code'),
      _Step.code => (
      'Enter Code',
      'Enter the 6-digit code we sent to ${_phoneController.text.trim()}.',
      'Verify Code',
      ),
      _Step.account => (
      'Choose Account',
      'This number has two accounts. Which password do you want to reset?',
      'Continue',
      ),
      _Step.password => ('New Password', 'Choose a new password for your ${_label(_role)} account.', 'Change Password'),
    };

    // The system back gesture follows the same steps as the arrow.
    return PopScope(
      canPop: _step == _Step.phone && !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(icon: const Icon(Icons.arrow_back_rounded), onPressed: _busy ? null : _back),
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Form(
              key: _formKey,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: kDarkText)),
                  const SizedBox(height: 8),
                  Text(help, style: TextStyle(fontSize: 14, color: Colors.grey.shade700)),
                  const SizedBox(height: 24),
                  if (_error != null) _banner(_error!, Colors.red),
                  if (_info != null) _banner(_info!, Colors.green),
                  ..._fields(),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _busy ? null : _submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: kPrimaryGreen,
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: _busy
                          ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                          : Text(action, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}