import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/emergency_request.dart';
import 'api_config.dart';
import 'booking_service.dart';

class EmergencyRequestException implements Exception {
  final String message;
  EmergencyRequestException(this.message);

  @override
  String toString() => message;
}

class EmergencyRequestService {
  static const String _baseUrl = '$apiBaseUrl/api/emergency/requests';

  static Map<String, String> _headers(String token) => {
    'Content-Type': 'application/json',
    'Authorization': 'Bearer $token',
  };

  // ── Customer ──

  // The amount is read from backend configuration so the customer sees
  // the same minimum that will be stored on the emergency request.
  static Future<double> getMinimumVisitCharge(String accessToken) async {
    final response = await _send(() => http.get(
      Uri.parse('$apiBaseUrl/api/emergency/minimum-visit-charge'),
      headers: _headers(accessToken),
    ));
    _check(response, 200);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (body['minimum_visit_charge'] as num).toDouble();
  }

  static Future<EmergencyRequest> create({
    required String accessToken,
    required String serviceCategory,
    String? jobTitle,
    required String address,
    required double latitude,
    required double longitude,
    required String problemDescription,
    String? notes,
  }) async {
    final response = await _send(() => http.post(
      Uri.parse(_baseUrl),
      headers: _headers(accessToken),
      body: jsonEncode({
        'service_category': serviceCategory,
        if (jobTitle != null && jobTitle.isNotEmpty) 'job_title': jobTitle,
        'address': address,
        'latitude': latitude,
        'longitude': longitude,
        'problem_description': problemDescription,
        if (notes != null && notes.isNotEmpty) 'notes': notes,
      }),
    ));
    _check(response, 201);
    return EmergencyRequest.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  /// True if My Bookings holds an emergency job that has not ended yet. It is
  /// a second check besides [getActive], using the same data the customer sees.
  static Future<bool> hasActiveBooking(String accessToken) async {
    const activeStatuses = {'pending', 'accepted', 'on_the_way', 'arrived'};
    try {
      final bookings = await BookingService.getMyBookings(accessToken: accessToken);
      return bookings.any((b) => b.isEmergency && activeStatuses.contains(b.status));
    } catch (e) {
      throw EmergencyRequestException(e.toString());
    }
  }

  /// The request still waiting for a provider, or null.
  static Future<EmergencyRequest?> getActive(String accessToken) async {
    final response = await _send(() => http.get(Uri.parse('$_baseUrl/active'), headers: _headers(accessToken)));
    _check(response, 200);
    final body = jsonDecode(response.body);
    return body == null ? null : EmergencyRequest.fromJson(body as Map<String, dynamic>);
  }

  static Future<EmergencyRequest> get(String accessToken, String id) async {
    final response = await _send(() => http.get(Uri.parse('$_baseUrl/$id'), headers: _headers(accessToken)));
    _check(response, 200);
    return EmergencyRequest.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  static Future<EmergencyRequest> cancel(String accessToken, String id) async {
    final response = await _send(() => http.post(Uri.parse('$_baseUrl/$id/cancel'), headers: _headers(accessToken)));
    _check(response, 200);
    return EmergencyRequest.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  // ── Provider ──

  static Future<List<IncomingEmergency>> incoming(String accessToken) async {
    final response = await _send(() => http.get(Uri.parse('$_baseUrl/incoming'), headers: _headers(accessToken)));
    _check(response, 200);
    return (jsonDecode(response.body) as List<dynamic>)
        .map((e) => IncomingEmergency.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Returns the id of the booking created for the provider.
  static Future<String> accept(String accessToken, String id) async {
    final response = await _send(() => http.post(Uri.parse('$_baseUrl/$id/accept'), headers: _headers(accessToken)));
    _check(response, 200);
    return (jsonDecode(response.body) as Map<String, dynamic>)['booking_id'].toString();
  }

  static Future<void> reject(String accessToken, String id) async {
    final response = await _send(() => http.post(Uri.parse('$_baseUrl/$id/reject'), headers: _headers(accessToken)));
    _check(response, 204);
  }

  static Future<http.Response> _send(Future<http.Response> Function() request) async {
    try {
      return await request().timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw EmergencyRequestException('Request timed out. Please check your connection.');
    } catch (_) {
      throw EmergencyRequestException('Unable to reach the server. Please check your connection.');
    }
  }

  static void _check(http.Response response, int expected) {
    if (response.statusCode == expected) return;
    if (response.statusCode == 401) {
      throw EmergencyRequestException('Your session has expired. Please log in again.');
    }
    var message = 'Something went wrong. Please try again.';
    try {
      final detail = (jsonDecode(response.body) as Map<String, dynamic>)['detail'];
      if (detail is String) {
        message = detail;
      } else if (detail is List && detail.isNotEmpty) {
        final parts = detail
            .map((e) => e is Map && e['msg'] is String ? e['msg'] as String : null)
            .whereType<String>()
            .toList();
        if (parts.isNotEmpty) message = parts.join(' ');
      }
    } catch (_) {
      // keep the generic message
    }
    throw EmergencyRequestException(message);
  }
}