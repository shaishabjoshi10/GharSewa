import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../models/provider_profile.dart';
import '../models/provider_schedule.dart';
import 'api_config.dart';

/// Dropdown option lists for the provider verification form, fetched from
/// GET /api/profile/form-options so the app and server stay in sync.
class ProfileFormOptions {
  final List<String> serviceCategories;
  final List<String> experienceRanges;
  final String defaultCity;

  const ProfileFormOptions({
    required this.serviceCategories,
    required this.experienceRanges,
    required this.defaultCity,
  });

  factory ProfileFormOptions.fromJson(Map<String, dynamic> json) {
    List<String> asList(dynamic v) => (v as List<dynamic>).map((e) => e.toString()).toList();
    return ProfileFormOptions(
      serviceCategories: asList(json['service_categories']),
      experienceRanges: asList(json['experience_ranges']),
      defaultCity: json['default_city'] as String? ?? 'Kathmandu',
    );
  }

  /// Used if the form-options endpoint can't be reached, so the form is
  /// still usable (categories in particular matter for validation).
  static const fallback = ProfileFormOptions(
    serviceCategories: [
      'Electrical',
      'Cleaning',
      'Plumbing',
      'Painting',
      'Appliance Repair',
      'Carpentry',
      'Laundry',
      'Pest Control',
    ],
    experienceRanges: ['Less than 1 year', '1-3 years', '3-5 years', '5-10 years', '10+ years'],
    defaultCity: 'Kathmandu',
  );
}

class ProviderServiceException implements Exception {
  final String message;
  ProviderServiceException(this.message);

  @override
  String toString() => message;
}

class ProviderService {
  /// Dropdown option lists for the "Complete Your Profile" verification
  /// form. Falls back to a local copy if the server call fails.
  static Future<ProfileFormOptions> getFormOptions() async {
    try {
      final response = await http
          .get(Uri.parse('$apiBaseUrl/api/profile/form-options'))
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        return ProfileFormOptions.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
      }
    } catch (_) {
      // fall through to local fallback
    }
    return ProfileFormOptions.fallback;
  }

  /// Fetches the logged-in provider's own profile via GET /api/profile/me.
  /// Requires the bearer token returned from login/signup.
  static Future<ProviderProfile> getMyProfile(String accessToken) async {
    final uri = Uri.parse('$apiBaseUrl/api/profile/me');

    http.Response response;
    try {
      response = await http
          .get(uri, headers: {'Authorization': 'Bearer $accessToken'})
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw ProviderServiceException('Request timed out. Please check your connection.');
    } catch (_) {
      throw ProviderServiceException('Unable to reach the server. Please check your connection.');
    }

    if (response.statusCode == 401) {
      throw ProviderServiceException('Your session has expired. Please log in again.');
    }
    if (response.statusCode != 200) {
      throw ProviderServiceException('Failed to load your profile.');
    }

    try {
      return ProviderProfile.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
    } catch (_) {
      throw ProviderServiceException('Unexpected response from server.');
    }
  }

  /// Updates personal + professional info via PUT /api/profile/me. Pass
  /// only the fields that changed — omitted (null) fields are left as-is
  /// server-side.
  static Future<ProviderProfile> updateMyProfile({
    required String accessToken,
    String? name,
    String? serviceCategory,
    String? experience,
    String? bio,
    bool? availability,
    DateTime? dateOfBirth,
    String? citizenshipNumber,
    String? alternativeEmail,
    String? alternativePhone,
  }) async {
    String? dobString(DateTime? d) => d == null
        ? null
        : '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    final body = <String, dynamic>{
      'name': ?name,
      'service_category': ?serviceCategory,
      'experience': ?experience,
      'bio': ?bio,
      'availability': ?availability,
      'date_of_birth': ?dobString(dateOfBirth),
      'citizenship_number': ?citizenshipNumber,
      'alternative_email': ?alternativeEmail,
      'alternative_phone': ?alternativePhone,
    };

    http.Response response;
    try {
      response = await http
          .put(
        Uri.parse('$apiBaseUrl/api/profile/me'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $accessToken',
        },
        body: jsonEncode(body),
      )
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw ProviderServiceException('Request timed out. Please check your connection.');
    } catch (_) {
      throw ProviderServiceException('Unable to reach the server. Please check your connection.');
    }

    if (response.statusCode == 401) {
      throw ProviderServiceException('Your session has expired. Please log in again.');
    }
    if (response.statusCode != 200) {
      throw ProviderServiceException(_extractDetail(response) ?? 'Failed to update your profile.');
    }

    try {
      return ProviderProfile.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
    } catch (_) {
      throw ProviderServiceException('Unexpected response from server.');
    }
  }

  /// Turns emergency availability on or off. This affects emergency service
  /// only, never normal bookings. Turning it ON sends the device's current
  /// position together with the flag, so the server saves both at once and
  /// the provider shows up in customers' nearby list straight away.
  static Future<ProviderProfile> setEmergencyAvailability({
    required String accessToken,
    required bool available,
    double? latitude,
    double? longitude,
  }) async {
    http.Response response;
    try {
      response = await http
          .put(
        Uri.parse('$apiBaseUrl/api/profile/me/emergency-availability'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $accessToken',
        },
        body: jsonEncode({
          'available': available,
          if (available && latitude != null) 'latitude': latitude,
          if (available && longitude != null) 'longitude': longitude,
        }),
      )
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw ProviderServiceException('Request timed out. Please check your connection.');
    } catch (_) {
      throw ProviderServiceException('Unable to reach the server. Please check your connection.');
    }

    if (response.statusCode == 401) {
      throw ProviderServiceException('Your session has expired. Please log in again.');
    }
    if (response.statusCode != 200) {
      throw ProviderServiceException(_extractDetail(response) ?? 'Failed to update your emergency availability.');
    }

    try {
      return ProviderProfile.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
    } catch (_) {
      throw ProviderServiceException('Unexpected response from server.');
    }
  }

  /// Publishes the provider's latest device location. The backend uses it for
  /// the customer's nearby-provider search while the provider is available.
  static Future<ProviderProfile> updateCurrentLocation({
    required String accessToken,
    required double latitude,
    required double longitude,
  }) async {
    http.Response response;
    try {
      response = await http
          .put(
        Uri.parse('$apiBaseUrl/api/profile/me/location'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $accessToken',
        },
        body: jsonEncode({
          'latitude': latitude,
          'longitude': longitude,
        }),
      )
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw ProviderServiceException('Location update timed out.');
    } catch (_) {
      throw ProviderServiceException('Unable to update your location.');
    }

    if (response.statusCode == 401) {
      throw ProviderServiceException('Your session has expired. Please log in again.');
    }
    if (response.statusCode != 200) {
      throw ProviderServiceException(_extractDetail(response) ?? 'Failed to update your location.');
    }

    try {
      return ProviderProfile.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
    } catch (_) {
      throw ProviderServiceException('Unexpected response from server.');
    }
  }

  /// The provider's own working days and hours. Not set up yet when
  /// [WorkingSchedule.isConfigured] is false.
  static Future<WorkingSchedule> getMySchedule(String accessToken) async {
    final response = await _sendAuthed(
          () => http.get(
        Uri.parse('$apiBaseUrl/api/profile/me/schedule'),
        headers: {'Authorization': 'Bearer $accessToken'},
      ),
      'Failed to load your working hours.',
    );
    return WorkingSchedule.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  /// Replaces the whole weekly schedule. List only the days worked; any day
  /// not listed is a day off. New bookings are then only accepted inside it.
  static Future<WorkingSchedule> updateMySchedule({
    required String accessToken,
    required List<WorkingDay> days,
  }) async {
    final response = await _sendAuthed(
          () => http.put(
        Uri.parse('$apiBaseUrl/api/profile/me/schedule'),
        headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $accessToken'},
        body: jsonEncode({'days': days.map((d) => d.toJson()).toList()}),
      ),
      'Failed to save your working hours.',
    );
    return WorkingSchedule.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  /// Sends one authenticated request and turns every failure into a
  /// [ProviderServiceException] with a readable message.
  static Future<http.Response> _sendAuthed(
      Future<http.Response> Function() request,
      String failureMessage,
      ) async {
    http.Response response;
    try {
      response = await request().timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw ProviderServiceException('Request timed out. Please check your connection.');
    } catch (_) {
      throw ProviderServiceException('Unable to reach the server. Please check your connection.');
    }
    if (response.statusCode == 401) {
      throw ProviderServiceException('Your session has expired. Please log in again.');
    }
    if (response.statusCode != 200) {
      throw ProviderServiceException(_scheduleErrorDetail(response) ?? failureMessage);
    }
    return response;
  }

  /// Like [_extractDetail], but also reads validation errors (a list).
  static String? _scheduleErrorDetail(http.Response response) {
    try {
      final detail = (jsonDecode(response.body) as Map<String, dynamic>)['detail'];
      if (detail is String) return detail;
      if (detail is List && detail.isNotEmpty && detail.first is Map) {
        final msg = (detail.first as Map)['msg'];
        if (msg is String) return msg.replaceFirst('Value error, ', '');
      }
    } catch (_) {
      // keep default message
    }
    return null;
  }

  /// Uploads the front and/or back citizenship photo via
  /// POST /api/profile/me/documents/citizenship (multipart). Pass either
  /// or both files — whichever side changed.
  static Future<ProviderProfile> uploadCitizenshipDocuments({
    required String accessToken,
    File? front,
    File? back,
  }) async {
    if (front == null && back == null) {
      throw ProviderServiceException('Select at least one image to upload.');
    }

    final uri = Uri.parse('$apiBaseUrl/api/profile/me/documents/citizenship');
    final request = http.MultipartRequest('POST', uri)
      ..headers['Authorization'] = 'Bearer $accessToken';

    if (front != null) {
      request.files.add(await http.MultipartFile.fromPath('front', front.path));
    }
    if (back != null) {
      request.files.add(await http.MultipartFile.fromPath('back', back.path));
    }

    http.Response response;
    try {
      final streamed = await request.send().timeout(const Duration(seconds: 30));
      response = await http.Response.fromStream(streamed);
    } on TimeoutException {
      throw ProviderServiceException('Upload timed out. Please check your connection.');
    } catch (_) {
      throw ProviderServiceException('Unable to reach the server. Please check your connection.');
    }

    if (response.statusCode == 401) {
      throw ProviderServiceException('Your session has expired. Please log in again.');
    }
    if (response.statusCode != 200) {
      throw ProviderServiceException(_extractDetail(response) ?? 'Failed to upload documents.');
    }

    try {
      return ProviderProfile.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
    } catch (_) {
      throw ProviderServiceException('Unexpected response from server.');
    }
  }

  /// Uploads/replaces the provider's profile picture via
  /// POST /api/profile/me/picture (multipart).
  static Future<ProviderProfile> uploadProfilePicture({
    required String accessToken,
    required File file,
  }) async {
    final uri = Uri.parse('$apiBaseUrl/api/profile/me/picture');
    final request = http.MultipartRequest('POST', uri)
      ..headers['Authorization'] = 'Bearer $accessToken'
      ..files.add(await http.MultipartFile.fromPath('file', file.path));

    http.Response response;
    try {
      final streamed = await request.send().timeout(const Duration(seconds: 30));
      response = await http.Response.fromStream(streamed);
    } on TimeoutException {
      throw ProviderServiceException('Upload timed out. Please check your connection.');
    } catch (_) {
      throw ProviderServiceException('Unable to reach the server. Please check your connection.');
    }

    if (response.statusCode == 401) {
      throw ProviderServiceException('Your session has expired. Please log in again.');
    }
    if (response.statusCode != 200) {
      throw ProviderServiceException(_extractDetail(response) ?? 'Failed to upload profile picture.');
    }

    try {
      return ProviderProfile.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
    } catch (_) {
      throw ProviderServiceException('Unexpected response from server.');
    }
  }

  /// Removes the provider's profile picture via DELETE /api/profile/me/picture.
  static Future<ProviderProfile> deleteProfilePicture(String accessToken) async {
    final uri = Uri.parse('$apiBaseUrl/api/profile/me/picture');

    http.Response response;
    try {
      response = await http
          .delete(uri, headers: {'Authorization': 'Bearer $accessToken'})
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw ProviderServiceException('Request timed out. Please check your connection.');
    } catch (_) {
      throw ProviderServiceException('Unable to reach the server. Please check your connection.');
    }

    if (response.statusCode == 401) {
      throw ProviderServiceException('Your session has expired. Please log in again.');
    }
    if (response.statusCode != 200) {
      throw ProviderServiceException(_extractDetail(response) ?? 'Failed to remove profile picture.');
    }

    try {
      return ProviderProfile.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
    } catch (_) {
      throw ProviderServiceException('Unexpected response from server.');
    }
  }

  static String? _extractDetail(http.Response response) {
    try {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final detail = data['detail'];
      if (detail is String) return detail;
    } catch (_) {
      // keep default message
    }
    return null;
  }
}