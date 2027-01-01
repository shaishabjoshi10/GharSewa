import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/wallet.dart';
import 'api_config.dart';

class WalletServiceException implements Exception {
  final String message;
  WalletServiceException(this.message);

  @override
  String toString() => message;
}

/// `/api/wallet/...` takes a provider token; `/api/admin/wallets/...` an admin one.
class WalletService {
  static const String _mine = '$apiBaseUrl/api/wallet/me';
  static const String _admin = '$apiBaseUrl/api/admin/wallets';

  static Future<WalletSummary> getSummary(String token) async =>
      WalletSummary.fromJson(await _call(token, _mine) as Map<String, dynamic>);

  static Future<List<WalletTransaction>> getTransactions(String token, {String? kind}) async {
    final query = kind == null ? '' : '&kind=$kind';
    final data = await _call(token, '$_mine/transactions?limit=200$query') as List;
    return data.map((e) => WalletTransaction.fromJson(e as Map<String, dynamic>)).toList();
  }

  static Future<List<WalletTopup>> getTopups(String token) async {
    final data = await _call(token, '$_mine/topups') as List;
    return data.map((e) => WalletTopup.fromJson(e as Map<String, dynamic>)).toList();
  }

  static Future<WalletTopupStart> startTopup(String token, String amount) async => WalletTopupStart.fromJson(
      await _call(token, '$_mine/topups', body: {'amount': amount}) as Map<String, dynamic>);

  static Future<WalletTopup> verifyTopup(String token, String id) async => WalletTopup.fromJson(
      await _call(token, '$_mine/topups/$id/verify', body: const {}) as Map<String, dynamic>);

  static Future<AdminWalletList> adminList(String token, String query) async {
    final uri = Uri.parse(_admin).replace(queryParameters: query.trim().isEmpty ? null : {'q': query.trim()});
    return AdminWalletList.fromJson(await _call(token, uri.toString()) as Map<String, dynamic>);
  }

  static Future<AdminWalletDetail> adminDetail(String token, String providerId) async =>
      AdminWalletDetail.fromJson(await _call(token, '$_admin/$providerId') as Map<String, dynamic>);

  static Future<AdminWalletDetail> adminAdjust(
    String token,
    String providerId, {
    required String amount,
    required String reason,
    required String requestId,
  }) async =>
      AdminWalletDetail.fromJson(await _call(
        token,
        '$_admin/$providerId/adjust',
        body: {'amount': amount, 'reason': reason, 'request_id': requestId},
      ) as Map<String, dynamic>);

  static Future<void> adminVerifyTopup(String token, String id) =>
      _call(token, '$_admin/topups/$id/verify', body: const {});

  /// GET, or POST when [body] is given.
  static Future<dynamic> _call(String token, String url, {Map<String, dynamic>? body}) async {
    final headers = {'Content-Type': 'application/json', 'Authorization': 'Bearer $token'};
    late final http.Response response;
    try {
      final request = body == null
          ? http.get(Uri.parse(url), headers: headers)
          : http.post(Uri.parse(url), headers: headers, body: jsonEncode(body));
      // Longer than usual: some calls wait for eSewa.
      response = await request.timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw WalletServiceException('Request timed out. Please check your connection.');
    } catch (_) {
      throw WalletServiceException('Unable to reach the server. Please check your connection.');
    }

    if (response.statusCode == 401) {
      throw WalletServiceException('Your session has expired. Please log in again.');
    }
    dynamic data;
    try {
      data = jsonDecode(response.body);
    } catch (_) {
      throw WalletServiceException('Unexpected response from server.');
    }
    if (response.statusCode == 200 || response.statusCode == 201) return data;
    final detail = data is Map ? data['detail'] : null;
    if (detail is String) throw WalletServiceException(detail);
    throw WalletServiceException('Please check what you entered and try again.');
  }
}
