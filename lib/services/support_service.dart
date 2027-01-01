import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_config.dart';

/// Contact details shown in Help & Support.
/// TODO: replace these placeholders with GharSewa's real email and phone.
const String kSupportEmail = 'support@gharsewa.example';
const String kSupportPhone = '+977-9800000000';

class SupportException implements Exception {
  final String message;
  SupportException(this.message);

  @override
  String toString() => message;
}

/// Sending problem reports, and reading/resolving them as the admin.
class SupportService {
  static const _timeout = Duration(seconds: 15);

  static Map<String, String> _headers(String token) => {
    'Content-Type': 'application/json',
    'Authorization': 'Bearer $token',
  };

  static Future<void> sendReport({
    required String accessToken,
    required String category,
    required String message,
  }) async {
    await _send(
          () => http.post(
        Uri.parse('$apiBaseUrl/api/support/reports'),
        headers: _headers(accessToken),
        body: jsonEncode({'category': category, 'message': message.trim()}),
      ),
      expected: 201,
    );
  }

  /// [status] is 'open' or 'resolved'. Admin only.
  static Future<List<Map<String, dynamic>>> getReports({
    required String accessToken,
    required String status,
  }) async {
    final data = await _send(
          () => http.get(
        Uri.parse('$apiBaseUrl/api/admin/support-reports?status=$status'),
        headers: _headers(accessToken),
      ),
      expected: 200,
    );
    return (data as List<dynamic>).cast<Map<String, dynamic>>();
  }

  /// Admin only.
  static Future<void> setStatus({
    required String accessToken,
    required String reportId,
    required String status,
  }) async {
    await _send(
          () => http.patch(
        Uri.parse('$apiBaseUrl/api/admin/support-reports/$reportId'),
        headers: _headers(accessToken),
        body: jsonEncode({'status': status}),
      ),
      expected: 200,
    );
  }

  static Future<dynamic> _send(Future<http.Response> Function() request, {required int expected}) async {
    http.Response response;
    try {
      response = await request().timeout(_timeout);
    } on TimeoutException {
      throw SupportException('Request timed out. Please check your connection.');
    } catch (_) {
      throw SupportException('Unable to reach the server. Please check your connection.');
    }
    dynamic data;
    try {
      data = jsonDecode(utf8.decode(response.bodyBytes));
    } catch (_) {
      data = null;
    }
    if (response.statusCode == expected && data != null) return data;
    final detail = data is Map ? data['detail'] : null;
    throw SupportException(detail is String ? detail : 'Something went wrong. Please try again.');
  }
}