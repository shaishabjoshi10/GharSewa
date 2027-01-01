import 'package:flutter/material.dart';

import '../main.dart';
import '../models/customer_profile.dart';
import '../services/api_config.dart';
import '../services/email_service.dart';
import '../services/profile_service.dart';
import '../widgets/email_verification_section.dart';
import 'edit_profile_page.dart';

/// Read-only "Profile & Authentication" screen with an Edit Profile button.
class CustomerProfilePage extends StatefulWidget {
  final String accessToken;

  /// Called whenever the profile is loaded or changed.
  final ValueChanged<CustomerProfile> onChanged;

  const CustomerProfilePage({super.key, required this.accessToken, required this.onChanged});

  @override
  State<CustomerProfilePage> createState() => _CustomerProfilePageState();
}

class _CustomerProfilePageState extends State<CustomerProfilePage> with WidgetsBindingObserver {
  CustomerProfile? _profile;
  String? _error;
  bool? _emailVerified; // as stored on the server; null until it has answered
  bool _emailCheckFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // The link is opened in the mail app or browser: re-read on the way back.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkEmail();
  }

  Future<void> _checkEmail() async {
    final email = _profile?.email;
    if (email == null || email.isEmpty) return;
    try {
      final verified = await EmailService.isVerified(widget.accessToken, email);
      if (!mounted || email != _profile?.email) return;
      setState(() {
        _emailVerified = verified;
        _emailCheckFailed = false;
      });
    } on EmailServiceException {
      if (mounted && email == _profile?.email) setState(() => _emailCheckFailed = true);
    }
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final profile = await ProfileService.getMyProfile(widget.accessToken);
      if (mounted) _show(profile);
    } on ProfileServiceException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not load your profile.');
    }
  }

  void _show(CustomerProfile profile) {
    setState(() {
      // A different address has its own status.
      if (profile.email != _profile?.email) {
        _emailVerified = null;
        _emailCheckFailed = false;
      }
      _profile = profile;
    });
    widget.onChanged(profile);
    _checkEmail();
  }

  Future<void> _edit() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EditProfilePage(
          accessToken: widget.accessToken,
          profile: _profile!,
          onChanged: (updated) {
            if (mounted) _show(updated);
          },
        ),
      ),
    );
    // It may have been verified while Edit Profile was open.
    _checkEmail();
  }

  static String _formatDob(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}-${d.month.toString().padLeft(2, '0')}-${d.year}';

  Widget _detail(String label, String? value, {Widget? footer}) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
        const SizedBox(height: 4),
        Text(
          (value == null || value.isEmpty) ? 'Not added' : value,
          style: const TextStyle(fontSize: 16, color: kDarkText),
        ),
        if (footer != null) ...[const SizedBox(height: 6), footer],
        const Divider(height: 24),
      ],
    ),
  );

  Widget _body() {
    final profile = _profile;
    if (profile == null) {
      if (_error == null) return const Center(child: CircularProgressIndicator(color: kPrimaryGreen));
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              TextButton(onPressed: _load, child: const Text('Try again')),
            ],
          ),
        ),
      );
    }

    final picture = profile.profilePictureUrl;
    final gender = profile.gender;
    final dob = profile.dateOfBirth;
    return ListView(
      children: [
        Container(
          width: double.infinity,
          color: const Color(0xFFF7F8FA),
          padding: const EdgeInsets.fromLTRB(16, 28, 16, 14),
          child: Text(
            'PROFILE INFO',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Colors.grey.shade700),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  CircleAvatar(
                    radius: 34,
                    backgroundColor: Colors.grey.shade300,
                    backgroundImage: picture != null ? NetworkImage('$apiBaseUrl$picture') : null,
                    onBackgroundImageError: picture != null ? (_, _) {} : null,
                    child: picture == null ? const Icon(Icons.person, size: 44, color: Colors.white) : null,
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _edit,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFF0F2F4),
                      foregroundColor: kDarkText,
                    ),
                    icon: const Icon(Icons.edit, size: 16),
                    label: const Text('EDIT PROFILE', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              _detail('Full legal name', profile.name),
              _detail(
                'Email address',
                profile.email,
                footer: profile.email == null
                    ? null
                    : InkWell(
                  onTap: _checkEmail, // tap to read the status again
                  child: EmailStatusLabel(verified: _emailVerified, failed: _emailCheckFailed),
                ),
              ),
              _detail('Phone Number', profile.phone),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _detail(
                      'Gender',
                      gender == null ? null : gender[0].toUpperCase() + gender.substring(1),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(child: _detail('Date of Birth', dob == null ? null : _formatDob(dob))),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: kDarkText,
        centerTitle: true,
        title: const Text('Profile & Authentication', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
      ),
      body: SafeArea(child: _body()),
    );
  }
}