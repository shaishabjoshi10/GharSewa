import 'dart:async';

import 'package:flutter/material.dart';

import '../main.dart';
import '../services/email_service.dart';

/// The one wording of an account's email status, used wherever it is shown.
/// [verified] is null until the server has answered; a failed check is never
/// reported as "not verified".
class EmailStatusLabel extends StatelessWidget {
  final bool? verified;
  final bool failed;

  const EmailStatusLabel({super.key, required this.verified, this.failed = false});

  @override
  Widget build(BuildContext context) {
    final (IconData icon, String text, Color color) = switch (verified) {
      true => (Icons.verified_rounded, 'Email Verified', kPrimaryGreen),
      false => (Icons.error_outline_rounded, 'Email Not Verified', Colors.orange.shade800),
      null when failed => (Icons.cloud_off_rounded, "Couldn't check email status", Colors.grey.shade800),
      null => (Icons.hourglass_empty_rounded, 'Checking…', Colors.grey.shade800),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 6),
        Flexible(
          child: Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 14)),
        ),
      ],
    );
  }
}

/// Verification status, "send link" and "resend" for the address typed in
/// [controller]. Shows nothing until the text looks like an email address.
class EmailVerificationSection extends StatefulWidget {
  final String accessToken;
  final TextEditingController controller;

  /// True if the typed address must be saved before a link can be sent.
  final bool Function()? needsSave;

  /// Runs before sending; return false to cancel.
  final Future<bool> Function()? beforeSend;

  const EmailVerificationSection({
    super.key,
    required this.accessToken,
    required this.controller,
    this.needsSave,
    this.beforeSend,
  });

  @override
  State<EmailVerificationSection> createState() => _EmailVerificationSectionState();
}

class _EmailVerificationSectionState extends State<EmailVerificationSection> with WidgetsBindingObserver {
  static final _emailPattern = RegExp(r'^[\w.\-+]+@[\w\-]+(\.[\w\-]+)*\.[a-zA-Z]{2,}$');

  late String _email = _typed;
  bool? _verified; // null while unknown
  bool _checkFailed = false;
  bool _sent = false;
  bool _busy = false;
  String? _message;
  int _cooldown = 0;
  Timer? _debounce;
  Timer? _timer;

  String get _typed => widget.controller.text.trim().toLowerCase();
  bool get _valid => _emailPattern.hasMatch(_email);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_onTextChanged);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_onTextChanged);
    _debounce?.cancel();
    _timer?.cancel();
    super.dispose();
  }

  // Coming back from the mail app or browser: pick up the new status.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _verified != true) _check();
  }

  void _onTextChanged() {
    if (_typed == _email) return;
    _debounce?.cancel();
    _timer?.cancel();
    setState(() {
      _email = _typed;
      _verified = null;
      _checkFailed = false;
      _sent = false;
      _message = null;
      _cooldown = 0;
    });
    _debounce = Timer(const Duration(milliseconds: 600), _check);
  }

  Future<void> _check({bool userAsked = false}) async {
    if (!_valid) return;
    final email = _email;
    try {
      final verified = await EmailService.isVerified(widget.accessToken, email);
      if (!mounted || email != _email) return;
      setState(() {
        _verified = verified;
        _checkFailed = false;
        _message = !verified && userAsked
            ? 'Not verified yet. Open the link in the email and tap "Verify email".'
            : null;
      });
    } on EmailServiceException catch (e) {
      if (!mounted || email != _email) return;
      // The status is unknown, so keep whatever was last known.
      setState(() {
        _checkFailed = true;
        _message = e.message;
      });
    }
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (widget.beforeSend != null && !await widget.beforeSend!()) return;
      final email = _typed;
      final wait = await EmailService.sendLink(widget.accessToken, email);
      if (!mounted || email != _email) return;
      setState(() {
        _sent = true;
        _cooldown = wait;
        _message = 'Link sent to $email. Check your inbox and spam folder.';
      });
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (_cooldown <= 1) timer.cancel();
        if (mounted) setState(() => _cooldown--);
      });
    } on EmailServiceException catch (e) {
      // It may have been verified elsewhere in the meantime.
      await _check();
      if (mounted && _verified != true) setState(() => _message = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_valid) return const SizedBox.shrink();
    final verified = _verified == true;
    final String sendLabel;
    if (_cooldown > 0) {
      sendLabel = 'Resend in ${_cooldown}s';
    } else if (_sent) {
      sendLabel = 'Resend link';
    } else {
      sendLabel = widget.needsSave?.call() == true ? 'Save & verify' : 'Send verification link';
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EmailStatusLabel(verified: _verified, failed: _checkFailed),
          if (!verified) ...[
            if (_message != null) ...[
              const SizedBox(height: 4),
              Text(_message!, style: TextStyle(fontSize: 13, color: Colors.grey.shade800)),
            ],
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: _busy || _cooldown > 0 || (_verified == null && !_checkFailed) ? null : _send,
                  child: Text(_busy ? 'Sending…' : sendLabel),
                ),
                TextButton(
                  onPressed: _busy ? null : () => _check(userAsked: true),
                  child: const Text("I've clicked the link"),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}