import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../services/auth_service.dart';

/// Step 2 of signup: the person types the 6-digit code texted to their phone.
///
/// The account is created here, by [AuthService.signup], which sends the code
/// to the server together with the signup details — the server checks the
/// code and only then creates the account. Pops `true` once that succeeds, so
/// the signup page can carry on to login; popping any other way means
/// nothing was created.
class OtpVerificationPage extends StatefulWidget {
  final String fullName;
  final String phone;
  final String password;
  final String role;
  final OtpSendResult initialOtp;

  const OtpVerificationPage({
    super.key,
    required this.fullName,
    required this.phone,
    required this.password,
    required this.role,
    required this.initialOtp,
  });

  @override
  State<OtpVerificationPage> createState() => _OtpVerificationPageState();
}

class _OtpVerificationPageState extends State<OtpVerificationPage> {
  static const _codeLength = 6;

  final _codeController = TextEditingController();
  Timer? _ticker;

  // Countdowns run off deadlines rather than decrementing a counter, so they
  // stay correct if the app is backgrounded while the timer is paused.
  late DateTime _expiresAt;
  late DateTime _resendAt;
  late int _resendsRemaining;

  bool _verifying = false;
  bool _resending = false;
  String? _error;
  String? _info;

  @override
  void initState() {
    super.initState();
    _applyOtp(widget.initialOtp);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {}); // refresh the countdowns
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _codeController.dispose();
    super.dispose();
  }

  void _applyOtp(OtpSendResult otp) {
    final now = DateTime.now();
    _expiresAt = now.add(Duration(seconds: otp.expiresInSeconds));
    _resendAt = now.add(Duration(seconds: otp.resendAfterSeconds));
    _resendsRemaining = otp.resendsRemaining;
  }

  int _secondsUntil(DateTime t) {
    final s = t.difference(DateTime.now()).inSeconds;
    return s < 0 ? 0 : s;
  }

  String _mmss(int seconds) =>
      '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';

  bool get _expired => _secondsUntil(_expiresAt) == 0;
  bool get _codeComplete => _codeController.text.length == _codeLength;

  Future<void> _verify() async {
    if (!_codeComplete || _expired || _verifying) return;
    setState(() {
      _verifying = true;
      _error = null;
      _info = null;
    });

    try {
      await AuthService.signup(
        fullName: widget.fullName,
        phone: widget.phone,
        password: widget.password,
        role: widget.role,
        otpCode: _codeController.text,
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Something went wrong. Please check your connection.');
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }

  Future<void> _resend() async {
    if (_resending || _verifying) return;
    setState(() {
      _resending = true;
      _error = null;
      _info = null;
    });

    try {
      final otp = await AuthService.sendSignupOtp(phone: widget.phone, role: widget.role);
      if (!mounted) return;
      _codeController.clear();
      setState(() {
        _applyOtp(otp);
        _info = 'A new code has been sent.';
      });
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'Something went wrong. Please check your connection.');
    } finally {
      if (mounted) setState(() => _resending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final expiresIn = _secondsUntil(_expiresAt);
    final resendIn = _secondsUntil(_resendAt);
    final canResend = resendIn == 0 && _resendsRemaining > 0 && !_resending && !_verifying;

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 24),
              IconButton(
                tooltip: 'Back',
                onPressed: _verifying ? null : () => Navigator.pop(context),
                icon: const Icon(Icons.arrow_back_rounded),
                alignment: Alignment.centerLeft,
                padding: EdgeInsets.zero,
              ),
              const SizedBox(height: 16),
              Center(
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: const BoxDecoration(color: kLightGreenBg, shape: BoxShape.circle),
                  child: const Icon(Icons.sms_outlined, size: 34, color: kPrimaryGreen),
                ),
              ),
              const SizedBox(height: 20),
              const Center(
                child: Text(
                  'Verify your number',
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: kDarkText),
                ),
              ),
              const SizedBox(height: 8),
              Center(
                child: Text(
                  'Enter the 6-digit code we sent to\n${widget.phone.trim()}',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, height: 1.4, color: Colors.grey.shade700),
                ),
              ),
              const SizedBox(height: 28),

              if (_error != null) _banner(_error!, isError: true),
              if (_info != null) _banner(_info!, isError: false),

              TextField(
                controller: _codeController,
                autofocus: true,
                enabled: !_verifying,
                keyboardType: TextInputType.number,
                textAlign: TextAlign.center,
                maxLength: _codeLength,
                autofillHints: const [AutofillHints.oneTimeCode],
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700, letterSpacing: 10, color: kDarkText),
                onChanged: (_) => setState(() => _error = null),
                onSubmitted: (_) => _verify(),
                decoration: InputDecoration(
                  counterText: '',
                  hintText: '••••••',
                  hintStyle: TextStyle(color: Colors.grey.shade600, letterSpacing: 10),
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: Colors.grey.shade300),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: Colors.grey.shade300),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: kPrimaryGreen),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Center(
                child: Text(
                  _expired ? 'This code has expired — request a new one.' : 'Code expires in ${_mmss(expiresIn)}',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: _expired ? Colors.red.shade600 : Colors.grey.shade700,
                  ),
                ),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: (_codeComplete && !_expired && !_verifying) ? _verify : null,
                  style: FilledButton.styleFrom(
                    backgroundColor: kPrimaryGreen,
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  child: _verifying
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Text('Verify & Create Account',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                ),
              ),
              const SizedBox(height: 20),
              Center(
                child: Column(
                  children: [
                    Text("Didn't get the code?", style: TextStyle(color: Colors.grey.shade700)),
                    TextButton(
                      onPressed: canResend ? _resend : null,
                      child: _resending
                          ? const SizedBox(
                              height: 16,
                              width: 16,
                              child: CircularProgressIndicator(strokeWidth: 2, color: kPrimaryGreen),
                            )
                          : Text(
                              _resendsRemaining == 0
                                  ? 'Resend code'
                                  : resendIn > 0
                                      ? 'Resend code in ${resendIn}s'
                                      : 'Resend code',
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                    ),
                    Text(
                      _resendsRemaining == 0
                          ? 'No resends left. Go back to change the number, or try again later.'
                          : '$_resendsRemaining ${_resendsRemaining == 1 ? 'resend' : 'resends'} left',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }

  Widget _banner(String message, {required bool isError}) {
    final base = isError ? Colors.red : Colors.green;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: base.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: base.shade200),
      ),
      child: Row(
        children: [
          Icon(isError ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
              color: base.shade400, size: 18),
          const SizedBox(width: 8),
          Expanded(child: Text(message, style: TextStyle(fontSize: 14, color: base.shade700))),
        ],
      ),
    );
  }
}
