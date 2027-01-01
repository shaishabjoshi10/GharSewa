import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/earnings_details.dart';
import 'api_config.dart';

class EarningsServiceException implements Exception {
  final String message;
  EarningsServiceException(this.message);

  @override
  String toString() => message;
}

class EarningsService {
  /// Totals, platform commission, today/week/month and recent transactions,
  /// via GET /api/earnings/me/details. Read-only.
  static Future<EarningsDetails> getMyEarningsDetails(String accessToken) async {
    http.Response response;
    try {
      response = await http
          .get(
        Uri.parse('$apiBaseUrl/api/earnings/me/details'),
        headers: {'Authorization': 'Bearer $accessToken'},
      )
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw EarningsServiceException('Request timed out. Please check your connection.');
    } catch (_) {
      throw EarningsServiceException('Unable to reach the server. Please check your connection.');
    }

    if (response.statusCode == 401) {
      throw EarningsServiceException('Your session has expired. Please log in again.');
    }
    if (response.statusCode != 200) {
      throw EarningsServiceException('Failed to load your earnings.');
    }

    try {
      return EarningsDetails.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
    } catch (_) {
      throw EarningsServiceException('Unexpected response from server.');
    }
  }
}