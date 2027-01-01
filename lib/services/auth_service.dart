import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_config.dart';

/// Thrown for any login/signup failure with a message safe to show the user.
class AuthException implements Exception {
  final String message;
  AuthException(this.message);

  @override
  String toString() => message;
}

class AuthUser {
  final String id;
  final String fullName;
  final String? email;
  final String? phone;
  final String role;

  AuthUser({
    required this.id,
    required this.fullName,
    required this.role,
    this.email,
    this.phone,
  });

  factory AuthUser.fromJson(Map<String, dynamic> json) {
    return AuthUser(
      id: json['id'].toString(),
      fullName: json['full_name'] as String,
      email: json['email'] as String?,
      phone: json['phone'] as String?,
      role: json['role'] as String,
    );
  }
}

class AuthResult {
  final String accessToken;
  final AuthUser user;
  AuthResult({required this.accessToken, required this.user});
}

/// What the server says after texting a verification code.
class OtpSendResult {
  final int expiresInSeconds;
  final int resendAfterSeconds;
  final int resendsRemaining;

  OtpSendResult({
    required this.expiresInSeconds,
    required this.resendAfterSeconds,
    required this.resendsRemaining,
  });

  factory OtpSendResult.fromJson(Map<String, dynamic> json) {
    return OtpSendResult(
      expiresInSeconds: json['expires_in_seconds'] as int,
      resendAfterSeconds: json['resend_after_seconds'] as int,
      resendsRemaining: json['resends_remaining'] as int,
    );
  }
}

class AuthService {
  static const String _baseUrl = '$apiBaseUrl/api/auth';

  static Future<AuthResult> login({
    required String phone,
    required String password,
    required String role,
  }) {
    return _post('/login', {
      'phone': phone.trim(),
      'password': password,
      'role': role,
    });
  }

  /// Step 1 of signup: text a one-time code to [phone]. Also used to resend.
  /// Throws [AuthException] (with the server's message) if the number is
  /// invalid or already registered, or a limit has been hit.
  static Future<OtpSendResult> sendSignupOtp({
    required String phone,
    required String role,
  }) async {
    final data = await _request('/otp/send', {'phone': phone.trim(), 'role': role});
    return OtpSendResult.fromJson(data);
  }

  /// Step 2 of signup: create the account. The server checks [otpCode]
  /// itself and creates nothing unless it is valid.
  static Future<AuthResult> signup({
    required String fullName,
    required String phone,
    required String password,
    required String role,
    required String otpCode,
  }) {
    return _post('/signup', {
      'full_name': fullName.trim(),
      'phone': phone.trim(),
      'password': password,
      'role': role,
      'otp_code': otpCode.trim(),
    });
  }

  /// Forgot Password, step 1: text a reset code. Also used to resend. Throws
  /// [AuthException] if neither account type uses this number.
  static Future<OtpSendResult> requestPasswordReset({required String phone}) async {
    final data = await _request('/password/forgot', {'phone': phone.trim()});
    return OtpSendResult.fromJson(data);
  }

  /// Step 2: exchange the code for a short-lived reset token for each account
  /// on this number, keyed by role ('customer' / 'provider').
  static Future<Map<String, String>> verifyResetOtp({
    required String phone,
    required String otpCode,
  }) async {
    final data = await _request('/password/verify-otp', {
      'phone': phone.trim(),
      'otp_code': otpCode.trim(),
    });
    return {
      for (final account in data['accounts'] as List<dynamic>)
        account['role'] as String: account['reset_token'] as String,
    };
  }

  /// Step 3: set the new password.
  static Future<void> resetPassword({
    required String resetToken,
    required String newPassword,
  }) async {
    await _request('/password/reset', {'reset_token': resetToken, 'new_password': newPassword});
  }

  static Future<AuthResult> _post(String path, Map<String, dynamic> body) async {
    final data = await _request(path, body);
    return AuthResult(
      accessToken: data['access_token'] as String,
      user: AuthUser.fromJson(data['user'] as Map<String, dynamic>),
    );
  }

  /// POSTs [body] and returns the decoded JSON of a 200/201 response.
  /// Anything else becomes an [AuthException] with a message safe to show.
  static Future<Map<String, dynamic>> _request(String path, Map<String, dynamic> body) async {
    late final http.Response response;

    try {
      response = await http
          .post(
        Uri.parse('$_baseUrl$path'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      )
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw AuthException('Request timed out. Please check your connection.');
    } catch (_) {
      throw AuthException('Unable to reach the server. Please check your connection.');
    }

    Map<String, dynamic> data;
    try {
      data = jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      throw AuthException('Unexpected response from server.');
    }

    if (response.statusCode == 200 || response.statusCode == 201) {
      return data;
    }

    throw AuthException(_extractErrorMessage(data));
  }

  /// FastAPI returns {"detail": "message"} for normal errors and
  /// {"detail": [{"msg": "...", ...}, ...]} for 422 validation errors.
  static String _extractErrorMessage(Map<String, dynamic> data) {
    final detail = data['detail'];
    if (detail is String) return detail;
    if (detail is List && detail.isNotEmpty) {
      final first = detail.first;
      if (first is Map && first['msg'] != null) {
        var msg = first['msg'].toString();
        // Pydantic prefixes custom validator errors with "Value error, "
        const prefix = 'Value error, ';
        if (msg.startsWith(prefix)) msg = msg.substring(prefix.length);
        return msg;
      }
    }
    return 'Something went wrong. Please try again.';
  }
}