import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../main.dart';
import '../services/api_config.dart';
import '../widgets/wallet_widgets.dart' show walletDate;

/// Admin Dashboard → Platform Earnings: totals, every transaction, and a
/// breakdown by provider.
class AdminEarningsTab extends StatefulWidget {
  final String accessToken;
  const AdminEarningsTab({super.key, required this.accessToken});

  @override
  State<AdminEarningsTab> createState() => _AdminEarningsTabState();
}

class _AdminEarningsTabState extends State<AdminEarningsTab> {
  static const _pageSize = 25;

  final _search = TextEditingController();
  PlatformEarnings? _summary;
  PlatformTransactionPage? _page;
  String? _state; // null = all
  int _offset = 0;
  int _request = 0; // ignores replies that arrive after a newer one
  bool _showProviders = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_request;
    try {
      final token = widget.accessToken;
      final results = await Future.wait<Object>([
        PlatformEarningsService.getSummary(token),
        PlatformEarningsService.getTransactions(token,
            state: _state, query: _search.text, limit: _pageSize, offset: _offset),
      ]);
      if (!mounted || request != _request) return;
      setState(() {
        _summary = results[0] as PlatformEarnings;
        _page = results[1] as PlatformTransactionPage;
        _error = null;
      });
    } on PlatformEarningsException catch (e) {
      if (mounted && request == _request) setState(() => _error = e.message);
    }
  }

  void _filter(String? state) {
    setState(() {
      _state = state;
      _offset = 0;
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final summary = _summary;
    final page = _page;
    if (summary == null || page == null) {
      return Center(
        child: _error == null
            ? const CircularProgressIndicator()
            : TextButton(onPressed: _load, child: Text('$_error\nTap to retry', textAlign: TextAlign.center)),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        children: [
          const Text('Platform Earnings', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          _totalCard(summary),
          Row(children: [
            _stat("Today's earnings", summary.todayLabel),
            _stat("This month's earnings", summary.monthLabel),
          ]),
          Row(children: [
            _stat('Total commission (incl. pending)', summary.totalCommissionLabel),
            _stat('Pending earnings', summary.pendingLabel),
          ]),
          Row(children: [_stat('Completed transactions', '${summary.completedCount}')]),
          if (_error != null) Text(_error!, style: TextStyle(color: Colors.red.shade600)),
          const SizedBox(height: 12),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Transactions')),
              ButtonSegment(value: true, label: Text('By provider')),
            ],
            selected: {_showProviders},
            onSelectionChanged: (s) => setState(() => _showProviders = s.first),
          ),
          const SizedBox(height: 10),
          if (_showProviders) _providerTable(summary.providers) else ..._transactions(page),
        ],
      ),
    );
  }

  Widget _totalCard(PlatformEarnings s) => Card(
    elevation: 0,
    color: kPrimaryGreen,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Total platform earnings', style: TextStyle(color: Colors.white70, fontSize: 13)),
          Text(s.totalEarningsLabel,
              style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800)),
          const Text('Commission charged on completed jobs',
              style: TextStyle(color: Colors.white70, fontSize: 12)),
        ],
      ),
    ),
  );

  Widget _stat(String label, String value) => Expanded(
    child: Card(
      elevation: 0,
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(value, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            Text(label, style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
          ],
        ),
      ),
    ),
  );

  List<Widget> _transactions(PlatformTransactionPage page) {
    final last = _offset + page.items.length;
    return [
      TextField(
        controller: _search,
        textInputAction: TextInputAction.search,
        onSubmitted: (_) => _filter(_state),
        decoration: InputDecoration(
          hintText: 'Booking ID, customer or provider',
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: IconButton(
            icon: const Icon(Icons.close_rounded, size: 18),
            onPressed: () {
              _search.clear();
              _filter(_state);
            },
          ),
          filled: true,
          fillColor: Colors.white,
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: [
          for (final (value, label) in const [
            (null, 'All'),
            ('earned', 'Earned'),
            ('pending', 'Pending'),
          ])
            ChoiceChip(label: Text(label), selected: _state == value, onSelected: (_) => _filter(value)),
        ],
      ),
      const SizedBox(height: 8),
      if (page.items.isEmpty)
        const Padding(padding: EdgeInsets.all(32), child: Text('No transactions found.', textAlign: TextAlign.center))
      else
        _table(
          const [
            'Booking ID',
            'Customer',
            'Provider',
            'Booking amount',
            'Commission %',
            'Platform commission',
            'Provider net',
            'Payment method',
            'Payment status',
            'Commission status',
            'Date',
          ],
          [
            for (final t in page.items)
              DataRow(cells: [
                DataCell(
                  Text('#${t.bookingId.substring(0, 8).toUpperCase()}'),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: t.bookingId));
                    ScaffoldMessenger.of(context)
                        .showSnackBar(const SnackBar(content: Text('Full booking ID copied.')));
                  },
                ),
                DataCell(Text(t.customerName)),
                DataCell(Text(t.providerName)),
                DataCell(Text(t.amountLabel)),
                DataCell(Text(t.commissionPercentLabel)),
                DataCell(Text(t.commissionLabel, style: const TextStyle(fontWeight: FontWeight.w700))),
                DataCell(Text(t.netLabel)),
                DataCell(Text(_method(t.paymentMethod))),
                DataCell(Text(_capitalise(t.paymentStatus))),
                DataCell(_stateLabel(t.state)),
                DataCell(Text(walletDate(t.date))),
              ]),
          ],
        ),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Text(page.total == 0 ? '0 of 0' : '${_offset + 1}–$last of ${page.total}'),
          IconButton(
            tooltip: 'Previous page',
            onPressed: _offset == 0
                ? null
                : () {
              _offset = (_offset - _pageSize).clamp(0, _offset);
              _load();
            },
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          IconButton(
            tooltip: 'Next page',
            onPressed: last >= page.total
                ? null
                : () {
              _offset = last;
              _load();
            },
            icon: const Icon(Icons.chevron_right_rounded),
          ),
        ],
      ),
    ];
  }

  Widget _providerTable(List<PlatformProvider> providers) {
    if (providers.isEmpty) {
      return const Padding(padding: EdgeInsets.all(32), child: Text('No providers yet.', textAlign: TextAlign.center));
    }
    return _table(
      const ['Provider', 'Completed bookings', 'Total booking amount', 'Platform commission', 'Provider net'],
      [
        for (final p in providers)
          DataRow(cells: [
            DataCell(Text(p.name)),
            DataCell(Text('${p.totalBookings}')),
            DataCell(Text(p.bookingAmountLabel)),
            DataCell(Text(p.commissionLabel, style: const TextStyle(fontWeight: FontWeight.w700))),
            DataCell(Text(p.netLabel)),
          ]),
      ],
    );
  }

  /// Wider than a phone, so it scrolls sideways.
  Widget _table(List<String> headings, List<DataRow> rows) => Card(
    elevation: 0,
    color: Colors.white,
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columnSpacing: 24,
        columns: [
          for (final h in headings)
            DataColumn(label: Text(h, style: const TextStyle(fontWeight: FontWeight.w700))),
        ],
        rows: rows,
      ),
    ),
  );

  String _method(String? method) => switch (method) {
    'esewa' => 'eSewa',
    'cash' => 'Cash',
    null => '—',
    _ => _capitalise(method),
  };

  String _capitalise(String text) => text.isEmpty ? text : '${text[0].toUpperCase()}${text.substring(1)}';

  Widget _stateLabel(String state) {
    final (label, color) = switch (state) {
      'earned' => ('Earned', kPrimaryGreen),
      'pending' => ('Pending', Colors.orange.shade800),
      _ => ('Not charged', Colors.grey.shade600),
    };
    return Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w700));
  }
}

// ---------------------------------------------------------------------------
// Data
// ---------------------------------------------------------------------------

/// Admin → Platform Earnings. Every figure is worked out by the server.
class PlatformProvider {
  final String name;
  final int totalBookings;
  final String bookingAmountLabel;
  final String commissionLabel;
  final String netLabel;

  PlatformProvider.fromJson(Map<String, dynamic> json)
      : name = json['name'] as String,
        totalBookings = json['total_bookings'] as int,
        bookingAmountLabel = json['booking_amount_label'] as String,
        commissionLabel = json['commission_label'] as String,
        netLabel = json['net_label'] as String;
}

class PlatformEarnings {
  final String totalEarningsLabel;
  final String todayLabel;
  final String monthLabel;
  final String totalCommissionLabel;
  final String pendingLabel;
  final int completedCount;
  final int notChargedCount;
  final List<PlatformProvider> providers;

  PlatformEarnings.fromJson(Map<String, dynamic> json)
      : totalEarningsLabel = json['total_earnings_label'] as String,
        todayLabel = json['today_label'] as String,
        monthLabel = json['month_label'] as String,
        totalCommissionLabel = json['total_commission_label'] as String,
        pendingLabel = json['pending_label'] as String,
        completedCount = json['completed_count'] as int,
        notChargedCount = json['not_charged_count'] as int,
        providers = (json['providers'] as List)
            .map((e) => PlatformProvider.fromJson(e as Map<String, dynamic>))
            .toList();
}

class PlatformTransaction {
  final String bookingId;
  final DateTime date;
  final String customerName;
  final String providerName;
  final String amountLabel;
  final String commissionPercentLabel;
  final String commissionLabel;
  final String netLabel;
  final String? paymentMethod;
  final String paymentStatus;
  final String state; // earned, pending or not_charged

  PlatformTransaction.fromJson(Map<String, dynamic> json)
      : bookingId = json['booking_id'] as String,
        date = DateTime.parse(json['date'] as String),
        customerName = json['customer_name'] as String,
        providerName = json['provider_name'] as String,
        amountLabel = json['amount_label'] as String,
        commissionPercentLabel = json['commission_percent_label'] as String,
        commissionLabel = json['commission_label'] as String,
        netLabel = json['net_label'] as String,
        paymentMethod = json['payment_method'] as String?,
        paymentStatus = json['payment_status'] as String,
        state = json['state'] as String;
}

class PlatformTransactionPage {
  final int total;
  final List<PlatformTransaction> items;

  PlatformTransactionPage.fromJson(Map<String, dynamic> json)
      : total = json['total'] as int,
        items = (json['items'] as List)
            .map((e) => PlatformTransaction.fromJson(e as Map<String, dynamic>))
            .toList();
}

// ---------------------------------------------------------------------------
// Server calls
// ---------------------------------------------------------------------------

class PlatformEarningsException implements Exception {
  final String message;
  PlatformEarningsException(this.message);

  @override
  String toString() => message;
}

/// `/api/admin/earnings`, with the admin's token.
class PlatformEarningsService {
  static const String _baseUrl = '$apiBaseUrl/api/admin/earnings';

  static Future<PlatformEarnings> getSummary(String token) async =>
      PlatformEarnings.fromJson(await _get(token, Uri.parse(_baseUrl)));

  static Future<PlatformTransactionPage> getTransactions(
      String token, {
        String? state,
        String query = '',
        int limit = 25,
        int offset = 0,
      }) async {
    final uri = Uri.parse('$_baseUrl/transactions').replace(queryParameters: {
      'limit': '$limit',
      'offset': '$offset',
      'state': ?state,
      if (query.trim().isNotEmpty) 'q': query.trim(),
    });
    return PlatformTransactionPage.fromJson(await _get(token, uri));
  }

  static Future<Map<String, dynamic>> _get(String token, Uri uri) async {
    late final http.Response response;
    try {
      response = await http
          .get(uri, headers: {'Authorization': 'Bearer $token'}).timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw PlatformEarningsException('Request timed out. Please check your connection.');
    } catch (_) {
      throw PlatformEarningsException('Unable to reach the server. Please check your connection.');
    }
    if (response.statusCode == 401) {
      throw PlatformEarningsException('Your session has expired. Please log in again.');
    }
    if (response.statusCode != 200) {
      throw PlatformEarningsException('Failed to load platform earnings.');
    }
    try {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      throw PlatformEarningsException('Unexpected response from server.');
    }
  }
}