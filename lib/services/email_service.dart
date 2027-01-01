import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_config.dart';

class EmailServiceException implements Exception {
  final String message;
  EmailServiceException(this.message);

  @override
  String toString() => message;
}

class EmailService {
  static const String _baseUrl = '$apiBaseUrl/api/email';

  /// Whether this account has verified [email].
  static Future<bool> isVerified(String accessToken, String email) async {
    final uri = Uri.parse('$_baseUrl/status').replace(queryParameters: {'email': email.trim()});
    final data = await _read(() => http.get(uri, headers: {'Authorization': 'Bearer $accessToken'}));
    return data['verified'] as bool;
  }

  /// Sends (or resends) the verification link. Returns how many seconds to
  /// wait before offering a resend.
  static Future<int> sendLink(String accessToken, String email) async {
    final data = await _read(() => http.post(
          Uri.parse('$_baseUrl/send'),
          headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $accessToken'},
          body: jsonEncode({'email': email.trim()}),
        ));
    return data['resend_after_seconds'] as int;
  }

  static Future<Map<String, dynamic>> _read(Future<http.Response> Function() request) async {
    late final http.Response response;
    try {
      // Longer than usual: the server waits for Gmail before answering.
      response = await request().timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw EmailServiceException('Request timed out. Please check your connection.');
    } catch (_) {
      throw EmailServiceException('Unable to reach the server. Please check your connection.');
    }

    try {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 200) return data;
      final detail = data['detail'];
      if (detail is String) throw EmailServiceException(detail);
      if (detail is List && detail.isNotEmpty) {
        throw EmailServiceException((detail.first['msg'] as String).replaceFirst('Value error, ', ''));
      }
    } on EmailServiceException {
      rethrow;
    } catch (_) {
      // not JSON: fall through to the generic message
    }
    throw EmailServiceException('Something went wrong. Please try again.');
  }
}
