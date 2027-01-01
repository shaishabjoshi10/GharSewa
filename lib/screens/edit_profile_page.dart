import 'dart:io';

import 'package:flutter/material.dart';

import '../main.dart';
import '../models/customer_profile.dart';
import '../services/api_config.dart';
import '../services/profile_service.dart';
import '../widgets/email_verification_section.dart';
import '../widgets/profile_picture_picker.dart';

/// The Edit Profile form. Save is enabled once something has changed. The
/// photo is saved as soon as it is picked and confirmed.
class EditProfilePage extends StatefulWidget {
  final String accessToken;
  final CustomerProfile profile;

  /// Called after every successful change (details or photo).
  final ValueChanged<CustomerProfile> onChanged;

  const EditProfilePage({
    super.key,
    required this.accessToken,
    required this.profile,
    required this.onChanged,
  });

  @override
  State<EditProfilePage> createState() => _EditProfilePageState();
}

class _EditProfilePageState extends State<EditProfilePage> {
  final _formKey = GlobalKey<FormState>();
  // The last saved version; "Save & verify" updates it without leaving the page.
  late CustomerProfile _profile = widget.profile;
  late final _nameController = TextEditingController(text: widget.profile.name);
  late final _emailController = TextEditingController(text: widget.profile.email ?? '');
  late final _dobController = TextEditingController(text: _format(widget.profile.dateOfBirth));
  late DateTime? _dob = widget.profile.dateOfBirth;
  late String? _gender = widget.profile.gender;
  late String? _pictureUrl = widget.profile.profilePictureUrl;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _dobController.dispose();
    super.dispose();
  }

  static String _format(DateTime? d) => d == null
      ? ''
      : '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  bool get _hasChanges =>
      _nameController.text.trim() != _profile.name ||
      _emailController.text.trim() != (_profile.email ?? '') ||
      _dob != _profile.dateOfBirth ||
      _gender != _profile.gender;

  bool get _emailNeedsSave => _emailController.text.trim().toLowerCase() != (_profile.email ?? '').toLowerCase();

  String? _validateName(String? value) {
    final v = (value ?? '').trim();
    if (v.length < 2) return 'Enter your full name';
    if (!RegExp(r"^[\p{L}\p{M} .'\-]+$", unicode: true).hasMatch(v)) return 'Use letters only';
    return null;
  }

  String? _validateEmail(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return null; // optional
    return RegExp(r'^[\w.\-+]+@[\w\-]+\.[a-zA-Z]{2,}$').hasMatch(v) ? null : 'Enter a valid email address';
  }

  Future<void> _pickDate() async {
    FocusScope.of(context).unfocus();
    final now = DateTime.now();
    final first = DateTime(1900);
    var initial = _dob ?? DateTime(2000);
    if (initial.isBefore(first) || initial.isAfter(now)) initial = now;
    final picked = await showDatePicker(context: context, initialDate: initial, firstDate: first, lastDate: now);
    if (picked == null || !mounted) return;
    setState(() {
      _dob = picked;
      _dobController.text = _format(picked);
    });
  }

  Future<void> _save() async {
    if (!await _persist() || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Profile updated.')));
    Navigator.pop(context);
  }

  /// A link can only be sent to the saved email, so save first if it changed.
  Future<bool> _saveForVerification() async => !_emailNeedsSave || await _persist();

  Future<bool> _persist() async {
    if (_saving || !_formKey.currentState!.validate()) return false;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await ProfileService.updatePersonalDetails(
        accessToken: widget.accessToken,
        fullName: _nameController.text,
        email: _emailController.text,
        dateOfBirth: _dob,
        gender: _gender,
      );
      if (!mounted) return false;
      widget.onChanged(updated);
      // Show what the server stored (it tidies spaces and letter case).
      _nameController.text = updated.name;
      _emailController.text = updated.email ?? '';
      setState(() => _profile = updated);
      return true;
    } on ProfileServiceException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    return false;
  }

  Future<String?> _uploadPicture(File file) async {
    final updated = await ProfileService.uploadProfilePicture(accessToken: widget.accessToken, file: file);
    widget.onChanged(updated);
    return updated.profilePictureUrl;
  }

  Future<void> _removePicture() async {
    try {
      final updated = await ProfileService.deleteProfilePicture(widget.accessToken);
      widget.onChanged(updated);
      if (mounted) setState(() => _pictureUrl = null);
    } on ProfileServiceException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard changes?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep editing')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Discard')),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  InputDecoration _decoration(String label, {Widget? suffix}) {
    OutlineInputBorder border(Color color) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(6),
          borderSide: BorderSide(color: color),
        );
    return InputDecoration(
      labelText: label,
      floatingLabelBehavior: FloatingLabelBehavior.always,
      suffixIcon: suffix,
      border: border(Colors.grey.shade400),
      enabledBorder: border(Colors.grey.shade400),
      focusedBorder: border(kPrimaryGreen),
    );
  }

  Widget _genderOption(String value, String label) => Expanded(
        child: InkWell(
          onTap: _saving ? null : () => setState(() => _gender = value),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Icon(
                  _gender == value ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: _gender == value ? kPrimaryGreen : Colors.grey,
                ),
                const SizedBox(width: 8),
                Flexible(child: Text(label, style: const TextStyle(fontSize: 16, color: kDarkText))),
              ],
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final changed = _hasChanges;
    return PopScope(
      canPop: !changed && !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving) _confirmDiscard();
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(
          backgroundColor: Colors.white,
          foregroundColor: kDarkText,
          centerTitle: true,
          title: const Text('Edit profile', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
          actions: [
            PopupMenuButton<String>(
              enabled: _pictureUrl != null && !_saving,
              onSelected: (_) => _removePicture(),
              itemBuilder: (_) => const [PopupMenuItem(value: 'remove', child: Text('Remove photo'))],
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Form(
                    key: _formKey,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ProfilePictureAvatar(
                          radius: 40,
                          imageUrl: _pictureUrl == null ? null : '$apiBaseUrl$_pictureUrl',
                          uploadPicture: _uploadPicture,
                          onPictureUpdated: (url) => setState(() => _pictureUrl = url),
                        ),
                        const SizedBox(height: 28),
                        if (_error != null) ...[
                          Text(_error!, style: TextStyle(color: Colors.red.shade700)),
                          const SizedBox(height: 16),
                        ],
                        TextFormField(
                          controller: _nameController,
                          enabled: !_saving,
                          maxLength: 100,
                          textCapitalization: TextCapitalization.words,
                          validator: _validateName,
                          onChanged: (_) => setState(() {}),
                          decoration: _decoration('Full legal name').copyWith(counterText: ''),
                        ),
                        const SizedBox(height: 24),
                        TextFormField(
                          controller: _emailController,
                          enabled: !_saving,
                          keyboardType: TextInputType.emailAddress,
                          validator: _validateEmail,
                          onChanged: (_) => setState(() {}),
                          decoration: _decoration('Email address'),
                        ),
                        EmailVerificationSection(
                          accessToken: widget.accessToken,
                          controller: _emailController,
                          needsSave: () => _emailNeedsSave,
                          beforeSend: _saveForVerification,
                        ),
                        const SizedBox(height: 24),
                        TextFormField(
                          controller: _dobController,
                          enabled: !_saving,
                          readOnly: true,
                          onTap: _pickDate,
                          decoration: _decoration(
                            'Date of Birth',
                            suffix: const Icon(Icons.calendar_today_outlined),
                          ),
                        ),
                        const SizedBox(height: 28),
                        Text('Gender', style: TextStyle(fontSize: 16, color: Colors.grey.shade700)),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            _genderOption('male', 'Male'),
                            _genderOption('female', 'Female'),
                            _genderOption('other', 'Other'),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: changed && !_saving ? _save : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: kPrimaryGreen,
                      disabledBackgroundColor: kPrimaryGreen.withValues(alpha: 0.45),
                      disabledForegroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 18),
                    ),
                    child: _saving
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Text('Save', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
