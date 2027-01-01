import 'dart:convert';

/// Any phone number an existing account may have been created with.
String? validateLoginPhone(String? value) {
  final v = value?.trim() ?? '';
  if (v.isEmpty) return 'Enter your phone number';
  if (!RegExp(r'^\+?[0-9\s\-().]+$').hasMatch(v) || v.replaceAll(RegExp(r'[^0-9]'), '').length < 7) {
    return 'Enter a valid phone number';
  }
  return null;
}

/// A number we can text: a Nepal mobile, 10 digits starting with 9, optionally
/// with a +977 / 977 prefix. The server re-checks and normalises it.
String? validateMobileNumber(String? value) {
  final v = (value ?? '').replaceAll(RegExp(r'[\s\-]'), '');
  if (v.isEmpty) return 'Enter your mobile number';
  if (!RegExp(r'^(\+?977)?9\d{9}$').hasMatch(v)) {
    return 'Enter a valid Nepal mobile number (10 digits, e.g. 98XXXXXXXX)';
  }
  return null;
}

/// One rule for a password being set.
class PasswordRequirement {
  final String label;
  final bool Function(String password) isMet;

  const PasswordRequirement(this.label, this.isMet);
}

/// Shown as a checklist and enforced by [validateNewPassword]. The server
/// enforces the same rules (app/schemas.py), so change both together.
final List<PasswordRequirement> passwordRequirements = [
  PasswordRequirement('At least 8 characters', (v) => v.runes.length >= 8),
  PasswordRequirement('One uppercase letter', (v) => v.contains(RegExp(r'[A-Z]'))),
  PasswordRequirement('One number', (v) => v.contains(RegExp(r'[0-9]'))),
  // Punctuation or a symbol. Spaces and non-English letters don't count.
  PasswordRequirement('One special character', (v) => v.contains(RegExp(r'[\p{P}\p{S}]', unicode: true))),
];

String? validateNewPassword(String? value) {
  final v = value ?? '';
  if (v.trim().isEmpty) return 'Enter a password';
  if (!passwordRequirements.every((r) => r.isMet(v))) return 'Password does not meet all requirements';
  if (utf8.encode(v).length > 72) return 'Password is too long';
  return null;
}