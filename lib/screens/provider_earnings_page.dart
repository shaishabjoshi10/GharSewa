import 'package:flutter/material.dart';

import '../main.dart';
import '../models/earnings_details.dart';
import '../services/earnings_service.dart';
import '../utils/nepal_time.dart';

/// Full-screen Earnings view. Every figure comes from the server via
/// [EarningsService]; nothing is calculated here.
class ProviderEarningsPage extends StatefulWidget {
  final String accessToken;

  const ProviderEarningsPage({super.key, required this.accessToken});

  @override
  State<ProviderEarningsPage> createState() => _ProviderEarningsPageState();
}

class _ProviderEarningsPageState extends State<ProviderEarningsPage> {
  static const _pageBg = Color(0xFFF7F9F8);
  static const _cardBorder = Color(0xFFE9EFEB);
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  EarningsDetails? _details;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = _details == null;
      _error = null;
    });
    try {
      final details = await EarningsService.getMyEarningsDetails(widget.accessToken);
      if (!mounted) return;
      setState(() {
        _details = details;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString(); // keep the last data on screen if we have it
      });
    }
  }

  String _formatDate(DateTime instant) {
    final n = toNepalTime(instant);
    final hour12 = n.hour % 12 == 0 ? 12 : n.hour % 12;
    final minute = n.minute.toString().padLeft(2, '0');
    final suffix = n.hour >= 12 ? 'PM' : 'AM';
    return '${n.day} ${_months[n.month - 1]} ${n.year}, $hour12:$minute $suffix';
  }

  /// Picks an icon and tint for a service from keywords in its name; anything
  /// unrecognised gets a generic repair icon. Display-only.
  static final List<_ServiceStyle> _serviceStyles = [
    _ServiceStyle(RegExp(r'light|bulb|tube'), Icons.lightbulb_outline_rounded, kPrimaryGreen),
    _ServiceStyle(RegExp(r'wiring|switch|socket|electric'), Icons.electrical_services_rounded, Color(0xFF7E57C2)),
    _ServiceStyle(RegExp(r'\bfan\b'), Icons.air_rounded, Color(0xFF0288D1)),
    _ServiceStyle(RegExp(r'dry'), Icons.dry_cleaning_rounded, Color(0xFF1976D2)),
    _ServiceStyle(RegExp(r'clean|sofa|carpet'), Icons.cleaning_services_rounded, Color(0xFF1976D2)),
    _ServiceStyle(RegExp(r'appliance|washing|refrigerator|microwave|oven'), Icons.local_laundry_service_rounded, Color(0xFF7E57C2)),
    _ServiceStyle(RegExp(r'plumb|\btap\b|pipe|leak'), Icons.plumbing_rounded, Color(0xFF0288D1)),
    _ServiceStyle(RegExp(r'paint|wall'), Icons.format_paint_rounded, Color(0xFFF57C00)),
    _ServiceStyle(RegExp(r'furniture|door|window|carpent'), Icons.handyman_rounded, Color(0xFF8D6E63)),
    _ServiceStyle(RegExp(r'pest'), Icons.pest_control_rounded, Color(0xFFE53935)),
  ];

  _ServiceStyle _styleFor(String serviceName) {
    final name = serviceName.toLowerCase();
    for (final style in _serviceStyles) {
      if (style.pattern.hasMatch(name)) return style;
    }
    return _ServiceStyle.fallback;
  }

  /// A tinted circle holding an icon, used across the page.
  Widget _iconBadge(IconData icon, Color color, {double size = 44, double iconSize = 22}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), shape: BoxShape.circle),
      child: Icon(icon, size: iconSize, color: color),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _pageBg,
      appBar: AppBar(
        title: const Text('Earnings', style: TextStyle(fontWeight: FontWeight.w700)),
        backgroundColor: kPrimaryGreen,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: RefreshIndicator(
        color: kPrimaryGreen,
        onRefresh: _load,
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: kPrimaryGreen));
    }
    final d = _details;
    if (d == null) return _buildError();

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(20),
      children: [
        _buildTotalCard(d),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(child: _periodTile('Today', d.todayLabel, Icons.today_rounded, const Color(0xFF7E57C2))),
            const SizedBox(width: 10),
            Expanded(child: _periodTile('This Week', d.weekLabel, Icons.date_range_rounded, const Color(0xFF0288D1))),
            const SizedBox(width: 10),
            Expanded(child: _periodTile('This Month', d.monthLabel, Icons.bar_chart_rounded, const Color(0xFFF57C00))),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
          child: Text('Today / week / month are after platform commission.',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
        ),
        const SizedBox(height: 16),
        _buildCommissionCard(d),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text("Couldn't refresh — showing your last figures. Pull down to retry.",
              textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: Colors.orange.shade800)),
        ],
        const SizedBox(height: 24),
        Row(
          children: const [
            Icon(Icons.receipt_long_rounded, size: 22, color: kPrimaryGreen),
            SizedBox(width: 8),
            Text('Recent Earnings',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: kDarkText)),
          ],
        ),
        const SizedBox(height: 12),
        if (d.recent.isEmpty)
          _buildEmptyTransactions()
        else
          for (final t in d.recent) _buildTransactionCard(t),
      ],
    );
  }

  Widget _buildTotalCard(EarningsDetails d) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [kPrimaryGreen, kAccentGreen],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.16), shape: BoxShape.circle),
            child: const Icon(Icons.account_balance_wallet_rounded, size: 32, color: Colors.white),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Total Earnings',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Colors.white70)),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(d.totalEarningsLabel,
                      style: const TextStyle(fontSize: 38, fontWeight: FontWeight.w800, color: Colors.white)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _periodTile(String label, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Column(
        children: [
          _iconBadge(icon, color, size: 38, iconSize: 20),
          const SizedBox(height: 8),
          Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.grey.shade700)),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(value,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: kDarkText)),
          ),
        ],
      ),
    );
  }

  Widget _buildCommissionCard(EarningsDetails d) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _cardBorder),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: const BoxDecoration(color: kLightGreenBg, shape: BoxShape.circle),
            child: const Icon(Icons.percent_rounded, color: kPrimaryGreen),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Platform Commission (${d.commissionRateLabel})',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Colors.grey.shade700)),
                const SizedBox(height: 2),
                Text(d.platformCommissionLabel,
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: kDarkText)),
              ],
            ),
          ),
          Container(width: 1, height: 40, margin: const EdgeInsets.symmetric(horizontal: 12), color: _cardBorder),
          Icon(Icons.info_outline_rounded, size: 18, color: Colors.grey.shade600),
          const SizedBox(width: 6),
          Flexible(
            child: Text('Commission is deducted from your earnings',
                style: TextStyle(fontSize: 12, height: 1.3, color: Colors.grey.shade700)),
          ),
        ],
      ),
    );
  }

  Widget _buildTransactionCard(EarningTransaction t) {
    final paid = t.paymentStatus.toLowerCase() == 'paid';
    final statusColor = paid ? kPrimaryGreen : Colors.orange.shade800;
    final statusText = t.paymentStatus.isEmpty
        ? ''
        : t.paymentStatus[0].toUpperCase() + t.paymentStatus.substring(1);

    final style = _styleFor(t.serviceName);

    Widget row(IconData icon, String label, String value, {bool bold = false}) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Icon(icon, size: 16, color: bold ? kPrimaryGreen : Colors.grey.shade500),
          const SizedBox(width: 8),
          Expanded(child: Text(label, style: TextStyle(fontSize: 14, color: Colors.grey.shade700))),
          Text(value,
              style: TextStyle(
                  fontSize: bold ? 15 : 14,
                  fontWeight: bold ? FontWeight.w800 : FontWeight.w700,
                  color: bold ? kPrimaryGreen : kDarkText)),
        ],
      ),
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _iconBadge(style.icon, style.color),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t.serviceName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: kDarkText)),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Icon(Icons.calendar_today_outlined, size: 12, color: Colors.grey.shade500),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(_formatDate(t.earnedAt),
                              style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(statusText,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: statusColor)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Divider(height: 1, color: _cardBorder),
          row(Icons.payments_rounded, 'Amount paid', t.amountPaidLabel),
          row(Icons.remove_circle_rounded, 'Platform fee', '- ${t.platformFeeLabel}'),
          row(Icons.account_balance_wallet_rounded, 'Net earning', t.netEarningLabel, bold: true),
        ],
      ),
    );
  }

  Widget _buildEmptyTransactions() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _cardBorder),
      ),
      child: Column(
        children: [
          Icon(Icons.receipt_long_outlined, size: 40, color: Colors.grey.shade400),
          const SizedBox(height: 10),
          Text('No earnings yet. Paid jobs will appear here.',
              textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade700)),
        ],
      ),
    );
  }

  Widget _buildError() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(32),
      children: [
        const SizedBox(height: 80),
        Icon(Icons.cloud_off_rounded, size: 48, color: Colors.grey.shade400),
        const SizedBox(height: 16),
        Text(_error ?? 'Failed to load your earnings.',
            textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: Colors.grey.shade800)),
        const SizedBox(height: 20),
        Center(
          child: FilledButton(
            onPressed: _load,
            style: FilledButton.styleFrom(backgroundColor: kPrimaryGreen),
            child: const Text('Try again'),
          ),
        ),
      ],
    );
  }
}

/// Icon and tint for one kind of service on the Earnings page.
class _ServiceStyle {
  final RegExp pattern;
  final IconData icon;
  final Color color;

  _ServiceStyle(this.pattern, this.icon, this.color);

  /// Used when a service name matches none of the keyword rules.
  static final _ServiceStyle fallback =
  _ServiceStyle(RegExp(r'$^'), Icons.home_repair_service_rounded, kPrimaryGreen);
}